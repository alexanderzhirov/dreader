/// Foreground process/timing probes and exact bounded cache verification.
/// Forced collection is an explicit stress operation, not a timing benchmark.
module native_reader_stress_probe;

import reader.native_diagrams : DiagramCache, CacheLimits, CacheStatus, SvgData;
import core.memory : GC;
import core.stdc.errno : errno, ECHILD, EINTR;
import core.sys.posix.sys.wait : waitpid, WNOHANG;
import core.sys.posix.sys.resource : rusage, getrusage, RUSAGE_SELF, RUSAGE_CHILDREN;
import core.time : MonoTime, seconds;
import std.algorithm.sorting : sort;
import std.array : array, split;
import std.datetime.systime : Clock;
import std.digest.sha : SHA256;
import std.exception : enforce;
import std.file : readText, dirEntries, SpanMode, exists, mkdir, setTimes, write;
import std.format : format;
import std.path : buildPath, baseName;
import std.stdio : File, stdout, writeln;
import std.string : toStringz, fromStringz, strip;
import std.algorithm.searching : startsWith, endsWith;
import std.conv : to;

alias SurfaceDigest = ubyte[32];

/// Flush ordinary foreground diagnostics before each structured record,
/// then publish the short line immediately. Renderer children share the
/// redirected log; keeping records out of pending stdio buffers avoids
/// a mid-record flush from exhausting a previously filled buffer.
void stressLog(Args...)(Args args)
{
	stdout.flush();
	writeln(args);
	stdout.flush();
}

struct TimingSeries {
	private long[] micros;
	void add(MonoTime before)
	{
		micros ~= (MonoTime.currTime - before).total!"usecs";
	}

	@property size_t count() const nothrow @nogc
	{
		return micros.length;
	}

	@property long last() const nothrow @nogc
	{
		return micros.length ? micros[$ - 1] : 0;
	}

	void report(string name)
	{
		if (!micros.length) {
			stressLog("READER_STRESS_TIMING kind=", name, " count=0");
			return;
		}
		auto ranked = micros.dup;
		ranked.sort();
		const n = ranked.length;
		stressLog("READER_STRESS_TIMING kind=", name, " count=", n,
				" median_us=", (ranked[(n - 1) / 2] + ranked[n / 2]) / 2,
				" p95_us=", ranked[(n * 95 + 99) / 100 - 1], " max_us=", ranked[$ - 1]);
	}
}

struct ProcessSample {
	long peakRssKiB = -1, currentRssKiB = -1, childPeakRssKiB = -1,
		childCurrentRssKiB = -1, combinedCurrentRssKiB = -1;
	long fds = -1, threads = -1, children = -1;
	size_t gcUsed, gcFree, gcCollections;
}

/// /proc observations are diagnostics (QEMU reports the emulated process's
/// Linux backing process); getrusage records the kernel's peak RSS separately.
private long procCount(string path)
{
	try {
		return cast(long) dirEntries(path, SpanMode.shallow).array.length;
	} catch (Exception) {
		return -1;
	}
}

private long currentRss(string statusPath = "/proc/self/status")
{
	try {
		foreach (line; readText(statusPath).split("\n")) {
			if (line.startsWith("VmRSS:"))
				return line["VmRSS:".length .. $].strip.split[0].to!long;
		}
	} catch (Exception) {
	}
	return -1;
}

/// Sample only the session's immediate worker children (including idle
/// warm workers). This is a simultaneous observation, not a sum of each
/// process's peak, and may be unavailable on an older kernel.
private void processChildren(out long count, out long rss)
{
	count = rss = -1;
	long found, total;
	bool available, complete = true;
	try {
		foreach (entry; dirEntries("/proc/self/task", SpanMode.shallow)) {
			const path = buildPath(entry.name, "children");
			if (!exists(path))
				continue;
			available = true;
			const listing = readText(path).strip;
			if (!listing.length)
				continue;
			foreach (pid; listing.split) {
				++found;
				const childRss = currentRss(buildPath("/proc", pid, "status"));
				if (childRss < 0)
					complete = false;
				else
					total += childRss;
			}
		}
		if (available) {
			count = found;
			if (complete)
				rss = total;
		}
	} catch (Exception) {
	}
}

