// Focused native cache/process test. The child is this test executable, not
// a fake production renderer: actual Mermaid is exercised by app integration.
module native_diagrams_test;
import core.memory : GC;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;

import reader.native_diagrams;
import reader.native_diagrams.limits_cli : parseCacheLimits;
import core.stdc.stdio : printf, rename, SEEK_END;
import core.stdc.stdlib : malloc, free, getenv;
import core.stdc.string : strlen, strcmp, strncmp;
import core.sys.posix.stdlib : mkdtemp, realpath;
import core.sys.posix.fcntl : open, O_RDONLY, O_WRONLY, O_CREAT, O_TRUNC;
import core.sys.posix.unistd : read, write, close, unlink, symlink, rmdir, lseek;
import core.sys.posix.sys.stat : stat_t, fstat, stat, lstat, mkfifo, mkdir,
	S_ISLNK, S_ISDIR, S_ISFIFO, S_ISREG;
import core.sys.posix.sys.resource : getpriority, PRIO_PROCESS;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC, nanosleep;
import core.sys.posix.dirent : opendir, readdir, closedir;
import core.sys.posix.utime : utime, utimbuf;
import core.stdc.stdio : snprintf;
import std.algorithm.comparison : equal;

private enum string source = "flowchart TD\n A[Диаграмма]-->B\n";
private enum string elkSource = "---\nconfig:\n  layout: elk\n---\nflowchart LR\nA-->B\n";
private enum string svg = `<svg xmlns="http://www.w3.org/2000/svg"><text>Диаграмма</text></svg>`;

private void sleepMs(uint ms) nothrow @nogc
{
	timespec t;
	t.tv_sec = ms / 1000;
	t.tv_nsec = (ms % 1000) * 1_000_000;
	nanosleep(&t, null);
}

private ulong nowMs() nothrow @nogc
{
	timespec t;
	if (clock_gettime(CLOCK_MONOTONIC, &t) != 0)
		return 0;
	return cast(ulong) t.tv_sec * 1000 + t.tv_nsec / 1_000_000;
}

private bool eq(const(char)[] a, const(char)[] b) nothrow @nogc
{
	return equal(cast(const(ubyte)[]) a, cast(const(ubyte)[]) b);
}

private int childMode(int argc, char** argv) nothrow
{
	if (strcmp(argv[1], "/test pack") || strcmp(argv[2], "/test font")
			|| getpriority(PRIO_PROCESS, 0) < 10)
		return 18;
	const fd = open(argv[3], O_RDONLY);
	if (fd < 0)
		return 19;
	scope (exit)
		close(fd);
	char[512] bytes;
	const count = read(fd, bytes.ptr, bytes.length);
	if (count <= 0)
		return 20;
	auto text = bytes[0 .. cast(size_t) count];
	version (D_BetterC) {
	} else {
		import core.gc.config : config;
		import reader.native_diagrams.gc_policy : mermaidPolicy, mermaidElkPolicy;

		// Independently check the expected actual D runtime policy after
		// startup. The raw source file and remaining argv are unchanged.
		// Pin the physical A/B selection independently of the routing code.
		static assert(mermaidPolicy.growthTenths == 18 && mermaidPolicy.incrementMiB == 0);
		static assert(mermaidElkPolicy.growthTenths == 18 && mermaidElkPolicy.incrementMiB == 0);
		const policy = eq(text, elkSource) ? mermaidElkPolicy : mermaidPolicy;
		if (config.heapSizeFactor != policy.growthFactor || config.gc != "conservative"
				|| config.incPoolSize != (policy.incrementMiB ? policy.incrementMiB : 3) * 1024 * 1024
				|| config.maxPoolSize != (policy.maxPoolMiB ? policy.maxPoolMiB : 64) * 1024 * 1024)
			return 24;
	}
	if (eq(text, "cancel") || eq(text, "timeout")) {
		sleepMs(10000);
		return 21;
	}
	if (eq(text, "fail"))
		return 37;
	if (!eq(text, source) && !eq(text, elkSource))
		return 22;
	// Deliberate delay verifies foreground poll can continue immediately.
	sleepMs(150);
	auto cache = new DiagramCache;
	CacheLimits limits;
	if (argc == 7 && !parseCacheLimits(argv[5], argv[6], limits))
		return 25;
	return cache.configure(argv[4], nativeDiagramVersion, limits) && cache.store(text, svg) ? 0 : 23;
}

private size_t sourceFiles(const(char)* directory) nothrow @nogc
{
	auto d = opendir(directory);
	if (d is null)
		return size_t.max;
	scope (exit)
		closedir(d);
	size_t n;
	while (auto entry = readdir(d))
		if (strncmp(entry.d_name.ptr, ".native-source-", 15) == 0)
			++n;
	return n;
}

