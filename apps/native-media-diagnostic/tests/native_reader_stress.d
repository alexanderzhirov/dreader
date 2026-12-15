/// Actual long-document reading/render stress, not a renderer benchmark.
/// Headless foreground linked without JavaScript; every cold media request
/// goes through the production bounded queue/isolated worker API.
module native_reader_stress;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;

import dreader.session : NativeReaderSession, NativeSessionOptions,
	NativeSessionTick, SearchResults;
import native_reader_stress_fixture : StressFixture, StressTarget, stressUnits,
	extraMedia, createStressFixture, selectedTargets;
import native_reader_stress_probe : TimingSeries, ProcessSample, SurfaceDigest, CacheInventory, processCheckpoint,
	stressCollect, checkClosed, checkNoChildren, inventory, stressEviction, stressLog;
import dreader.media.controller : QueueOptions, QueueKind, QueueMetrics, maxRenderWorkers;
import dreader.media.queue.types : kindName;
import dreader.diagrams.source : MermaidSource, isMermaidBlock, extractMermaidSource;
import pbengine.dom : invalidNode;
import reader.native_diagrams : WorkerOptions;
import reader.native_media : MediaWorkerOptions;
import reader.navigation : Position, PositionLoadResult;
import core.memory : GC;
import core.thread : Thread;
import core.time : MonoTime, msecs, seconds;
import std.digest.sha : sha256Of;
import std.exception : enforce;
import std.file : exists, mkdir, getSize;
import std.path : buildPath;
import std.format : format;
import std.stdio : writeln, stderr;
import std.string : fromStringz, toStringz;
import std.algorithm.comparison : min;
import std.algorithm.iteration : map;

private enum workerTimeout = 240_000u;
private enum allowedNavigationMicros = 5_000_000L;
private enum allowedRunningPollMicros = 2_000_000L;

/// Explicit lifetime: every reader session owns its real cache, fonts,
/// bounded render queue and worker children. The harness never retains
/// foreground DOM pointers across navigations or close().
private final class StressRunner {
	private NativeReaderSession reader;
	private StressFixture fixture;
	private StressTarget[] targets;
	private NativeSessionOptions opts;
	private string output, cache, state;
	private bool smoke, requireReuse;
	private Position bookmark;
	private SurfaceDigest[] coldPixels;
	private string firstDiagramSource;
	private TimingSeries navigation, pollRunning, pollRepaint, opening, closing, searching;
	private size_t navWhileBusy, repaintEvents;
	private ProcessSample baseline;
	private CacheInventory coldInventory;

	this(string output, StressFixture fixture, const ref NativeSessionOptions opts,
			bool smoke, bool requireReuse)
	{
		this.output = output;
		this.fixture = fixture;
		this.opts = opts;
		this.smoke = smoke;
		this.requireReuse = requireReuse;
		targets = selectedTargets(fixture, smoke);
		coldPixels = new SurfaceDigest[targets.length];
		cache = buildPath(output, "cache");
		state = buildPath(output, "state");
		mkdir(cache);
		mkdir(state);
		this.opts.cacheDirectory = cache.toStringz;
		this.opts.stateDirectory = state.toStringz;
		reader = new NativeReaderSession;
	}

	private void check(bool ok, string what)
	{
		if (!ok) {
			const detail = reader.error().fromStringz;
			throw new Exception(format!"%s (session_error=%s section=%s offset=%s detail=%s)"(what,
					reader.errorCode, reader.position.section, reader.position.offset, detail));
		}
	}

	private void open(bool restore)
	{
		opts.restoreBookmark = restore;
		const before = MonoTime.currTime;
		check(reader.open(fixture.path.toStringz, opts) && reader.isOpen
				&& reader.model.sectionCount == fixture.sections
				&& reader.surface.valid, "Cannot open actual large Markdown document");
		opening.add(before);
		if (restore)
			check(reader.lastBookmarkLoad == PositionLoadResult.ok
					&& reader.position == bookmark, "Persisted reading position changed");
	}

