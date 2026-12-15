/// Exercise the real bounded two-thread scheduler using actual isolated
/// KaTeX jobs, GC during reading, cache reuse, cancellation and failed spawn.
module native_queue_concurrency;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;
import dreader.session : NativeReaderSession, NativeSessionOptions, NativeSessionTick;
import dreader.media.controller : QueueOptions;
import reader.native_diagrams : WorkerOptions;
import reader.native_media : MediaWorkerOptions;
import core.memory : GC;
import core.thread : Thread;
import core.time : msecs;
import std.datetime.stopwatch : StopWatch, AutoStart;
import std.file : write, mkdir, exists, dirEntries, SpanMode;
import std.path : buildPath, baseName;
import std.string : fromStringz, toStringz;
import std.algorithm.searching : startsWith;
import std.exception : enforce;
import std.stdio : writeln, stderr;

private enum firstFormula = "$$\n\\sum_{j=1}^{20} j=\\frac{20(21)}{2}\n$$\n\n";
private enum secondFormula = "$$\n\\sqrt{a^2+b^2}+\\frac{3}{5}\n$$\n\n";
private enum bookStart = "# Параллельная отрисовка\n\n"
	~ firstFormula ~ secondFormula ~ "## Чтение\n\n";

private void noTemporarySources(string cache)
{
	foreach (entry; dirEntries(cache, SpanMode.shallow))
		enforce(!entry.name.baseName.startsWith(".native-source-"),
				"Owned temporary worker source was not removed: " ~ entry.name);
}

private string freshCache(string output, string label)
{
	auto result = buildPath(output, label);
	enforce(!exists(result), "Concurrency test requires new cache directories");
	mkdir(result);
	return result;
}

private void drain(NativeReaderSession session, bool expectFailures = false)
{
	StopWatch total = StopWatch(AutoStart.yes);
	while (session.busy) {
		StopWatch tick = StopWatch(AutoStart.yes);
		const event = session.tick();
		const ms = tick.peek.total!"msecs";
		enforce(event != NativeSessionTick.error, "Reader tick failed");
		if (!expectFailures)
			enforce(event != NativeSessionTick.jobFailed, "Worker failed");
		if (event == NativeSessionTick.running)
			enforce(ms < 500, "Background poll blocked reader");
		enforce(total.peek.total!"msecs" < 180_000, "Background test deadline");
		Thread.sleep(10.msecs);
	}
}

