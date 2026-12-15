/// Real large Markdown guide through the production UI: cold/warm
/// continuous scrolling, real cache results and full-screen previews.
module ui_guide_test;
import ui.controller : UiController;
import ui.contract : UiPage, UiAction;
import ui.paths : UiPaths;
import ui.settings.preferences : Preferences, PreferencesStore;
import ui.platform.device : UiEvent, UiEventKind;
import ui.widgets.geometry : readerRect, Rect, ScreenGeometry;
import ui.views.media : mediaViewport;
import dreader.session : ViewObjectKind;
import dreader.diagrams.plan : DiagramState;
import dreader.diagrams.source : MermaidSource, extractMermaidSource;
import dreader.media.queue.types : getKey, RecordKey;
import dreader.session.text : parseSection;
import pbengine.dom : Document, NodeId, invalidNode;
import pbengine.html : HtmlDiagnostic;
import reader.native_diagrams : DiagramCache, SvgData, CacheStatus;
import pbengine.surface : GraySurface;
import core.thread : Thread;
import core.time : MonoTime, msecs, seconds;
import core.memory : GC;
import std.algorithm.sorting : sort;
import std.algorithm.comparison : min, max;
import std.format : format;
import std.path : buildPath, dirName;
import std.string : toStringz;
import std.stdio : writeln, stdout;

private enum screenW = 1404u, screenH = 1872u;
private struct Result {
	size_t views, diagrams, headings, sections, expected, queueStarted, highGC;
	long[] navigationUs, previewUs;
	ulong[ulong] previewHashes;
}

private ulong pixelHash(scope const(ubyte)[] pixels) pure nothrow @nogc
{
	ulong h = 0xcbf29ce484222325UL;
	foreach (pixel; pixels) {
		h ^= pixel;
		h *= 0x100000001b3UL;
	}
	return h;
}
// The fullscreen preview intentionally displays a changing background-job
// status below the diagram. Compare every actual diagram pixel, not the
// unrelated status label; retain the full-screen hash for diagnostics.
private ulong mediaPixelHash(const GraySurface* surface)
{
	const area = mediaViewport(ScreenGeometry(surface.width, surface.height));
	ulong h = 0xcbf29ce484222325UL;
	const data = surface.pixels;
	foreach (y; area.y .. area.bottom) {
		const start = cast(size_t) y * surface.width + cast(size_t) area.x;
		foreach (pixel; data[start .. start + area.w]) {
			h ^= pixel;
			h *= 0x100000001b3UL;
		}
	}
	return h;
}

private void ready(UiController app)
{
	const deadline = MonoTime.currTime + 360.seconds;
	// The physical hard timer runs while the reader swipes. Drive it
	// once even if today's viewport is already cached, then wait only
	// for visible jobs; preparing the entire guide must not block reading.
	if (app.busy)
		app.event(UiEvent(UiEventKind.timer));
	while (app.reading.session.visibleBusy && MonoTime.currTime < deadline) {
		app.event(UiEvent(UiEventKind.timer));
		Thread.sleep(20.msecs);
	}
	assert(!app.reading.session.visibleBusy, "Guide: visible worker timeout");
	assert(app.reading.session.queueStats.failed == 0,
			format("Guide: failed workers=%d", app.reading.session.queueStats.failed));
}

private void drain(UiController app)
{
	version (ARM)
		enum maxWait = 3500;
	else
		enum maxWait = 1700;
	const deadline = MonoTime.currTime + maxWait.seconds;
	while (app.busy && MonoTime.currTime < deadline) {
		app.event(UiEvent(UiEventKind.timer));
		Thread.sleep(20.msecs);
	}
	assert(!app.busy, "Guide: whole-document background timeout");
}

private void timing(string phase, string name, long[] samples)
{
	if (!samples.length)
		return;
	samples.sort();
	writeln("GUIDE_TIMING phase=", phase, " kind=", name, " count=", samples.length,
			" median_us=", samples[samples.length / 2], " p95_us=",
			samples[min(samples.length - 1, (samples.length * 95) / 100)],
			" max_us=", samples[$ - 1]);
}