	private void close()
	{
		const before = MonoTime.currTime;
		reader.close();
		closing.add(before);
		enforce(!reader.isOpen && !reader.busy && reader.surface is null,
				"Reader close did not release foreground and background ownership");
		enforce(closing.last < 10_000_000, "Queue shutdown did not join promptly");
	}

	private void recordNavigation(MonoTime before, bool wasBusy)
	{
		navigation.add(before);
		if (wasBusy)
			++navWhileBusy;
		enforce(navigation.last < allowedNavigationMicros,
				"Navigation unexpectedly blocked (5 s stress guard)");
		enforce(reader.surface.valid && reader.metrics.paintedGlyphs > 0,
				"Published viewport lost readable text/pixels");
	}

	private void go(size_t section, double offset = 0)
	{
		const busy = reader.busy, before = MonoTime.currTime;
		check(reader.gotoSection(section, offset)
				&& reader.position.section == section, "Cannot navigate to section");
		recordNavigation(before, busy);
	}

	private void scroll(double offset)
	{
		const section = reader.position.section;
		const busy = reader.busy, before = MonoTime.currTime;
		check(reader.scrollTo(offset) && reader.position.section == section, "Text scroll failed");
		recordNavigation(before, busy);
	}

	private void page(int direction)
	{
		const section = reader.position.section;
		const busy = reader.busy, before = MonoTime.currTime;
		check(reader.page(direction) && reader.position.section == section,
				"Text page turn escaped its section");
		recordNavigation(before, busy);
	}

	private void seekUnicodeText()
	{
		auto hits = new SearchResults;
		const active = reader.busy, before = MonoTime.currTime;
		check(reader.search(fixture.searchMarker, hits) && hits.count == 1
				&& !hits.truncated, "Search of large document lost its unique text anchor");
		searching.add(before);
		const jumpBefore = MonoTime.currTime;
		check(reader.jump(hits.hits[0])
				&& reader.position.section == fixture.readings[$ - 1]
				&& reader.metrics.targetAnchorFound,
				"Search result cannot be reached while rendering");
		recordNavigation(jumpBefore, active);
	}

	private void readTextSection(size_t section, size_t steps = 4)
	{
		go(section, 0);
		check(reader.maxScroll > opts.height * 2, "Generated text section is not scrollable");
		scroll(160);
		page(1);
		page(-1);
		foreach (i; 0 .. steps)
			scroll((i * 137 + 200) % (reader.maxScroll + 1));
	}

	/// Stay on the current view until the queue has accepted `count`
	/// requests; completions may repaint, but must not move the reader.
	private void awaitStarted(size_t count)
	{
		const reading = reader.position;
		const start = MonoTime.currTime;
		while (reader.queueStats.started < count) {
			const event = reader.tick();
			check(event != NativeSessionTick.error && event != NativeSessionTick.jobFailed,
					"Background media render failed while a request waited for a lane");
			if (event == NativeSessionTick.repainted)
				++repaintEvents;
			check(reader.position == reading, "Waiting for a lane changed the reading anchor");
			enforce((MonoTime.currTime - start).total!"msecs" < workerTimeout + 30_000,
					"Deferred visible request never received a lane");
			Thread.sleep(10.msecs);
		}
	}

	private void drain()
	{
		const reading = reader.position;
		const start = MonoTime.currTime;
		while (reader.busy) {
			const before = MonoTime.currTime;
			const event = reader.tick();
			check(event != NativeSessionTick.error
					&& event != NativeSessionTick.jobFailed, "Background media render failed");
			if (event == NativeSessionTick.running) {
				pollRunning.add(before);
				enforce(pollRunning.last < allowedRunningPollMicros,
						"Background poll blocked reading (2 s stress guard)");
			} else if (event == NativeSessionTick.repainted) {
				++repaintEvents;
				pollRepaint.add(before);
			}
			check(reader.position == reading, "Completion changed unrelated reading anchor");
			enforce((MonoTime.currTime - start).total!"msecs" < workerTimeout + 30_000,
					"Stress render pair exceeded bounded deadline");
			Thread.sleep(10.msecs);
		}
	}

