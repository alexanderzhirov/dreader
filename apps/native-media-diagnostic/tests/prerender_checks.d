/// Whole-document prerender regressions. The only background executable
/// is the production worker passed to NativeReaderSession by the caller.
module prerender_checks;

import dreader.session : NativeReaderSession, NativeSessionOptions, NativeSessionTick;
import dreader.diagrams.plan : DiagramPlan, DiagramProbe, DiagramPlanEntry, DiagramState;
import dreader.diagrams.source : MermaidSource, extractMermaidSource;
import dreader.session.text : parseSection;
import dreader.media.queue.types : getKey, QueueKind;
import dreader.media.queue.memory : secondLaneMemoryAvailable;
import dreader.media.queue.rest : LaneRest;
import reader.native_diagrams : DiagramCache, SvgData, CacheStatus, CacheLimits,
	nativeDiagramVersion;
import reader.native_diagrams.eviction : cacheHasRoom, maximumCacheRecordBytes;
import reader.markdown : Document, Section;
import reader.navigation : Position;
import pbengine.dom : NodeId, invalidNode;
import dom = pbengine.dom;
import pbengine.html : HtmlDiagnostic;
import core.thread : Thread;
import core.sync.semaphore : Semaphore;
import core.time : MonoTime, msecs, seconds;
import std.algorithm.comparison : max;
import std.file : write, mkdir, rmdirRecurse;
import std.path : buildPath, dirName;
import std.string : fromStringz, toStringz;
import std.format : format;
import std.stdio : writeln;
import std.exception : enforce;

private string diagram(size_t n)
{
	return format("```mermaid\nflowchart TD\nA[\"Plan %s\"] --> B[\"Done %s\"]\n```\n\n", n, n);
}

private string fixture(size_t delta = 0)
{
	return "# Introduction\n\nA short page with no diagrams.\n\n" ~ "## First\n\n" ~ diagram(1 + delta) ~ diagram(
			2 + delta) ~ "## Second\n\n" ~ diagram(3 + delta) ~ "## Third\n\n" ~ diagram(4 + delta) ~ diagram(
			5 + delta) ~ "## Fourth\n\n```bash\necho PRERENDER_VISIBLE\n```\n\n" ~ diagram(
			6 + delta) ~ "## Fifth\n\n```bash\necho PRERENDER_FIFTH\n```\n\n"
		~ "## Sixth\n\n```bash\necho PRERENDER_SIXTH\n```\n";
}

/// The highlight lane rests after a preemption until visible work has
/// been quiet for the whole period; each visible job restarts it. Repeated
/// preemptions double the period up to the ceiling; a finished background
/// diagram on the lane returns it to the base.
private void restChecks()
{
	LaneRest rest;
	rest.configure(1000.msecs, 4000.msecs);
	const t = MonoTime.currTime;
	enforce(!rest.resting(t), "no rest before any preemption");
	rest.visible(t);
	enforce(!rest.resting(t + 1.msecs), "visible work alone never rests the lane");
	rest.preempted(t);
	enforce(rest.resting(t + 999.msecs) && !rest.resting(t + 1000.msecs),
			"rest lasts the base period");
	rest.visible(t + 900.msecs);
	enforce(rest.resting(t + 1899.msecs) && !rest.resting(t + 1900.msecs),
			"visible job restarts the period");
	rest.preempted(t + 2000.msecs);
	enforce(rest.period == 2000.msecs && rest.resting(t + 3999.msecs)
			&& !rest.resting(t + 4000.msecs), "a repeated preemption doubles the period");
	rest.preempted(t + 5000.msecs);
	rest.preempted(t + 6000.msecs);
	enforce(rest.period == 4000.msecs, "the period stops at the ceiling");
	rest.completed();
	enforce(!rest.resting(t + 6001.msecs), "a finished background diagram ends the rest");
	rest.preempted(t + 7000.msecs);
	enforce(rest.period == 1000.msecs, "and returns the period to the base");
	rest.reset();
	enforce(!rest.resting(t + 7001.msecs), "reset ends the rest");
}