private void cleanup(const(char)* directory) nothrow @nogc
{
	auto d = opendir(directory);
	if (d !is null) {
		while (auto entry = readdir(d)) {
			const name = entry.d_name.ptr;
			if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0)
				continue;
			char[4096] path;
			auto n = snprintf(path.ptr, path.length, "%s/%s", directory, name);
			if (n > 0 && n < path.length)
				unlink(path.ptr);
		}
		closedir(d);
	}
	rmdir(directory);
}

private JobStatus awaitJob(ref DiagramJob job) nothrow @nogc
{
	for (size_t i = 0; i < 500; i++) {
		const status = job.poll();
		if (status != JobStatus.running)
			return status;
		sleepMs(5);
	}
	return JobStatus.running;
}

private bool require(bool condition, const(char)* message) nothrow @nogc
{
	if (!condition)
		printf("FAIL: %s\n", message);
	return condition;
}

private bool setMtime(const(char)* path, long seconds) nothrow @nogc
{
	utimbuf times;
	times.actime = cast(typeof(times.actime)) seconds;
	times.modtime = cast(typeof(times.modtime)) seconds;
	return utime(path, &times) == 0;
}

private bool joined(const(char)* folder, const(char)* name, char[] target) nothrow @nogc
{
	const n = snprintf(target.ptr, target.length, "%s/%s", folder, name);
	return n > 0 && n < target.length;
}

private bool evictionTest() nothrow
{
	char[128] folder = 0;
	enum pattern = "/tmp/pb740-native-eviction-XXXXXX";
	foreach (i, c; pattern)
		folder[i] = c;
	if (mkdtemp(folder.ptr) is null)
		return false;
	scope (exit)
		cleanup(folder.ptr);
	auto cache = new DiagramCache;
	if (!cache.configure(folder.ptr, nativeDiagramVersion, CacheLimits(65536, 3)))
		return false;
	enum a = "cache-A", b = "cache-B", c = "cache-C", d = "cache-D", e = "cache-E";
	char[4096] pa, pb, pc, pd, pe;
	if (!cache.pathFor(a, pa[]) || !cache.pathFor(b, pb[]) || !cache.pathFor(c,
			pc[]) || !cache.pathFor(d, pd[]) || !cache.pathFor(e, pe[]))
		return false;
	if (!cache.store(a, svg) || !setMtime(pa.ptr, 1000) || !cache.store(b,
			svg) || !setMtime(pb.ptr, 2000) || !cache.store(c, svg) || !setMtime(pc.ptr, 3000))
		return false;

	// Files outside the exact lowercase key namespace and nonregular files
	// even WITH an exact name must survive any eviction.
	char[4096] linkPath, fifoPath, dirPath, otherPath, noncachePath;
	if (!joined(folder.ptr, ".native-svg-0000000000000000.cache", linkPath[])
			|| !joined(folder.ptr, ".native-svg-0000000000000001.cache", fifoPath[])
			|| !joined(folder.ptr, ".native-svg-0000000000000002.cache",
				dirPath[]) || !joined(folder.ptr, ".native-svg-000000000000000x.cache", otherPath[])
			|| !joined(folder.ptr, ".native-svg-0000000000000003.cache", noncachePath[]))
		return false;
	if (symlink("/dev/null", linkPath.ptr) != 0 || mkfifo(fifoPath.ptr,
			0x180) != 0 || mkdir(dirPath.ptr, 0x1C0) != 0)
		return false;
	scope (exit)
		rmdir(dirPath.ptr);
	const unrelated = open(otherPath.ptr, O_WRONLY | O_CREAT | O_TRUNC, 0x180);
	if (unrelated < 0)
		return false;
	if (close(unrelated) != 0)
		return false;
	const coincidental = open(noncachePath.ptr, O_WRONLY | O_CREAT | O_TRUNC, 0x180);
	if (coincidental < 0)
		return false;
	enum otherData = "This is an independent regular file, not a native SVG cache record.";
	const written = write(coincidental, otherData.ptr, otherData.length);
	if (close(coincidental) != 0 || written != otherData.length)
		return false;

	SvgData data;
	// A is oldest by publication time, but a genuine verified cache hit
	// refreshes it. B should now be evicted, not A.
	if (!require(cache.load(a, data) == CacheStatus.hit, "LRU hit before eviction"))
		return false;
	if (!require(cache.store(d, svg) && cache.lastEvictionComplete(), "count budget prune"))
		return false;
	if (!require(cache.load(a, data) == CacheStatus.hit && cache.load(b,
			data) == CacheStatus.miss && cache.load(c, data) == CacheStatus.hit
			&& cache.load(d, data) == CacheStatus.hit, "oldest untouched entry evicted"))
		return false;
	stat_t meta;
	if (!require(lstat(linkPath.ptr, &meta) == 0 && S_ISLNK(meta.st_mode)
			&& lstat(fifoPath.ptr, &meta) == 0 && S_ISFIFO(meta.st_mode)
			&& lstat(dirPath.ptr, &meta) == 0 && S_ISDIR(meta.st_mode) && lstat(otherPath.ptr,
			&meta) == 0 && S_ISREG(meta.st_mode) && lstat(noncachePath.ptr, &meta) == 0
			&& S_ISREG(meta.st_mode), "only exact regular cache files evicted"))
		return false;
	if (stat(pd.ptr, &meta) != 0 || meta.st_size <= 0)
		return false;
	const oneRecordBytes = cast(ulong) meta.st_size;

	// Byte budget independently of entry count. All records same length;
	// just-published E is preserved, all older entries removed.
	auto tiny = new DiagramCache;
	if (!tiny.configure(folder.ptr, nativeDiagramVersion, CacheLimits(oneRecordBytes, 128)))
		return false;
	if (!require(tiny.store(e, svg) && tiny.lastEvictionComplete(), "byte budget prune"))
		return false;
	if (!require(tiny.load(e, data) == CacheStatus.hit && tiny.load(a,
			data) == CacheStatus.miss && tiny.load(c, data) == CacheStatus.miss && tiny.load(d,
			data) == CacheStatus.miss, "newly published entry preserved under byte cap"))
		return false;
	// Do not publish an entry larger than the entire configured budget.
	auto impossible = new DiagramCache;
	if (!impossible.configure(folder.ptr, nativeDiagramVersion, CacheLimits(16, 1)))
		return false;
	if (!require(!impossible.store(a, svg) && tiny.load(e, data) == CacheStatus.hit,
			"oversized cache entry rejected without deleting current result"))
		return false;
	return true;
}