private int applicationMain(int argc, char** argv)
{
	if (argc != 9) {
		stderr.writeln("Usage: queue-concurrency REGULAR MONO MERMAID_PACK MEDIA_PACK MATH_FONTS MERMAID_WORKER MEDIA_WORKER NEW_OUTPUT_DIR");
		return 2;
	}
	try {
		const output = argv[8].fromStringz.idup;
		enforce(!exists(output), "Concurrency test result directory already exists");
		mkdir(output);
		// Three sections: two distinct visible media requests, ordinary
		// scrollable text, and an exact repeat of an earlier request.
		auto source = bookStart;
		foreach (_; 0 .. 70)
			source ~= "Документ доступен при отрисовке формул. Страница сохраняет текстовый якорь.\n\n";
		source ~= "## Повтор формулы\n\n" ~ firstFormula;
		auto document = buildPath(output, "parallel.md");
		write(document, source);

		NativeSessionOptions options;
		options.regularFontPath = argv[1];
		options.monoFontPath = argv[2];
		options.background = true;
		options.restoreBookmark = false;
		options.localImages = false;
		options.queue = QueueOptions(WorkerOptions(argv[6], argv[3], argv[2],
				120_000), MediaWorkerOptions(argv[7], argv[4], argv[1],
				argv[2], argv[5], 120_000), 2);
		auto session = new NativeReaderSession;
		scope (exit)
			session.close();

		auto cache = freshCache(output, "parallel-cache");
		options.cacheDirectory = cache.toStringz;
		enforce(session.open(document.toStringz, options), "Cannot open parallel test document");
		enforce(session.busy && session.queueStats.started == 2 && session.queueStats.peakActive == 2,
				"Two distinct visible jobs were not accepted together");
		// Refresh of unchanged position must deduplicate active requests.
		enforce(session.gotoSection(0, 0) && session.queueStats.started == 2,
				"Same visible requests queued more than once");
		StopWatch navigate = StopWatch(AutoStart.yes);
		enforce(session.gotoSection(1, 120), "Cannot navigate to text while two tasks are active");
		const navigationMs = navigate.peek.total!"msecs";
		const reading = session.position;
		enforce(session.busy && session.queueStats.started == 2,
				"Navigation lost background ownership");
		// Stop-the-world GC must see GC-owned immutable snapshots in both D
		// threads; neither task references the now-replaced foreground tree.
		StopWatch collect = StopWatch(AutoStart.yes);
		GC.collect();
		const collectMs = collect.peek.total!"msecs";
		drain(session);
		const stats = session.queueStats;
		enforce(stats.started == 2 && stats.ready == 2 && stats.failed == 0 && stats.processesStarted == 2
				&& stats.peakConcurrentProcesses == 2,
				"Two real renderer processes did not overlap and finish");
		enforce(session.position == reading, "Old-section completion changed reading position");
		enforce(session.gotoSection(0, 0) && session.mediaStats.mathHits == 2
				&& !session.busy, "Both concurrent cache records must be available");
		enforce(session.gotoSection(2, 0) && session.mediaStats.mathHits == 1 && !session.busy
				&& session.queueStats.started == 2,
				"Repeated content was re-rendered instead of reused");
		noTemporarySources(cache);
		writeln("QUEUE_CONCURRENT status=PASS accepted=", stats.started,
				" ready=", stats.ready, " peak_active=", stats.peakActive,
				" peak_processes=", stats.peakConcurrentProcesses,
				" navigation_ms=", navigationMs, " gc_ms=", collectMs);
		session.close();

		cache = freshCache(output, "cancel-cache");
		options.cacheDirectory = cache.toStringz;
		enforce(session.open(document.toStringz, options) && session.busy, "No work to cancel");
		StopWatch launch = StopWatch(AutoStart.yes);
		while (session.queueStats.peakConcurrentProcesses < 1 && launch.peek.total!"msecs" < 10_000)
			Thread.sleep(2.msecs);
		enforce(session.queueStats.peakConcurrentProcesses >= 1,
				"Cancellation did not exercise process ownership");
		StopWatch shutdown = StopWatch(AutoStart.yes);
		session.close();
		const shutdownMs = shutdown.peek.total!"msecs";
		enforce(!session.busy && shutdownMs < 10_000, "Queue shutdown did not join promptly");
		noTemporarySources(cache);
		session.close(); // idempotent explicit shutdown
		writeln("QUEUE_CANCEL status=PASS shutdown_ms=", shutdownMs);

		cache = freshCache(output, "failed-cache");
		options.cacheDirectory = cache.toStringz;
		auto missingWorker = buildPath(output, "nonexistent-render-worker");
		options.queue.localMedia.executable = missingWorker.toStringz;
		enforce(session.open(document.toStringz, options) && session.busy, "No work to fail");
		drain(session, true);
		enforce(session.queueStats.failed == 2 && session.queueStats.started == 2,
				"Worker launch failure not delivered exactly once per key");
		enforce(session.refresh() && !session.busy && session.queueStats.started == 2
				&& session.queueStats.suppressed >= 2, "Failed work was retried continuously");
		noTemporarySources(cache);
		session.close();
		writeln("QUEUE_FAILURE_SUPPRESSION status=PASS");
		return 0;
	} catch (Exception error) {
		stderr.writeln("QUEUE_CONCURRENT status=FAIL reason=", error.msg);
		return 1;
	}
}