private DiagramProbe probe(DiagramCache cache, const(char)[] source)
{
	DiagramProbe result;
	char[4096] path;
	enforce(cache.pathFor(source, path[]) && getKey(path.ptr, result.key), "plan cache key");
	result.state = DiagramState.waiting;
	return result;
}

private void planChecks(const Document model, DiagramCache cache)
{
	auto plan = new DiagramPlan(model);
	plan.position(Position(0, 0), 0);
	scope dg = delegate DiagramProbe(const(char)[] source) {
		return probe(cache, source);
	};
	plan.discover(size_t.max, null, dg);
	enforce(plan.discovered.length == 2 && plan.scanning,
			"only first diagram-bearing section is parsed");
	size_t passes = 1;
	while (plan.scanning) {
		plan.discover(size_t.max, null, dg);
		++passes;
	}
	enforce(passes == 4 && plan.discovered.length == 6, "one parse per diagram-bearing section");
	DiagramPlanEntry candidate;
	enforce(plan.next(candidate) && candidate.section == 1
			&& candidate.ordinal == 0, "initial forward priority");
	const first = candidate.source;
	plan.note(first, DiagramState.rendering);
	enforce(plan.next(candidate) && candidate.source != first, "active source skipped");
	plan.note(first, DiagramState.waiting);
	enforce(plan.next(candidate) && candidate.source == first, "preempted source returns to queue");
	// Jump: the source in the current final section becomes nearest.
	plan.position(Position(4, 0), 0);
	enforce(plan.next(candidate) && candidate.section == 4, "priority recomputed after jump");
	const last = candidate.source;
	plan.note(last, DiagramState.failed);
	enforce(plan.next(candidate) && candidate.source != last, "failed source excluded");
	plan.note(last, DiagramState.ready);
	// All exact cache keys must use the same source extraction path as
	// ordinary visible Mermaid. No synthetic source normalization.
	foreach (ref const entry; plan.discovered) {
		dom.Document doc;
		HtmlDiagnostic issue;
		enforce(parseSection(model, entry.section, doc, issue), "plan section parse");
		size_t ordinal;
		bool found;
		for (NodeId node = doc.root; node != invalidNode; node = doc.nextInTree(node)) {
			MermaidSource source;
			if (!extractMermaidSource(doc, node, source))
				continue;
			if (ordinal++ != entry.ordinal)
				continue;
			auto actual = probe(cache, source.text);
			enforce(actual.key == entry.key && source.text == entry.source,
					"same visible/plan key and source");
			found = true;
			break;
		}
		enforce(found, "source ordinal is visible");
	}
}

private void failureSetChecks(DiagramCache cache)
{
	auto model = new Document;
	Section part;
	foreach (i; 0 .. 40)
		part.htmlText ~= format("<pre data-pb740-mermaid=\"1\">flowchart TD\nA --> B%s</pre>", i);
	part.diagramCount = 40;
	model.sections = [part];
	model.diagramCount = 40;
	auto plan = new DiagramPlan(model);
	plan.position(Position(0, 0), 0);
	plan.discover(size_t.max, null, (const(char)[] source) => probe(cache, source));
	enforce(plan.discovered.length == 40, "failure fixture parsed");
	foreach (const ref entry; plan.discovered)
		plan.note(entry.source, DiagramState.failed);
	DiagramPlanEntry candidate;
	enforce(!plan.pending && !plan.next(candidate), "all forty failures retained, no ring retry");
	const explicitlyRetried = plan.discovered[0].source;
	plan.note(explicitlyRetried, DiagramState.rendering);
	plan.note(explicitlyRetried, DiagramState.ready);
	enforce(!plan.pending && !plan.next(candidate),
			"explicit retry does not reopen other failures");
}