ProcessSample processCheckpoint(string phase)
{
	ProcessSample result;
	rusage r;
	if (getrusage(RUSAGE_SELF, &r) == 0)
		result.peakRssKiB = cast(long) r.ru_maxrss;
	if (getrusage(RUSAGE_CHILDREN, &r) == 0)
		result.childPeakRssKiB = cast(long) r.ru_maxrss;
	result.currentRssKiB = currentRss();
	result.fds = procCount("/proc/self/fd");
	result.threads = procCount("/proc/self/task");
	processChildren(result.children, result.childCurrentRssKiB);
	if (result.currentRssKiB >= 0 && result.childCurrentRssKiB >= 0)
		result.combinedCurrentRssKiB = result.currentRssKiB + result.childCurrentRssKiB;
	const heap = GC.stats;
	const gc = GC.profileStats;
	result.gcUsed = heap.usedSize;
	result.gcFree = heap.freeSize;
	result.gcCollections = gc.numCollections;
	stressLog("READER_STRESS_MEMORY phase=", phase, " rss_kib=", result.currentRssKiB,
			" peak_rss_kib=", result.peakRssKiB, " children_peak_rss_kib=",
			result.childPeakRssKiB, " children_current_rss_kib=",
			result.childCurrentRssKiB, " combined_current_rss_kib=",
			result.combinedCurrentRssKiB, " fds=", result.fds, " threads=",
			result.threads, " children=", result.children, " gc_used=", result.gcUsed,
			" gc_free=", result.gcFree, " allocated_thread_bytes=",
			heap.allocatedInCurrentThread, " gc_collections=", gc.numCollections, " gc_pause_us=",
			gc.totalPauseTime.total!"usecs", " gc_max_pause_us=", gc.maxPauseTime.total!"usecs");
	return result;
}

void stressCollect(string phase)
{
	const before = MonoTime.currTime;
	GC.collect();
	stressLog("READER_STRESS_FORCED_GC phase=", phase, " elapsed_us=",
			(MonoTime.currTime - before).total!"usecs");
}

/// Unlike /proc observations, waitpid is checked on both ABIs: no live
/// child (0) or unreaped zombie (>0) may remain after explicit close.
void checkNoChildren()
{
	int status;
	int pid;
	do {
		pid = waitpid(-1, &status, WNOHANG);
	}
	while (pid < 0 && errno == EINTR);
	enforce(pid < 0 && errno == ECHILD, "Background child remains after reader close");
}

void checkClosed(ProcessSample baseline, ProcessSample closed)
{
	checkNoChildren();
	// The test itself launches no unrelated child processes. On systems
	// exposing /proc all worker children must be gone after session.close.
	if (closed.children >= 0)
		enforce(closed.children == 0, "A background process remains after close");
	if (baseline.fds >= 0 && closed.fds >= 0)
		enforce(closed.fds <= baseline.fds + 2, "Reader leaked file descriptors after close");
	// Conservative GC may retain old stack words; this is a coarse leak
	// detector on an unchanged deterministic document, not a device quota.
	enforce(closed.gcUsed <= baseline.gcUsed + 16 * 1024 * 1024,
			"Closed-session GC heap grew by more than 16 MiB");
}

private struct CacheRecord {
	string name;
	ulong bytes;
	ubyte[32] digest;
}

struct CacheInventory {
	CacheRecord[] records;
	ulong bytes;

	@property size_t count() const nothrow @nogc
	{
		return records.length;
	}

	bool sameAs(const ref CacheInventory other) const
	{
		return bytes == other.bytes && records == other.records;
	}

	void report(string phase)
	{
		stressLog("READER_STRESS_CACHE phase=", phase, " records=", count, " bytes=", bytes);
	}
}

private bool cacheName(string name)
{
	return name.startsWith(".native-svg-") && name.endsWith(".cache");
}

private ubyte[32] digestFile(string path)
{
	SHA256 digest;
	digest.start();
	auto f = File(path, "rb");
	foreach (chunk; f.byChunk(64 * 1024))
		digest.put(chunk);
	return digest.finish;
}

