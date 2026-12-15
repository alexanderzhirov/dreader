/// Bounded Linux memory admission for the optional second Mermaid lane.
///
/// Kernels since 3.14 report `MemAvailable`. Older firmware (PB740 ships a
/// 3.x kernel without it) gets the same estimate computed from the fields
/// the kernel formula is built on; missing inputs never become a guess.
module dreader.media.queue.memory;

import core.sys.posix.fcntl : open, O_RDONLY, O_CLOEXEC;
import core.sys.posix.unistd : read, close;
import std.algorithm.comparison : min;
import std.algorithm.searching : startsWith, countUntil;

/// Free memory required before a speculative render may start a second
/// worker beside a running one. It covers the heaviest worker with margin:
/// QuickJS workers peak near 70 MiB even on ELK layouts (ARM/QEMU).
enum ulong secondLaneMinAvailableKiB = 128 * 1024;

/// Where an available-memory figure came from.
enum MemorySource : ubyte {
	unknown,
	kernel,
	estimated
}

struct MemoryEstimate {
	ulong kib;
	MemorySource source;
	@property bool known() const pure nothrow @nogc
	{
		return source != MemorySource.unknown;
	}
}

/// Value of one `Name:   1234 kB` line; false when absent or malformed.
private bool field(const(char)[] contents, const(char)[] key, out ulong value) pure nothrow @nogc
{
	while (contents.length) {
		const found = countUntil(cast(const(ubyte)[]) contents, cast(ubyte) '\n');
		const end = found < 0 ? contents.length : cast(size_t) found;
		auto line = contents[0 .. end];
		contents = found < 0 ? null : contents[end + 1 .. $];
		if (!line.startsWith(key) || line.length == key.length || line[key.length] != ':')
			continue;
		line = line[key.length + 1 .. $];
		while (line.length && (line[0] == ' ' || line[0] == '\t'))
			line = line[1 .. $];
		size_t digits;
		ulong parsed;
		foreach (c; line) {
			if (c < '0' || c > '9')
				break;
			const digit = cast(ulong)(c - '0');
			if (parsed > (ulong.max - digit) / 10)
				return false;
			parsed = parsed * 10 + digit;
			++digits;
		}
		line = line[digits .. $];
		while (line.length && (line[0] == ' ' || line[0] == '\t'))
			line = line[1 .. $];
		if (!digits || line != "kB")
			return false;
		value = parsed;
		return true;
	}
	return false;
}

/// `MemAvailable` when the kernel reports it, else the kernel's own
/// estimate (Linux 3.14 `si_mem_available`): free pages above the low
/// watermark, plus the half of file cache and reclaimable slab that can be
/// dropped without going below it. The low watermark is approximated as
/// `min_free_kbytes * 5/4` (each zone's low = min + min/4).
MemoryEstimate estimateAvailable(const(char)[] meminfo, ulong minFreeKiB) pure nothrow @nogc
{
	ulong value;
	if (field(meminfo, "MemAvailable", value))
		return MemoryEstimate(value, MemorySource.kernel);
	ulong free, activeFile, inactiveFile, slab;
	if (!minFreeKiB || !field(meminfo, "MemFree", free) || !field(meminfo,
			"Active(file)", activeFile) || !field(meminfo, "Inactive(file)", inactiveFile))
		return MemoryEstimate.init;
	if (!field(meminfo, "SReclaimable", slab))
		slab = 0; // conservative: nothing reclaimable
	const low = minFreeKiB + minFreeKiB / 4;
	if (activeFile > ulong.max / 2 || inactiveFile > ulong.max / 2
			|| free > ulong.max / 4 || slab > ulong.max / 4)
		return MemoryEstimate.init;
	const pagecache = activeFile + inactiveFile;
	const credit = (pagecache - min(pagecache / 2, low)) + (slab - min(slab / 2, low));
	const total = free + credit;
	return MemoryEstimate(total > low ? total - low : 0, MemorySource.estimated);
}

/// Reads one small procfs file; empty on any failure.
private const(char)[] readSmall(const(char)* path, char[] buffer) nothrow @nogc
{
	const fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		return null;
	scope (exit)
		close(fd);
	const length = read(fd, buffer.ptr, buffer.length);
	return length > 0 ? buffer[0 .. cast(size_t) length] : null;
}

private ulong decimal(const(char)[] text) pure nothrow @nogc
{
	ulong value;
	foreach (c; text) {
		if (c < '0' || c > '9')
			break;
		const digit = cast(ulong)(c - '0');
		if (value > (ulong.max - digit) / 10)
			return 0;
		value = value * 10 + digit;
	}
	return value;
}

MemoryEstimate availableMemory() nothrow @nogc
{
	char[4096] meminfo;
	char[32] minFree;
	const info = readSmall("/proc/meminfo", meminfo[]);
	if (!info.length)
		return MemoryEstimate.init;
	return estimateAvailable(info, decimal(readSmall("/proc/sys/vm/min_free_kbytes", minFree[])));
}

bool secondLaneMemoryAvailable() nothrow @nogc
{
	const memory = availableMemory();
	return memory.known && memory.kib >= secondLaneMinAvailableKiB;
}

unittest {
	// A current kernel's own figure wins over every other field.
	auto m = estimateAvailable("MemTotal: 9999 kB\nMemFree: 1 kB\nMemAvailable: 327680 kB\n", 2048);
	assert(m.source == MemorySource.kernel && m.kib == 327680);
	assert(!estimateAvailable("MemAvailable: 20 B\n", 2048).known);
	// 3.x kernel without MemAvailable: low = 2048*5/4 = 2560 KiB;
	// 200000-2560 + (400000-2560) + (20000-2560) = 612320.
	enum old = "MemTotal: 1024188 kB\nMemFree: 200000 kB\nBuffers: 1000 kB\nCached: 300000 kB\n"
		~ "Active(file): 150000 kB\nInactive(file): 250000 kB\nSReclaimable: 20000 kB\n";
	m = estimateAvailable(old, 2048);
	assert(m.source == MemorySource.estimated && m.kib == 612320);
	// A field name must match exactly ("Active" is not "Active(file)").
	assert(!estimateAvailable("MemFree: 5 kB\nActive: 9 kB\nInactive(file): 9 kB\n", 2048).known);
	// Missing watermark or file LRU counters: unknown, never a guess.
	assert(!estimateAvailable(old, 0).known);
	assert(!estimateAvailable("MemFree: 200000 kB\nCached: 300000 kB\n", 2048).known);
	// No reclaimable slab line counts as zero; tiny caches use half.
	m = estimateAvailable("MemFree: 1000 kB\nActive(file): 100 kB\nInactive(file): 100 kB\n", 2048);
	assert(m.known && m.kib == 0); // 1000+100-2560 clamps to zero
}