	private void verifyReady(StressTarget target)
	{
		go(target.section);
		const media = reader.mediaStats;
		const diagram = reader.mermaidStats;
		bool hit;
		final switch (target.kind) {
		case QueueKind.none:
			assert(0);
		case QueueKind.mermaid:
			hit = diagram.visible == 1 && diagram.hits == 1
				&& !diagram.misses && !diagram.invalid && !diagram.ioErrors
				&& !diagram.renderErrors && !diagram.sourceErrors;
			break;
		case QueueKind.chart:
			hit = media.chartVisible == 1 && media.chartHits == 1;
			break;
		case QueueKind.math:
			hit = media.mathVisible == 1 && media.mathHits == 1;
			break;
		case QueueKind.highlight:
			hit = media.highlightVisible == 1 && media.highlightHits == 1
				&& !media.highlightRaw && !media.highlightErrors && !media.highlightInvalid;
			break;
		case QueueKind.inlineMath:
			hit = media.inlineVisible == 1 && media.inlineHits == 1
				&& !media.inlineRaw && !media.inlineErrors && !media.inlineInvalid;
			break;
		case QueueKind.drawio:
			hit = media.drawioVisible == 1 && media.drawioHits == 1;
			break;
		}
		check(hit && !reader.busy && !media.invalid && !media.ioErrors
				&& !media.renderErrors && !media.sourceErrors && !media.pendingOverflow,
				format!"Expected visible, rendered cache hit for kind %s at section %s"(target.kind,
				target.section));
		// Retain exact source, not a DOM pointer, for a separate bounded
		// eviction probe of the actual completed Mermaid result.
		if (!firstDiagramSource.length && target.kind == QueueKind.mermaid && target.unit == 0) {
			auto tree = reader.currentTree;
			for (auto node = tree.root; node != invalidNode; node = tree.nextInTree(node)) {
				if (!isMermaidBlock(tree, node))
					continue;
				MermaidSource input;
				check(extractMermaidSource(tree, node, input), "Cannot recover actual cache source");
				firstDiagramSource = input.text.idup;
				break;
			}
			enforce(firstDiagramSource.length, "Missing actual Mermaid source");
		}
	}

	private SurfaceDigest visibleDigest()
	{
		return sha256Of(reader.surface.pixels);
	}

	private void verifyRepeats()
	{
		const accepted = reader.queueStats.started;
		foreach (target; fixture.repeats)
			verifyReady(target);
		check(reader.queueStats.started == accepted,
				"Identical source rendered again instead of using persistent cache");
	}

	private void traverseText()
	{
		// Visit *all* ordinary sections in both profiles. The smoke profile
		// limits only actual media work, not the document/model/navigation
		// workload. No offscreen media jobs should be created by this walk.
		const accepted = reader.queueStats.started;
		foreach (section; fixture.readings) {
			go(section, 0);
			scroll(120);
			page(1);
			page(-1);
		}
		check(reader.queueStats.started == accepted && !reader.busy,
				"Offscreen media was scheduled while reading text");
	}

