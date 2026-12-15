/// Transport/lifecycle regression. The child is this test executable,
/// never a fake production renderer; actual Mermaid reuse is exercised
/// separately with the pinned bundle. The test deliberately sends broken
/// frames and stale/missing cache records to the real parent protocol.
module warm_diagrams_test;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;
import reader.native_diagrams : DiagramCache, WorkerOptions, SvgData,
	CacheStatus, JobStatus, CacheLimits, nativeDiagramVersion;
import reader.native_diagrams.limits_cli : parseCacheLimits;
import reader.native_diagrams.warm_process : WarmDiagramProcess;
import reader.native_diagrams.warm_protocol;
import reader.native_diagrams.record : maxDiagramSourceBytes;
import core.sys.posix.unistd : read, write;
import core.sys.posix.sys.resource : getpriority, setpriority, PRIO_PROCESS;
import core.sys.posix.stdlib : mkdtemp;
import core.stdc.stdlib : getenv;
import core.stdc.errno : errno, EINTR;
import core.thread : Thread;
import core.time : msecs;
import std.conv : to;
import std.string : fromStringz, toStringz;
import std.file : dirEntries, SpanMode, rmdirRecurse, mkdir;
import std.path : absolutePath, buildPath;
import std.datetime.stopwatch : StopWatch, AutoStart;
import std.stdio : writeln, stderr;
import core.gc.config : config;

private enum fixtureSvg = "<svg width=\"1\" height=\"1\"><rect width=\"1\" height=\"1\"/></svg>";

private bool receive(int fd, void[] bytes)
{
	size_t used;
	while (used < bytes.length) {
		const count = read(fd, cast(ubyte*) bytes.ptr + used, bytes.length - used);
		if (count < 0 && errno == EINTR)
			continue;
		if (count <= 0)
			return false;
		used += cast(size_t) count;
	}
	return true;
}

private bool replyTo(int fd, WarmReply reply)
{
	WarmFrame frame;
	return encodeReply(reply, frame) && write(fd, frame.ptr, frame.length) == frame.length;
}

private int childMode(int argc, char** argv)
{
	assert(getpriority(PRIO_PROCESS, 0) >= 10);
	assert(config.heapSizeFactor == 1.8f && config.gc == "conservative");
	assert(config.incPoolSize == 3 * 1024 * 1024 && config.maxPoolSize == 64 * 1024 * 1024);
	if (argv[2].fromStringz == "/die-before-read")
		return 7;
	if (argv[2].fromStringz == "/hang-before-read") {
		Thread.sleep(5_000.msecs);
		return 8;
	}
	const inFd = argv[5].fromStringz.to!int;
	const outFd = argv[6].fromStringz.to!int;
	auto cache = new DiagramCache;
	CacheLimits limits;
	if (argc == 9)
		assert(parseCacheLimits(argv[7], argv[8], limits));
	assert(cache.configure(argv[4], nativeDiagramVersion, limits));
	uint n;
	while (true) {
		WarmFrame frame;
		if (!receive(inFd, frame[]))
			return 0;
		WarmRequest request;
		assert(decodeRequest(frame, request) && request.id == ++n);
		auto source = new char[request.sourceBytes];
		if (!receive(inFd, source))
			return 2;
		if (source == "die")
			return 7;
		if (source == "hang") {
			Thread.sleep(5_000.msecs);
			return 8;
		}
		if (source == "partial") {
			assert(encodeReply(WarmReply(request.id, WarmStatus.success, false,
					n > 1, false), frame));
			assert(write(outFd, frame.ptr, 3) == 3);
			return 0;
		}
		if (source == "warm-error")
			return replyTo(outFd, WarmReply(request.id, WarmStatus.render, false, n > 1, true)) ? 1
				: 2;
		const retire = source == "retire" || source == "retire-delay" || source == "retire-hang";
		const badId = source == "bad-id";
		if (source == "wrong-source")
			assert(cache.store("different-source", fixtureSvg));
		else if (source != "ack-no-cache")
			assert(cache.store(source, fixtureSvg));
		assert(replyTo(outFd, WarmReply(request.id + (badId ? 1 : 0),
				WarmStatus.success, false, n > 1, retire)));
		if (source == "retire-delay")
			Thread.sleep(100.msecs);
		if (source == "retire-hang")
			Thread.sleep(5_000.msecs);
		if (retire || badId)
			return 0;
	}
}