private void cacheRace(string directory)
{
	mkdir(directory);
	scope (exit)
		rmdirRecurse(directory);
	const limits = CacheLimits(8 * 1024 * 1024, 1);
	auto a = new DiagramCache, b = new DiagramCache;
	enforce(a.configure(directory.toStringz, nativeDiagramVersion, limits)
			&& b.configure(directory.toStringz, nativeDiagramVersion, limits),
			"race cache configure");
	enforce(cacheHasRoom(directory.toStringz, limits, maximumCacheRecordBytes), "initial room");
	auto ready = new Semaphore(0), go = new Semaphore(0);
	bool[2] writes;
	string[2] sources = ["speculative A", "speculative B"];
	auto first = new Thread({
		ready.notify();
		go.wait();
		writes[0] = a.store(sources[0], "<svg/>", true);
	});
	auto second = new Thread({
		ready.notify();
		go.wait();
		writes[1] = b.store(sources[1], "<svg/>", true);
	});
	first.start();
	second.start();
	ready.wait();
	ready.wait();
	go.notify();
	go.notify();
	first.join();
	second.join();
	enforce(writes[0] != writes[1], "locked publication may admit exactly one writer");
	SvgData record;
	const winner = writes[0] ? 0 : 1;
	enforce(a.load(sources[winner], record, false) == CacheStatus.hit
			&& a.load(sources[1 - winner], record, false) == CacheStatus.miss,
			"no speculative eviction in race");
	enforce(!cacheHasRoom(directory.toStringz, limits, 1), "entry capacity reached");
	enforce(a.store("visible", "<svg/>") && a.load("visible", record, false) == CacheStatus.hit,
			"explicit visible publication retains existing eviction policy");
}