	private void cold()
	{
		open(false);
		const initial = reader.imageStats;
		check(initial.png >= 1 && initial.jpeg >= 1 && initial.svg >= 1
				&& initial.decoded >= 3 && !reader.busy && reader.queueStats.started == 0,
				"Actual local PNG/JPEG/SVG did not decode on initial page");
		check(reader.capture(buildPath(output, "reading-start.png").toStringz),
				"Cannot capture initial text viewport");
		processCheckpoint("cold-open");

		// Two visible requests from distinct sections occupy the bounded
		// worker lanes. Navigate immediately to unrelated text, without
		// waiting for either renderer, then acknowledge completions.
		foreach (base; 0 .. (targets.length + 1) / 2) {
			const start = base * 2, end = min(start + 2, targets.length);
			const before = reader.queueStats.started;
			foreach (i; start .. end) {
				// Lane zero keeps a loaded Mermaid library and explicit-
				// language code runs only on the warm highlight lane, so a
				// second non-Mermaid request may wait for the busy lane
				// instead of closing a library. It must then start exactly
				// once, when that lane frees; Mermaid never waits here.
				go(targets[i].section);
				const waiting = reader.queueStats.started == before + i - start;
				if (waiting) {
					check(i > start && targets[i].kind != QueueKind.mermaid && reader.busy,
							format("Visible %s request waited for a lane without a reason (target=%s)",
								targets[i].kind, i));
					awaitStarted(before + i - start + 1);
				}
				check(reader.busy && reader.queueStats.started == before + i - start + 1, format("Cold visible source was not scheduled exactly once (target=%s kind=%s pair=%s busy=%s started=%s expected=%s warm_lane_zero=%s)",
						i, targets[i].kind, targets[start .. end].map!(t => t.kind),
						reader.busy, reader.queueStats.started,
						before + i - start + 1, reader.queueStats.warmLaneZero));
				go(targets[i].section);
				check(reader.queueStats.started == before + i - start + 1,
						"Repeated view duplicated an active media request");
			}
			if (end - start == 2)
				check(reader.queueStats.peakActive == 2,
						"Two distinct requests failed to occupy the bounded lanes");
			readTextSection(fixture.readings[(base * 7) % fixture.readings.length], 6);
			if (!base)
				seekUnicodeText();
			if (base % 4 == 0) {
				stressCollect(format!"worker-pair-%s"(base));
				processCheckpoint(format!"cold-active-pair-%s"(base));
			}
			const position = reader.position;
			drain();
			check(reader.position == position && reader.queueStats.ready == end
					&& reader.queueStats.failed == 0,
					"Background result missing or changed text position");
			foreach (i; start .. end) {
				verifyReady(targets[i]);
				coldPixels[i] = visibleDigest();
			}
			check(reader.queueStats.started == end, "Ready media rescheduled unexpectedly");
			if (base % 4 == 0)
				processCheckpoint(format!"cold-pair-%s"(base));
		}
		verifyRepeats();
		traverseText();
		const stats = reader.queueStats;
		size_t[7] expected;
		foreach (target; targets)
			++expected[cast(size_t) target.kind];
		check(stats.started == targets.length && stats.ready == targets.length
				&& !stats.failed && stats.byKind == expected && stats.peakActive <= maxRenderWorkers
				&& stats.peakConcurrentProcesses <= maxRenderWorkers
				&& stats.peakConcurrentProcesses > 0 && navWhileBusy > 0 && repaintEvents > 0, format("Cold stress counters do not match actual distinct visible work (targets=%s started=%s ready=%s failed=%s by_kind=%s expected=%s peak_active=%s peak_processes=%s nav_busy=%s repaints=%s)",
					targets.length, stats.started, stats.ready, stats.failed, stats.byKind, expected,
					stats.peakActive, stats.peakConcurrentProcesses, navWhileBusy, repaintEvents));
		size_t warmReused, liveProcesses;
		static if (__traits(hasMember, QueueMetrics, "warmReused"))
			warmReused = stats.warmReused;
		static if (__traits(hasMember, QueueMetrics, "liveProcesses")) {
			liveProcesses = stats.liveProcesses;
			check(liveProcesses <= maxRenderWorkers, "Idle/active child count exceeded queue bound");
		}
		if (requireReuse)
			check(warmReused > 0 && stats.processesStarted < stats.started,
					"Warm worker was required, but no library reuse/process launch reduction observed");
		stressLog("READER_STRESS_COLD status=PASS accepted=", stats.started,
				" ready=", stats.ready, " failed=", stats.failed,
				" processes=", stats.processesStarted, " cache_reused=", stats.cacheReused,
				" warm_reused=", warmReused, " peak_active=", stats.peakActive,
				" peak_processes=", stats.peakConcurrentProcesses,
				" live_processes=", liveProcesses, " nav_while_busy=",
				navWhileBusy, " repaints=", repaintEvents);
		foreach (kind; [
			QueueKind.mermaid, QueueKind.math, QueueKind.highlight,
			QueueKind.chart, QueueKind.inlineMath, QueueKind.drawio
		])
			stressLog("READER_STRESS_KIND kind=", kindName(kind).fromStringz,
					" requests=", stats.byKind[cast(size_t) kind]);

		// Always preserve an ordinary reading bookmark, not an offscreen
		// media placeholder or stale DOM id.
		go(fixture.readings[$ - 1], 137);
		check(reader.saveBookmark(), "Cannot save long-document position");
		bookmark = reader.position;
		check(reader.capture(buildPath(output, "reading-cold-complete.png")
				.toStringz), "Cannot capture cold reading result");
		processCheckpoint("cold-active-end");
		close();
		coldInventory = inventory(cache);
		enforce(coldInventory.count == targets.length,
				"Cold cache count differs from actual rendered requests");
		coldInventory.report("cold-closed");
		stressCollect("cold-close");
		baseline = processCheckpoint("cold-closed");
		checkNoChildren();
		if (baseline.children >= 0)
			enforce(baseline.children == 0, "Cold close left a background child");
	}