CacheInventory inventory(string cacheDirectory, bool hash = true)
{
	CacheInventory result;
	foreach (entry; dirEntries(cacheDirectory, SpanMode.shallow)) {
		const name = entry.name.baseName;
		enforce(!name.startsWith(".native-source-") && !name.startsWith(".native-write-"),
				"Temporary worker/cache source remained: " ~ entry.name);
		if (!cacheName(name))
			continue;
		enforce(entry.isFile, "Cache record is not a regular file: " ~ entry.name);
		result.records ~= CacheRecord(name, entry.size, hash
				? digestFile(entry.name) : ubyte[32].init);
		result.bytes += entry.size;
	}
	result.records.sort!((a, b) => a.name < b.name);
	const bounds = CacheLimits.init;
	enforce(result.count <= bounds.maxEntries && result.bytes <= bounds.maxBytes,
			"Production cache exceeded its configured default retention");
	return result;
}

private string identity(size_t i)
{
	// Same *real* source and real SVG, independent version identities
	// simulate repeated renderer upgrades only in the isolated eviction test.
	return format!"stress-version-%03d"(i);
}

private void configure(DiagramCache cache, string path, size_t i, CacheLimits limits)
{
	enforce(cache.configure(path.toStringz, identity(i), limits), "Cannot configure eviction probe");
}

/// Exercise the production cache store with stricter count/byte retention
/// on a previously validated actual worker result. This is separate from
/// rendering/navigation totals and never claims extra diagrams rendered.
void stressEviction(string productionCache, string output, const(char)[] actualSource)
{
	auto realCache = new DiagramCache;
	enforce(realCache.configure(productionCache.toStringz), "Cannot load real diagram cache");
	SvgData realSvg;
	enforce(realCache.load(actualSource, realSvg, false) == CacheStatus.hit
			&& realSvg.text.length, "Eviction test requires a real completed Mermaid cache");
	const directory = buildPath(output, "eviction-cache");
	mkdir(directory);
	const marker = buildPath(directory, "not-a-cache.txt");
	write(marker, "independent file");
	const countLimit = CacheLimits(64UL * 1024 * 1024, 4);
	auto cache = new DiagramCache;
	auto oldTime = Clock.currTime - 10_000.seconds;
	foreach (i; 0 .. 32) {
		configure(cache, directory, i, countLimit);
		enforce(cache.store(actualSource, realSvg.text)
				&& cache.lastEvictionComplete, "Count eviction failed");
		char[4096] path;
		enforce(cache.pathFor(actualSource, path[]), "Cache key unavailable");
		// Deterministic recency even when the backing FS has only whole
		// second timestamps; all test files are within this fresh directory.
		const stamp = oldTime + (cast(long) i).seconds;
		setTimes(path.ptr.fromStringz.idup, stamp, stamp);
		enforce(inventory(directory, false).count <= countLimit.maxEntries, "Count cap exceeded");
	}
	SvgData hit;
	foreach (i; 0 .. 32) {
		configure(cache, directory, i, countLimit);
		enforce(cache.load(actualSource, hit, false) == (i >= 28 ? CacheStatus.hit
				: CacheStatus.miss), "Wrong victim after count-based retention");
	}
	configure(cache, directory, 28, countLimit);
	enforce(cache.load(actualSource, hit) == CacheStatus.hit,
			"Cannot touch original oldest retained key");
	configure(cache, directory, 32, countLimit);
	enforce(cache.store(actualSource, realSvg.text)
			&& cache.lastEvictionComplete, "Touch eviction failed");
	foreach (i; 28 .. 33) {
		configure(cache, directory, i, countLimit);
		enforce(cache.load(actualSource, hit, false) == (i == 29 ? CacheStatus.miss
				: CacheStatus.hit), "Verified cache hit did not protect the touched entry");
	}
	auto recent = inventory(directory);
	enforce(recent.count == 4, "Unexpected count after touch");
	recent.report("count-eviction");
	const oneRecord = recent.records[0].bytes;
	const byteLimit = CacheLimits(oneRecord, 128);
	configure(cache, directory, 33, byteLimit);
	enforce(cache.store(actualSource, realSvg.text) && cache.lastEvictionComplete
			&& cache.load(actualSource, hit, false) == CacheStatus.hit, "Byte eviction failed");
	auto limited = inventory(directory);
	enforce(limited.count == 1 && limited.bytes <= oneRecord, "Byte cap exceeded");
	enforce(readText(marker) == "independent file", "Eviction removed unrelated file");
	limited.report("byte-eviction");
	stressLog("READER_STRESS_EVICTION status=PASS count_limit=4 versions=34 bytes_limit=",
			oneRecord);
}