private Result sweep(UiPaths paths, string document, string output, bool full, bool cold)
{
	auto app = new UiController(paths, null, document);
	scope (exit)
		app.shutdown();
	assert(app.start(screenW, screenH) && app.page == UiPage.reading, app.errorMessage);
	assert(!app.preferences.paged);
	auto reader = app.reading.session;
	assert(reader.gotoSection(0, 0));
	app.event(UiEvent(UiEventKind.show));
	const model = reader.model;
	Result result;
	result.sections = model.sectionCount;
	result.headings = model.headingCount;
	result.expected = model.diagramCount;
	assert(result.expected > 0);
	const target = full ? result.expected : min(result.expected, 6);
	const phase = cold ? "cold" : "warm";
	writeln("GUIDE_BEGIN phase=", phase, " bytes=", model.sourceBytes, " sections=", result.sections,
			" headings=", result.headings, " mermaid=", result.expected,
			" highlight=", model.highlightCount, " target=", target);
	stdout.flush();
	auto cache = new DiagramCache;
	assert(cache.configure(paths.cache.toStringz));
	const rect = readerRect(screenW, screenH);
	const step = rect.h * 65 / 100;
	bool[ulong] seen;
	bool[size_t] sectionSeen;
	while (result.views < 4096) {
		ready(app);
		++result.views;
		sectionSeen[reader.position.section] = true;
		auto objects = reader.visibleObjects.dup;
		foreach (ref const item; objects) {
			if (item.kind != ViewObjectKind.diagram)
				continue;
			const section = item.section == size_t.max ? reader.position.section : item.section;
			const key = (cast(ulong) section << 32) | item.node;
			if (key in seen)
				continue;
			// Verify the exact cache source, not a placeholder paint.
			GraySurface sample;
			scope (exit)
				sample.dispose();
			string source, language;
			assert(reader.inspectObject(item, sample, source, language) && sample.valid && source.length,
					format("Guide: preview source missing section=%d node=%d", section, item.node));
			SvgData svg;
			assert(cache.load(source, svg, false) == CacheStatus.hit,
					format("Guide: Mermaid cache not ready section=%d node=%d", section, item.node));
			const x = rect.x + item.box.x + cast(int) item.box.width / 2;
			const y = rect.y + cast(int)(item.box.visibleTop + item.box.visibleHeight / 2);
			const before = reader.position, begin = MonoTime.currTime;
			app.event(UiEvent(UiEventKind.tap, x, y));
			assert(app.page == UiPage.diagram, "Guide: diagram not inspectable from reader");
			const elapsed = (MonoTime.currTime - begin).total!"usecs";
			result.previewUs ~= elapsed;
			result.previewHashes[key] = mediaPixelHash(app.surface);
			const screenHash = pixelHash(app.surface.pixels);
			seen[key] = true;
			++result.diagrams;
			assert(app.capture(buildPath(output, format(cold
					? "diagram-%02d.png" : "warm-diagram-%02d.png", result.diagrams))));
			app.command(UiAction.back);
			assert(app.page == UiPage.reading && reader.position == before);
			writeln("GUIDE_DIAGRAM phase=", phase, " index=", result.diagrams, " section=", section, " node=",
					item.node, " source_bytes=", source.length, " svg_bytes=", svg.text().length,
					" preview_us=", elapsed, " pixel_hash=", result.previewHashes[key],
					" screen_hash=", screenHash, " busy=", app.busy);
			stdout.flush();
			if (!full && result.diagrams == target)
				break;
		}
		if ((!full && result.diagrams == target) || reader.atDocumentEnd)
			break;
		result.highGC = max(result.highGC, GC.stats().usedSize);
		const before = reader.position, begin = MonoTime.currTime;
		app.event(UiEvent(UiEventKind.swipe, rect.w / 2, rect.y + rect.h / 2, 0, -step));
		result.navigationUs ~= (MonoTime.currTime - begin).total!"usecs";
		assert(reader.position != before || reader.atDocumentEnd, "Guide: navigation stalled");
	}
	assert(result.diagrams == target,
			format("Guide: rendered %d/%d Mermaid diagrams", result.diagrams, target));
	if (full) {
		assert(reader.atDocumentEnd && app.reading.progress == 1.0, "Guide: did not reach true end");
		drain(app);
	}
	const stats = reader.queueStats;
	result.queueStarted = stats.started;
	assert(stats.failed == 0);
	if (!cold && full)
		assert(stats.started == 0, "Guide: warm reopening scheduled new jobs");
	timing(phase, "navigation", result.navigationUs);
	timing(phase, "preview_open", result.previewUs);
	writeln("GUIDE_SWEEP status=PASS phase=", phase, " viewports=", result.views, " diagrams=", result.diagrams,
			" visited_sections=", sectionSeen.length, " started=",
			stats.started, " ready=", stats.ready, " processes=",
			stats.processesStarted, " warm_reused=", stats.warmReused,
			" gc_high_bytes=", result.highGC, " progress=", app.reading.progress);
	stdout.flush();
	return result;
}
// A separate cold test of the whole-document plan: open once, do not
// move the viewport, and require all diagrams in the exact real cache.
// `seeded`: the cache was prepared on another machine (tools/ui/
// prerender.sh); every diagram must be a hit and no job may start.
private void awaitAllDiagrams(UiPaths paths, string document, bool seeded = false)
{
	auto app = new UiController(paths, null, document);
	scope (exit)
		app.shutdown();
	assert(app.start(screenW, screenH) && app.page == UiPage.reading, app.errorMessage);
	auto reader = app.reading.session;
	const before = reader.position;
	const begin = MonoTime.currTime;
	drain(app);
	assert(reader.position == before, "prerender must not navigate the document");
	const entries = reader.plannedDiagrams;
	assert(entries.length == reader.model.diagramCount);
	const stats = reader.queueStats;
	assert(stats.failed == 0 && stats.prerenderFailed == 0 && stats.prerenderBlocked == 0);
	if (seeded)
		assert(stats.started == 0 && stats.prerendered == 0,
				format("Guide: seeded cache still started %d jobs", stats.started));
	auto cache = new DiagramCache;
	assert(cache.configure(paths.cache.toStringz));
	size_t expected;
	foreach (section; 0 .. reader.model.sectionCount) {
		if (!reader.model.sections[section].diagramCount)
			continue;
		Document doc;
		HtmlDiagnostic issue;
		assert(parseSection(reader.model, section, doc, issue));
		size_t ordinal;
		for (NodeId id = doc.root; id != invalidNode; id = doc.nextInTree(id)) {
			MermaidSource input;
			if (!extractMermaidSource(doc, id, input))
				continue;
			bool found;
			foreach (ref const entry; entries) {
				if (entry.section != section || entry.ordinal != ordinal)
					continue;
				char[4096] path;
				RecordKey key;
				assert(cache.pathFor(input.text, path[]) && getKey(path.ptr, key));
				assert(entry.source == input.text && entry.key == key
						&& entry.state == DiagramState.ready);
				SvgData svg;
				assert(cache.load(input.text, svg, false) == CacheStatus.hit);
				found = true;
				break;
			}
			assert(found, "Guide: planned key differs from visible Mermaid key");
			++ordinal;
			++expected;
		}
	}
	assert(expected == entries.length, "Guide: some real diagram sources were omitted");
	writeln("UI_GUIDE_PASS profile=", seeded ? "prerendered" : "wait-all", " mermaid=", entries.length, "/",
			expected, " started=", stats.started, " ready=", stats.ready,
			" prerendered=", stats.prerendered, " preempted=",
			stats.prerenderPreempted, " peak_active=", stats.peakActive, " warm_reused=", stats.warmReused,
			" position_unchanged=1 elapsed_ms=", (MonoTime.currTime - begin).total!"msecs");
}