	private void warm(size_t cycle)
	{
		open(true);
		check(!reader.busy && reader.queueStats.started == 0,
				"Restored reading bookmark scheduled unrelated work");
		// Reverse order on each alternate cycle; actual layout/pixels of
		// every selected cold result must survive reopening unchanged.
		foreach (offset; 0 .. targets.length) {
			const i = (cycle % 2) ? targets.length - 1 - offset : offset;
			verifyReady(targets[i]);
			check(visibleDigest() == coldPixels[i], "Cached viewport differs after reopening");
		}
		verifyRepeats();
		traverseText();
		seekUnicodeText();
		check(reader.position.section == fixture.readings[$ - 1], "Long-book search changed");
		check(reader.queueStats.started == 0 && reader.queueStats.ready == 0
				&& !reader.busy, "Warm persistent cache unexpectedly launched a renderer");
		static if (__traits(hasMember, QueueMetrics, "liveProcesses"))
			check(reader.queueStats.liveProcesses == 0 && reader.queueStats.processesStarted == 0,
					"Cache-only reopen owns an unexpected warm child");
		go(bookmark.section, bookmark.offset);
		check(reader.saveBookmark(), "Cannot preserve reopened bookmark");
		processCheckpoint(format!"warm-active-%s"(cycle));
		close();
		auto after = inventory(cache);
		enforce(after.sameAs(coldInventory), "Warm session changed exact persistent cache bytes");
		after.report(format!"warm-closed-%s"(cycle));
		stressCollect(format!"warm-close-%s"(cycle));
		checkClosed(baseline, processCheckpoint(format!"warm-closed-%s"(cycle)));
		stressLog("READER_STRESS_WARM status=PASS cycle=", cycle, " cached_targets=",
				targets.length, " new_jobs=0 exact_pixels=1 exact_cache=1");
	}

	private void cancellation()
	{
		const directory = buildPath(output, "cancel-cache");
		mkdir(directory);
		opts.cacheDirectory = directory.toStringz;
		open(false);
		go(targets[0].section);
		check(reader.busy && reader.queueStats.started == 1,
				"No actual background render to cancel");
		const waitStart = MonoTime.currTime;
		while (reader.queueStats.peakConcurrentProcesses == 0
				&& (MonoTime.currTime - waitStart).total!"msecs" < 10_000)
			Thread.sleep(2.msecs);
		check(reader.queueStats.peakConcurrentProcesses >= 1,
				"Cancellation did not start a real process");
		// No poll/ack of the active request: close must signal and reap it
		// (and any persistent worker) rather than wait for a full render.
		close();
		inventory(directory, false).report("cancel-closed");
		stressCollect("cancel-close");
		checkClosed(baseline, processCheckpoint("cancel-closed"));
		stressLog("READER_STRESS_CANCEL status=PASS shutdown_us=", closing.last);
		// Explicit repeated shutdown is idempotent, including joined lanes.
		reader.close();
	}

