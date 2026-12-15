/// A bounded long-reading diagnostic using the real foreground controller,
/// original large Markdown and a cached mixed-media document. Forced GC is
/// confined to explicit checkpoints and measured separately from reading.
module ui_soak_test;
import ui.controller : UiController;
import ui.contract : UiAction, UiPage;
import ui.paths : UiPaths;
import ui.platform.events : UiEvent, UiEventKind;
import dreader.session : NativeSessionError;
import core.memory : GC;
import core.thread : Thread;
import core.time : MonoTime, msecs, seconds;
import std.algorithm : max, sort, startsWith;
import std.conv : to;
import std.file : readText, dirEntries, SpanMode;
import std.path : buildPath;
import std.stdio : writefln, stdout;
import std.string : split, splitLines;

private size_t countEntries(string path)
{
	size_t count;
	foreach (entry; dirEntries(path, SpanMode.shallow))
		++count;
	return count;
}

// Diagnostic only: the legacy glibc mallinfo ABI is available in the
// device SDK. These values exclude the QEMU host allocator; for the bounded
// workloads here, the signed-int fields cannot overflow.
private struct MallInfo {
	int arena, ordblks, smblks, hblks, hblkhd, usmblks, fsmblks, uordblks, fordblks, keepcost;
}

extern (C) private MallInfo mallinfo() nothrow @nogc;

private struct Snapshot {
	size_t used, free, fd, tasks;
	ulong allocations, rss, hwm, collections;
	long pauseUs, maxPauseUs;
	MallInfo nativeHeap;
}

private Snapshot capture()
{
	const stat = GC.stats;
	const profile = GC.profileStats;
	auto sample = Snapshot(stat.usedSize, stat.freeSize, 0, 0, stat.allocatedInCurrentThread,
			0, 0, profile.numCollections, profile.totalPauseTime.total!"usecs",
			profile.maxPauseTime.total!"usecs", mallinfo());
	foreach (line; readText("/proc/self/status").splitLines) {
		if (line.startsWith("VmRSS:"))
			sample.rss = line.split[1].to!ulong;
		if (line.startsWith("VmHWM:"))
			sample.hwm = line.split[1].to!ulong;
	}
	sample.fd = countEntries("/proc/self/fd");
	sample.tasks = countEntries("/proc/self/task");
	assert(sample.rss && sample.hwm && sample.fd && sample.tasks, "Missing Linux process metrics");
	return sample;
}
// Track explicit collections independently of spontaneous runtime GC.
private ulong forcedCollections, rssPeak, hwmPeak;
private long forcedPauseUs;
private Snapshot checkpoint(string phase, uint round, bool collect = false)
{
	const before = GC.profileStats;
	const began = MonoTime.currTime;
	if (collect)
		GC.collect();
	const gcUs = (MonoTime.currTime - began).total!"usecs";
	const after = GC.profileStats;
	if (collect) {
		forcedCollections += after.numCollections - before.numCollections;
		forcedPauseUs += (after.totalPauseTime - before.totalPauseTime).total!"usecs";
	}
	const s = capture();
	rssPeak = max(rssPeak, s.rss);
	hwmPeak = max(hwmPeak, s.hwm);
	writefln("SOAK_SAMPLE phase=%s round=%s forced=%s collect_us=%s used=%s free=%s "
			~ "allocated_thread=%s rss_kib=%s hwm_kib=%s fds=%s tasks=%s "
			~ "collections=%s pause_us=%s max_pause_us=%s malloc_used=%s malloc_mapped=%s malloc_arena=%s malloc_free=%s",
			phase, round, cast(uint) collect, gcUs, s.used, s.free,
			s.allocations, s.rss, s.hwm, s.fd, s.tasks, s.collections,
			s.pauseUs, s.maxPauseUs, s.nativeHeap.uordblks,
			s.nativeHeap.hblkhd, s.nativeHeap.arena, s.nativeHeap.fordblks);
	stdout.flush();
	return s;
}

private final class LatencySeries {
	private long[] values;
	private size_t cursor;
	this(size_t size)
	{
		values.length = size;
	}

	void record(MonoTime began)
	{
		assert(cursor < values.length);
		values[cursor++] = (MonoTime.currTime - began).total!"usecs";
	}

	void report(string kind)
	{
		auto ordered = values[0 .. cursor];
		assert(ordered.length);
		ordered.sort;
		writefln("SOAK_TIMING kind=%s operations=%s median_us=%s p95_us=%s max_us=%s", kind,
				cursor, ordered[(cursor - 1) / 2], ordered[(cursor * 95 - 1) / 100], ordered[$ - 1]);
	}
}