int main(string[] args)
{
	assert(args.length == 5 && (args[4] == "full" || args[4] == "smoke"
			|| args[4] == "warm" || args[4] == "wait-all" || args[4] == "prerendered"),
			"Usage: ui-guide-test APP_ROOT ABSOLUTE_GUIDE OUTPUT_DIR full|smoke|warm|wait-all|prerendered");
	const paths = UiPaths.fromRoot(args[1], dirName(args[2]));
	assert(paths.prepare());
	auto store = new PreferencesStore(buildPath(paths.state, "preferences.json"));
	Preferences prefs;
	prefs.paged = false;
	assert(store.save(prefs));
	const start = MonoTime.currTime;
	if (args[4] == "wait-all") {
		awaitAllDiagrams(paths, args[2]);
		return 0;
	}
	if (args[4] == "prerendered") {
		awaitAllDiagrams(paths, args[2], true);
		return 0;
	}
	if (args[4] == "warm") {
		const warm = sweep(paths, args[2], args[3], true, false);
		writeln("UI_GUIDE_PASS profile=warm sections=", warm.sections,
				" headings=", warm.headings, " mermaid=", warm.diagrams,
				"/", warm.expected, " warm_jobs=", warm.queueStarted,
				" seeded_cache=1 elapsed_ms=", (MonoTime.currTime - start).total!"msecs");
		return 0;
	}
	const cold = sweep(paths, args[2], args[3], args[4] == "full", true);
	GC.collect();
	const warm = sweep(paths, args[2], args[3], args[4] == "full", false);
	assert(cold.previewHashes == warm.previewHashes, "Guide: cached preview pixels changed");
	writeln("UI_GUIDE_PASS profile=", args[4], " sections=", cold.sections,
			" headings=", cold.headings, " mermaid=", cold.diagrams, "/",
			cold.expected, " cold_jobs=", cold.queueStarted,
			" warm_jobs=", warm.queueStarted, " exact_preview_pixels=1 elapsed_ms=",
			(MonoTime.currTime - start).total!"msecs");
	return 0;
}