	void run()
	{
		scope (exit)
			reader.close();
		stressCollect("preflight");
		const pre = processCheckpoint("preflight");
		cold();
		if (pre.fds >= 0 && baseline.fds >= 0)
			enforce(baseline.fds <= pre.fds + 2, "Cold session leaked file descriptors");
		foreach (cycle; 0 .. (smoke ? 2 : 3))
			warm(cycle + 1);
		stressEviction(cache, output, firstDiagramSource);
		cancellation();
		auto finalCache = inventory(cache);
		enforce(finalCache.sameAs(coldInventory),
				"Separate cancellation/eviction corrupted reading cache");
		finalCache.report("final");
		navigation.report("navigation");
		pollRunning.report("running-poll");
		pollRepaint.report("repaint-poll");
		searching.report("search");
		opening.report("open");
		closing.report("close");
		stressLog("READER_STRESS_RESULT status=PASS profile=", smoke ? "smoke" : "full", " viewport=", opts.width, "x",
				opts.height, " sections=", fixture.sections, " document_bytes=", getSize(fixture.path),
				" document_media=", fixture.targets.length, " rendered=",
				targets.length, " reading_sections=", fixture.readings.length,
				" warm_cycles=", smoke ? 2 : 3, " navigation_actions=", navigation.count, " cache_records=",
				finalCache.count, " cache_bytes=", finalCache.bytes, " forced_gc_separate=1");
	}
}

private int applicationMain(int argc, char** argv)
{
	if (argc != 10 && argc != 11) {
		stderr.writeln("Usage: native-reader-stress REGULAR MONO MERMAID_PACK MEDIA_PACK MATH_FONTS WORKER ASSET_DIR NEW_OUTPUT_DIR full|smoke [--require-reuse]");
		return 2;
	}
	try {
		const profile = argv[9].fromStringz;
		enforce(profile == "full" || profile == "smoke", "Unknown stress profile");
		const requireReuse = argc == 11;
		enforce(!requireReuse || argv[10].fromStringz == "--require-reuse", "Unknown stress option");
		const output = argv[8].fromStringz.idup;
		enforce(!exists(output), "Stress output directory already exists");
		mkdir(output);
		auto fixture = createStressFixture(output, argv[7].fromStringz.idup);
		NativeSessionOptions options;
		options.regularFontPath = argv[1];
		options.monoFontPath = argv[2];
		options.background = true;
		options.restoreBookmark = false;
		options.localImages = true;
		// Full profile uses the real PB740 viewport dimensions; smoke
		// uses a smaller surface to bound software QEMU raster cost.
		if (profile == "smoke") {
			options.width = 720;
			options.height = 960;
			options.margin = 32;
			options.fontSize = 24;
		}
		options.queue.mermaid = WorkerOptions(argv[6], argv[3], argv[2], workerTimeout);
		options.queue.localMedia = MediaWorkerOptions(argv[6], argv[4], argv[1],
				argv[2], argv[5], workerTimeout);
		options.queue.maxWorkers = 2;
		static if (__traits(hasMember, QueueOptions, "warmMermaid"))
			options.queue.warmMermaid = true;
		// This fixture verifies an explicit sequence of viewport jobs.
		// Whole-document scheduling has its own session and guide tests.
		options.queue.prerenderMermaid = false;
		auto runner = new StressRunner(output, fixture, options, profile == "smoke", requireReuse);
		runner.run();
		return 0;
	} catch (Exception error) {
		stderr.writeln("READER_STRESS_RESULT status=FAIL reason=", error.msg);
		return 1;
	}
}