private size_t descriptors()
{
	size_t count;
	foreach (_; dirEntries("/proc/self/fd", SpanMode.shallow))
		++count;
	return count;
}

private JobStatus waitDone(WarmDiagramProcess job)
{
	StopWatch sw = StopWatch(AutoStart.yes);
	while (job.status == JobStatus.running) {
		job.poll();
		assert(sw.peek.total!"msecs" < 10_000, "warm request did not reach terminal status");
		Thread.sleep(1.msecs);
	}
	return job.status;
}

private int applicationMain(int argc, char** argv)
{
	version (D_BetterC) {
	} else {
		import reader.js_engine : consumeJsEngineArgument;

		if (!consumeJsEngineArgument(argc, argv))
			return 2;
	}
	if ((argc == 7 || argc == 9) && argv[1].fromStringz == warmWorkerArgument)
		return childMode(argc, argv);
	const wrapper = getenv("PB740_TEST_WARM_WORKER");
	const executable = (wrapper is null ? argv[0].fromStringz : wrapper.fromStringz)
		.idup.absolutePath;
	assert(setpriority(PRIO_PROCESS, 0, 10) == 0);
	char[] templatePath = ("/tmp/pb740-warm-protocol-XXXXXX\0").dup;
	const temp = mkdtemp(templatePath.ptr);
	assert(temp !is null);
	const directory = temp.fromStringz.idup;
	scope (exit)
		rmdirRecurse(directory);
	auto cache = new DiagramCache;
	assert(cache.configure(directory.toStringz));
	// Distinct cache identity/options force a clean child boundary.
	auto alternate = new DiagramCache;
	auto alternateDir = buildPath(directory, "second");
	mkdir(alternateDir);
	assert(alternate.configure(alternateDir.toStringz));

	const before = descriptors();
	size_t starts, stops, peak;
	auto job = new WarmDiagramProcess(delegate void() nothrow @nogc {
		++starts;
		const active = starts - stops;
		if (active > peak)
			peak = active;
	}, delegate void() nothrow @nogc { ++stops; assert(stops <= starts); });
	scope (exit)
		job.close();
	auto opts = WorkerOptions(executable.toStringz, "/local-pack", "/local-font", 3_000);

	auto mutableInput = "immutable-source-before-transfer".dup;
	assert(job.start(cache, mutableInput, opts));
	mutableInput[] = 'x';
	assert(waitDone(job) == JobStatus.succeeded && job.launched && !job.libraryReused);
	SvgData data;
	assert(cache.load("immutable-source-before-transfer", data) == CacheStatus.hit);
	assert(data.text == fixtureSvg && starts == 1 && stops == 0);
	assert(job.start(cache, "second-source", opts));
	assert(waitDone(job) == JobStatus.succeeded && !job.launched && job.libraryReused);
	assert(starts == 1 && stops == 0);

	auto large = new char[maxDiagramSourceBytes];
	large[] = 'x';
	assert(job.start(cache, large, opts));
	assert(waitDone(job) == JobStatus.succeeded && job.libraryReused);
	assert(job.start(cache, "retire", opts));
	assert(waitDone(job) == JobStatus.succeeded && !job.ownsProcess && starts == 1 && stops == 1);

	foreach (input; ["bad-id", "ack-no-cache", "wrong-source", "partial", "die"]) {
		assert(job.start(cache, input, opts));
		assert(waitDone(job) == JobStatus.failed && !job.ownsProcess
				&& job.canRetryCold, job.error.fromStringz);
		assert(starts == stops);
	}

	assert(job.start(cache, "before-retry", opts));
	assert(waitDone(job) == JobStatus.succeeded);
	assert(job.start(cache, "warm-error", opts));
	assert(waitDone(job) == JobStatus.failed && job.canRetryCold && !job.ownsProcess);
	assert(job.start(cache, "warm-error", opts));
	assert(waitDone(job) == JobStatus.failed && !job.canRetryCold && !job.ownsProcess);

	assert(job.start(cache, "retire-delay", opts));
	assert(waitDone(job) == JobStatus.succeeded && !job.ownsProcess);
	assert(job.exitCode == 0);
	assert(job.start(cache, "retire-hang", opts));
	assert(waitDone(job) == JobStatus.succeeded && !job.ownsProcess);

	// Force the writer to encounter a closed pipe while a maximum-length
	// request is outstanding. SIGPIPE must not terminate this test/reader.
	opts.packPath = "/die-before-read";
	assert(job.start(cache, large, opts));
	assert(waitDone(job) == JobStatus.failed && !job.ownsProcess && job.canRetryCold);
	opts.packPath = "/hang-before-read";
	assert(job.start(cache, large, opts));
	job.poll(); // partial nonblocking pipe transfer
	job.cancel();
	assert(waitDone(job) == JobStatus.cancelled && !job.ownsProcess);
	opts.packPath = "/local-pack";

	opts.timeoutMs = 100;
	assert(job.start(cache, "hang", opts));
	assert(waitDone(job) == JobStatus.failed && !job.ownsProcess && !job.canRetryCold);
	opts.timeoutMs = 3_000;
	assert(job.start(cache, "hang", opts));
	StopWatch delivery = StopWatch(AutoStart.yes);
	while (!job.requestDelivered && job.status == JobStatus.running) {
		job.poll();
		assert(delivery.peek.total!"msecs" < 2_000);
		Thread.sleep(1.msecs);
	}
	job.cancel();
	assert(waitDone(job) == JobStatus.cancelled && !job.ownsProcess && !job.canRetryCold);

	assert(job.start(cache, "different-cache", opts));
	assert(waitDone(job) == JobStatus.succeeded);
	assert(job.start(alternate, "other-cache", opts));
	assert(waitDone(job) == JobStatus.succeeded && job.launched && !job.libraryReused);
	assert(alternate.load("other-cache", data) == CacheStatus.hit);
	assert(cache.load("other-cache", data) == CacheStatus.miss);
	// A changed retention policy at the same path must retire the old
	// worker; both newly launched and reused requests obey the new policy.
	assert(alternate.configure(alternateDir.toStringz, nativeDiagramVersion,
			CacheLimits(1024 * 1024, 1)));
	assert(job.start(alternate, "limited-1", opts));
	assert(waitDone(job) == JobStatus.succeeded && job.launched && !job.libraryReused);
	assert(alternate.load("limited-1", data) == CacheStatus.hit);
	assert(alternate.load("other-cache", data) == CacheStatus.miss);
	assert(job.start(alternate, "limited-2", opts));
	assert(waitDone(job) == JobStatus.succeeded && !job.launched && job.libraryReused);
	assert(alternate.load("limited-2", data) == CacheStatus.hit);
	assert(alternate.load("limited-1", data) == CacheStatus.miss);
	job.close();
	job.close(); // explicit idempotent lifecycle
	assert(!job.ownsProcess && starts == stops && peak == 1);
	auto idle = new WarmDiagramProcess(delegate void() nothrow @nogc { ++starts; },
			delegate void() nothrow @nogc { ++stops; }, 50);
	scope (exit)
		idle.close();
	assert(idle.start(cache, "idle-expiry", opts));
	assert(waitDone(idle) == JobStatus.succeeded && idle.ownsProcess);
	Thread.sleep(100.msecs);
	StopWatch idleWait = StopWatch(AutoStart.yes);
	while (idle.ownsProcess) {
		idle.serviceIdle();
		assert(idleWait.peek.total!"msecs" < 2_000);
		Thread.sleep(1.msecs);
	}
	assert(starts == stops);
	assert(descriptors() == before, "warm transport leaked a descriptor");
	writeln("WARM_TRANSPORT PASS started=", starts, " reaped=", stops, " peak_owned=", peak);
	return 0;
}