private void readingValid(UiController app)
{
	auto reader = app.reading.session;
	assert(reader.isOpen && app.page == UiPage.reading && app.surface !is null);
	assert(reader.errorCode == NativeSessionError.none, "Native foreground operation failed");
	assert(reader.position.section < reader.model.sectionCount);
}

private void open(UiController app, string filename)
{
	assert(app.openFile(filename), app.errorMessage);
	app.event(UiEvent(UiEventKind.show));
	readingValid(app);
}

private void idle(UiController app)
{
	const until = MonoTime.currTime + 240.seconds;
	while (app.busy) {
		app.event(UiEvent(UiEventKind.timer));
		assert(MonoTime.currTime < until, "Timed out waiting for test media");
		Thread.sleep(25.msecs);
	}
	assert(app.reading.session.queueStats.failed == 0, "Warm fixture renderer failed");
	readingValid(app);
}

private void mixedMedia(UiController app, string filename)
{
	open(app, filename);
	const sections = app.reading.session.model.sectionCount;
	foreach (section; 0 .. sections) {
		assert(app.reading.session.gotoSection(section));
		app.event(UiEvent(UiEventKind.show));
		idle(app);
	}
}

private void emptyThread()
{
}

private int threadProbe(uint rounds)
{
	const base = checkpoint("thread_base", 0, true);
	// Six thread births match three book switches with two render lanes.
	// No UI, media, fonts, files or worker child processes are involved.
	size_t primedTasks;
	foreach (round; 1 .. rounds + 1) {
		foreach (pair; 0 .. 3) {
			auto first = new Thread(&emptyThread);
			auto second = new Thread(&emptyThread);
			first.start();
			second.start();
			first.join();
			second.join();
		}
		const current = checkpoint("thread_only", round, true);
		// The first collection may start Druntime's helper pool.
		if (round == 1)
			primedTasks = current.tasks;
		assert(current.fd == base.fd && current.tasks <= primedTasks);
	}
	writefln("SOAK_RESULT status=PASS profile=thread-probe rounds=%s threads_created=%s rss_sample_peak_kib=%s rss_hwm_kib=%s",
			rounds, rounds * 6, rssPeak, hwmPeak);
	return 0;
}