private int applicationMain(int argc, char** argv) nothrow
{
	version (D_BetterC) {
	} else {
		import reader.js_engine : consumeJsEngineArgument;

		if (!consumeJsEngineArgument(argc, argv))
			return 2;
	}
	if (argc == 5 || argc == 7)
		return childMode(argc, argv);
	import reader.native_diagrams.gc_hint : explicitElkLayout;

	if (!require(explicitElkLayout(elkSource) && !explicitElkLayout(source)
			&& !explicitElkLayout("---\nconfig:\n  flowchart:\n    layout: elk\n---\nA-->B")
			&& !explicitElkLayout("---\nconfig:\n  layout: elk\n  layout: dagre\n---\nA-->B")
			&& !explicitElkLayout(
			"---\nconfig:\n  layout: elk\n---\n%%{init: {layout: 'dagre'}}%%\nA-->B"),
			"ELK policy hint is explicit and conservative"))
		return 30;
	version (D_BetterC) {
	} else {
		import core.gc.config : config;

		const originalFactor = config.heapSizeFactor;
		const originalIncrement = config.incPoolSize;
		scope (exit)
			assert(config.heapSizeFactor == originalFactor && config.incPoolSize
					== originalIncrement);
	}
	char[4096] executable = 0;
	if (realpath(argv[0], executable.ptr) is null)
		return 1;
	char[128] folder;
	enum pattern = "/tmp/pb740 native-cache-XXXXXX";
	foreach (i, c; pattern)
		folder[i] = c;
	folder[pattern.length] = 0;
	if (mkdtemp(folder.ptr) is null)
		return 1;
	scope (exit)
		cleanup(folder.ptr);

	auto cache = new DiagramCache;
	SvgData result;
	if (!require(cache.configure(folder.ptr), "configure absolute cache"))
		return 2;
	if (!require(cache.load(source, result) == CacheStatus.miss, "cold miss"))
		return 3;
	if (!require(cache.store(source, svg) && cache.load(source,
			result) == CacheStatus.hit && eq(result.text(), svg), "exact hit"))
		return 4;
	// GC-owned immutable bytes survive clearing/reusing the output value.
	auto retained = result;
	result.clear();
	GC.collect();
	if (!require(eq(retained.text(), svg) && retained.cString()[svg.length] == 0,
			"copied immutable SVG payload survives collection"))
		return 29;

	if (!require(cache.load(source[0 .. $ - 1], result) == CacheStatus.miss
			&& !result.text.length, "newline is part of source key"))
		return 5;
	// Force a collision path without finding a mathematical hash collision:
	// a file copied under another source's key must still never hit.
	char[4096] a, b;
	enum other = "flowchart TD\n A[Диаграмма]-->C\n";
	if (!cache.pathFor(source, a[]) || !cache.pathFor(other, b[]) || rename(a.ptr, b.ptr) != 0)
		return 6;
	if (!require(cache.load(other, result) == CacheStatus.miss,
			"exact-source verification under wrong key"))
		return 7;
	if (!cache.store(source, svg))
		return 8;
	auto alternate = new DiagramCache;
	if (!alternate.configure(folder.ptr, "alternate-version")
			|| !alternate.pathFor(source, b[]) || rename(a.ptr, b.ptr) != 0)
		return 8;
	if (!require(alternate.load(source, result) == CacheStatus.miss,
			"exact-version verification under wrong key"))
		return 9;
	if (!cache.store(source, svg))
		return 10;
	int fd = open(a.ptr, O_WRONLY);
	if (fd < 0)
		return 10;
	char c = '!';
	if (lseek(fd, -1, SEEK_END) < 0 || write(fd, &c, 1) != 1 || close(fd) != 0)
		return 10;
	if (!require(cache.load(source, result) == CacheStatus.invalid, "corrupted SVG checksum"))
		return 11;
	unlink(a.ptr);
	if (symlink("/dev/null", a.ptr) != 0)
		return 12;
	if (!require(cache.load(source, result) == CacheStatus.invalid, "symlink cache rejected"))
		return 13;
	unlink(a.ptr);
	if (mkfifo(a.ptr, 0x180) != 0)
		return 14;
	if (!require(cache.load(source, result) == CacheStatus.invalid,
			"FIFO cache rejected without blocking"))
		return 15;
	unlink(a.ptr);
	if (!cache.store(source, svg) || !require(cache.load(source,
			result) == CacheStatus.hit, "atomic replacement"))
		return 16;
	unlink(a.ptr);

	// QEMU user-mode lacks transparent ARM execve without binfmt_misc.
	// Tests may explicitly select a host launcher that invokes QEMU again.
	// The production worker always uses its real native executable.
	const launcher = getenv("PB740_TEST_WORKER");
	WorkerOptions options = WorkerOptions(launcher is null ? executable.ptr
			: launcher, "/test pack", "/test font", 4000);
	DiagramJob job;
	if (!require(job.start(cache, source, options), "launch fixture worker"))
		return 17;
	const tick = nowMs();
	auto status = job.poll();
	if (!require(status == JobStatus.running && nowMs() - tick < 100, "nonblocking launch/poll"))
		return 18;
	if (!require(sourceFiles(folder.ptr) == 1, "worker source owned while running"))
		return 19;
	if (!require(awaitJob(job) == JobStatus.succeeded && job.exitCode() == 0
			&& sourceFiles(folder.ptr) == 0, "worker reaped and temporary source removed"))
		return 20;
	if (!require(cache.load(source, result) == CacheStatus.hit
			&& eq(result.text(), svg), "child published exact cache"))
		return 21;
	if (!require(job.start(cache, elkSource, options)
			&& awaitJob(job) == JobStatus.succeeded && job.exitCode() == 0
			&& sourceFiles(folder.ptr) == 0 && cache.load(elkSource, result) == CacheStatus.hit
			&& eq(result.text(), svg), "explicit ELK startup policy, unchanged source and cache"))
		return 29;
	if (!require(job.start(cache, "fail", options)
			&& awaitJob(job) == JobStatus.failed && job.exitCode() == 37
			&& sourceFiles(folder.ptr) == 0, "nonzero child exit"))
		return 22;
	if (!job.start(cache, "cancel", options))
		return 23;
	job.cancel();
	if (!require(awaitJob(job) == JobStatus.cancelled
			&& sourceFiles(folder.ptr) == 0, "cancel and reap"))
		return 24;
	options.timeoutMs = 30;
	if (!require(job.start(cache, "timeout", options)
			&& awaitJob(job) == JobStatus.failed && sourceFiles(folder.ptr) == 0,
			"timeout terminate and reap"))
		return 25;
	options.timeoutMs = 4000;
	if (!job.start(cache, "cancel", options))
		return 26;
	job.close();
	if (!require(sourceFiles(folder.ptr) == 0 && job.status() == JobStatus.idle, "shutdown cleanup"))
		return 27;
	if (!require(cache.configure(folder.ptr, nativeDiagramVersion,
			CacheLimits(1024 * 1024, 1)) && job.start(cache, source, options)
			&& awaitJob(job) == JobStatus.succeeded && cache.load(source,
			result) == CacheStatus.hit && cache.load(elkSource,
			result) == CacheStatus.miss, "custom retention limits reach the cold worker"))
		return 31;
	job.close();
	if (!evictionTest())
		return 28;
	printf("NATIVE_DIAGRAMS_TEST PASS\n");
	return 0;
}