bool checkPrerender(const(char)* bookPath, const(char)* cachePath, NativeSessionOptions opts)
{
	try {
		const book = bookPath.fromStringz.idup;
		const isolated = buildPath(dirName(cachePath.fromStringz.idup), "prerender-cache");
		cacheRace(isolated ~ "-race");
		mkdir(isolated);
		scope (exit)
			rmdirRecurse(isolated);
		auto session = new NativeReaderSession;
		scope (exit)
			session.close();
		opts.cacheDirectory = isolated.toStringz;
		opts.queue.cacheLimits = CacheLimits(64 * 1024 * 1024, 128);
		opts.queue.prerenderMermaid = true;
		opts.queue.warmMermaid = true;
		opts.queue.warmHighlight = true;
		opts.queue.maxWorkers = 2;
		write(book, fixture());
		auto cache = new DiagramCache;
		enforce(cache.configure(opts.cacheDirectory, nativeDiagramVersion,
				opts.queue.cacheLimits), "plan cache");
		const two = secondLaneMemoryAvailable();
		enforce(session.open(bookPath, opts) && session.model.diagramCount == 6
				&& session.busy, "open background whole guide");
		enforce(session.queueStats.prerendered == 0, "opening does not parse offscreen sections");
		session.setBackgroundPaused(true);
		enforce(session.tick() == NativeSessionTick.idle
				&& session.queueStats.started == 0, "hidden session admits no new jobs");
		session.setBackgroundPaused(false);
		enforce(session.tick() == NativeSessionTick.running
				&& session.queueStats.prerendered == (two ? 2 : 1), "initial lane admission");
		planChecks(session.model, cache);
		failureSetChecks(cache);
		restChecks();
		// Waits until the visible code block of the current page starts.
		void awaitCode(size_t served)
		{
			const asked = MonoTime.currTime;
			while (session.queueStats.byKind[QueueKind.highlight] == served) {
				enforce(session.tick() != NativeSessionTick.error, "visible code tick");
				enforce(MonoTime.currTime - asked < 120.seconds, "visible code job started");
				Thread.sleep(10.msecs);
			}
		}

		const begin = MonoTime.currTime;
		// A real visible code job arrives while both background lanes
		// are occupied; moving to the final section must not await them.
		size_t served = session.queueStats.byKind[QueueKind.highlight];
		enforce(session.gotoSection(4, 0), "navigate while background lanes work");
		const navMs = (MonoTime.currTime - begin).total!"msecs";
		awaitCode(served);
		// More pages with code while background diagrams render: after the
		// first preemption the highlight lane rests, so these visible jobs
		// never restart a background render (PB740 lost 35 s that way).
		const lastLane = session.queueStats.prerenderLastLane;
		foreach (section; 5 .. 7) {
			served = session.queueStats.byKind[QueueKind.highlight];
			enforce(session.gotoSection(section, 0), "navigate to another code block");
			awaitCode(served);
		}
		// While the lane rests, finished code jobs leave it idle: lane zero
		// alone takes the remaining diagrams during these ticks.
		const settle = MonoTime.currTime;
		while (MonoTime.currTime - settle < 1.seconds || session.visibleBusy) {
			enforce(session.tick() != NativeSessionTick.error, "settle tick");
			enforce(MonoTime.currTime - settle < 120.seconds, "visible code jobs finished");
			Thread.sleep(10.msecs);
		}
		if (two)
			enforce(session.queueStats.prerenderLastLane == lastLane,
					"resting highlight lane took no background diagram");
		long maxTick;
		while (session.busy) {
			const tick = MonoTime.currTime;
			const result = session.tick();
			enforce(result != NativeSessionTick.error
					&& result != NativeSessionTick.jobFailed, "background queue result");
			maxTick = max(maxTick, (MonoTime.currTime - tick).total!"msecs");
			enforce((MonoTime.currTime - begin) < 900.seconds, "whole-document deadline");
			Thread.sleep(10.msecs);
		}
		const stats = session.queueStats;
		enforce(stats.failed == 0 && stats.prerenderFailed == 0
				&& session.plannedDiagrams.length == 6, "every discovered diagram settled");
		if (two)
			enforce(stats.prerenderPreempted == 1 && stats.peakActive == 2,
					"one visible job preempted background lane two, later ones found it resting");
		foreach (ref const entry; session.plannedDiagrams) {
			SvgData record;
			enforce(entry.state == DiagramState.ready && cache.load(entry.source,
					record, false) == CacheStatus.hit, "every diagram cached");
		}
		enforce(stats.byKind[QueueKind.highlight] >= 3, "visible code blocks were served");
		session.close();

		// Starting a fresh series then closing immediately cancels and
		// joins both lanes rather than waiting for the render deadline.
		write(book, fixture(100));
		enforce(session.open(bookPath, opts)
				&& session.tick() == NativeSessionTick.running && session.busy, "new series");
		const closing = MonoTime.currTime;
		session.close();
		const closeMs = (MonoTime.currTime - closing).total!"msecs";
		enforce(closeMs < 5_000, "session cancellation must be prompt");

		// A tiny entry budget must not displace even a preexisting
		// current-document record. The second unseen source stays idle.
		auto tiny = isolated ~ "-tiny";
		mkdir(tiny);
		scope (exit) {
			session.close();
			rmdirRecurse(tiny);
		}
		opts.cacheDirectory = tiny.toStringz;
		opts.queue.cacheLimits = CacheLimits(8 * 1024 * 1024, 1);
		auto seed = new DiagramCache;
		enforce(seed.configure(opts.cacheDirectory, nativeDiagramVersion, opts.queue.cacheLimits)
				&& seed.store("protected current record", "<svg/>"), "seed retained");
		write(book, fixture(200));
		enforce(session.open(bookPath, opts) && session.tick() == NativeSessionTick.idle
				&& !session.busy && session.queueStats.prerenderBlocked == 1
				&& session.queueStats.started == 0, "small cache stops whole series");
		SvgData retained;
		enforce(seed.load("protected current record", retained,
				false) == CacheStatus.hit, "protected record survives");
		session.close();
		writeln("SESSION_PRERENDER_ALL PASS diagrams=6 sections=4 two_lanes=",
				two, " preempted=", stats.prerenderPreempted, " rendered=",
				stats.prerenderReady,
				" visible_navigation_ms=", navMs, " max_tick_ms=",
				maxTick, " close_ms=", closeMs, " cache_race=1 lane_rest=1");
		return true;
	} catch (Exception failure) {
		writeln("SESSION_PRERENDER_ALL FAIL ", failure.msg);
		return false;
	}
}