int main(string[] args)
{
	assert(args.length == 5,
			"usage: ui_soak_test APP_ROOT DOCS_DIR ROUNDS cycle|sustained|thread-probe");
	const rounds = args[3].to!uint;
	assert(rounds >= 2 && rounds <= 50);
	if (args[4] == "thread-probe")
		return threadProbe(rounds);
	const sustained = args[4] == "sustained";
	assert(sustained || args[4] == "cycle", "Invalid soak profile");
	const guide = buildPath(args[2], "guide.md");
	const media = buildPath(args[2], "soak-media.md");
	const small = buildPath(args[2], "soak-small.md");
	enum size_t[8] sampleSections = [0, 3, 5, 7, 10, 13, 16, 18];
	auto jumps = new LatencySeries(rounds * sampleSections.length);
	auto steps = new LatencySeries(rounds * sampleSections.length * 2);
	auto opens = new LatencySeries(rounds);
	const start = checkpoint("process_start", 0, true);
	const initialManualCollections = forcedCollections;
	const initialManualPauseUs = forcedPauseUs;
	auto app = new UiController(UiPaths.fromRoot(args[1], args[2]));
	scope (exit)
		if (app !is null)
			app.shutdown();
	assert(app.start(1404, 1872));
	if (app.preferences.paged) {
		app.command(UiAction.settings);
		app.command(UiAction.togglePaged);
		app.command(UiAction.apply);
	}
	assert(!app.preferences.paged);
	// Prime only the small fixture, not every block in the real guide.
	mixedMedia(app, media);
	assert(app.reading.session.queueStats.ready > 0);
	open(app, small);
	const base = checkpoint("closed_book_baseline", 0, true);
	size_t peakUsed, activeNavigation, guideFailures, guideStarted, guideReady;
	size_t maxPostGuide, maxPostCloseGrowth, firstGuideLive, lastGuideLive;
	foreach (round; 1 .. rounds + 1) {
		auto began = MonoTime.currTime;
		if (!sustained || round == 1) {
			open(app, guide);
			opens.record(began);
		}
		assert(app.reading.session.model.sectionCount > sampleSections[$ - 1]
				&& app.reading.session.model.sourceBytes >= 160_000,
				"The soak guide needs at least 19 sections and 160 KB of Markdown");
		foreach (i; 0 .. sampleSections.length) {
			const section = sampleSections[sustained || round % 2 ? i : sampleSections.length - i
				- 1];
			auto reader = app.reading.session;
			began = MonoTime.currTime;
			assert(reader.gotoSection(section));
			app.event(UiEvent(UiEventKind.show));
			jumps.record(began);
			readingValid(app);
			if (app.busy)
				++activeNavigation;
			peakUsed = max(peakUsed, GC.stats.usedSize);
			foreach (kind; [UiEventKind.next, UiEventKind.previous]) {
				began = MonoTime.currTime;
				app.event(UiEvent(kind));
				steps.record(began);
				readingValid(app);
				if (app.busy)
					++activeNavigation;
				peakUsed = max(peakUsed, GC.stats.usedSize);
			}
		}
		const queue = app.reading.session.queueStats;
		if (!sustained || round == rounds) {
			guideFailures += queue.failed;
			guideStarted += queue.started;
			guideReady += queue.ready;
		}
		const live = checkpoint("guide_before_gc", round);
		peakUsed = max(peakUsed, live.used);
		// The sustained profile leaves the same document open and does not
		// force a collection between its first and last sweep.
		if (!sustained || round == 1 || round == rounds) {
			const after = checkpoint("guide_after_gc", round, true);
			if (round == 1)
				firstGuideLive = after.used;
			lastGuideLive = after.used;
			maxPostGuide = max(maxPostGuide, after.used);
		}
		if (sustained && round < rounds)
			continue;
		// Switching books is real UI behavior: it cancels outstanding
		// work and releases document-specific DOMs and caches.
		mixedMedia(app, media);
		assert(app.reading.session.queueStats.started == 0, "Warm media should need no new jobs");
		const warm = checkpoint("warm_media", round);
		peakUsed = max(peakUsed, warm.used);
		open(app, small);
		const closed = checkpoint("closed_book", round, true);
		assert(closed.fd == base.fd, "File descriptors grew after switching books");
		// A conservative GC may start helpers lazily; idle document lanes
		// already exist at this baseline.
		assert(closed.tasks <= base.tasks + 2, "Worker threads grew after switching books");
		maxPostCloseGrowth = max(maxPostCloseGrowth, closed.used > base.used
				? closed.used - base.used : 0);
	}
	// Check retained heap after collection, not RSS allocator reserves or
	// QEMU's own memory on ARM. No forced GC during the timed reading path.
	assert(maxPostCloseGrowth <= 4 * 1024 * 1024,
			"Unexpected retained GC growth across document switches");
	const guideGrowth = lastGuideLive > firstGuideLive ? lastGuideLive - firstGuideLive : 0;
	if (sustained)
		assert(guideGrowth <= 4 * 1024 * 1024,
				"Unexpected retained GC growth while reading one book");
	assert(peakUsed <= 64 * 1024 * 1024, "Foreground GC live peak exceeded diagnostic budget");
	assert(activeNavigation > 0, "No foreground navigation concurrent with a media job");
	jumps.report("section_jump");
	steps.report("page_step");
	opens.report("open_guide");
	app.shutdown();
	app = null;
	const final_ = checkpoint("process_closed", rounds, true);
	assert(final_.fd <= start.fd, "File descriptors leaked after shutdown");
	assert(final_.tasks <= base.tasks, "Worker lanes remain after shutdown");
	// The process-start collection is excluded from the workload counters.
	const allCollections = final_.collections - start.collections;
	const allPauseUs = final_.pauseUs - start.pauseUs;
	const manualCollections = forcedCollections - initialManualCollections;
	const manualPauseUs = forcedPauseUs - initialManualPauseUs;
	writefln("SOAK_RESULT status=PASS profile=%s rounds=%s navigation=%s nav_while_busy=%s guide_jobs=%s "
			~ "guide_ready=%s guide_failures=%s used_peak=%s post_guide_gc_peak=%s "
			~ "retained_guide_growth=%s post_close_gc_growth=%s rss_sample_peak_kib=%s rss_hwm_kib=%s "
			~ "collections=%s forced_collections=%s auto_collections=%s pause_us=%s "
			~ "forced_pause_us=%s auto_pause_us=%s max_pause_us=%s final_fds=%s final_tasks=%s",
			args[4], rounds, rounds * sampleSections.length * 3,
			activeNavigation, guideStarted, guideReady, guideFailures,
			peakUsed, maxPostGuide, guideGrowth, maxPostCloseGrowth, rssPeak,
			hwmPeak, allCollections, manualCollections,
			allCollections - manualCollections,
			allPauseUs, manualPauseUs, allPauseUs - manualPauseUs,
			final_.maxPauseUs, final_.fd, final_.tasks);
	return 0;
}
