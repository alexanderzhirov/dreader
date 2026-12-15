// Reproducible foreground reading profile on an actual local Markdown file.
// Workers and local image decoding are disabled; pass an empty dedicated
// cache to measure cold text/layout/placeholders without synchronous JS.
module native_session_profile;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;

import dreader.session;
import dreader.session.text : parseSection;
import md = reader.markdown;
import pbengine.dom : Document;
import pbengine.html : HtmlDiagnostic;
import reader.navigation : Position;
import core.stdc.stdio : printf, fprintf, stderr;
import core.stdc.string : strlen;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC;
import core.sys.posix.sys.resource : rusage, getrusage, RUSAGE_SELF;
import std.algorithm.comparison : min, max;

private double nowMs() nothrow
{
	timespec t;
	if (clock_gettime(CLOCK_MONOTONIC, &t) != 0)
		return -1;
	return cast(double) t.tv_sec * 1000 + t.tv_nsec / 1_000_000.0;
}

private long peakRss() nothrow
{
	rusage value;
	return getrusage(RUSAGE_SELF, &value) == 0 ? cast(long) value.ru_maxrss : -1;
}

private bool parseLimit(const(char)* raw, out size_t value) nothrow
{
	if (raw is null || !*raw)
		return false;
	foreach (c; raw[0 .. strlen(raw)]) {
		if (c < '0' || c > '9')
			return false;
		const digit = cast(size_t)(c - '0');
		if (value > (size_t.max - digit) / 10)
			return false;
		value = value * 10 + digit;
	}
	return value != 0;
}

private bool same(Position a, Position b) pure nothrow @nogc @safe
{
	return a.section == b.section && a.offset == b.offset;
}

private struct Samples {
	size_t count;
	double total = 0, minimum = double.infinity, maximum = 0;
nothrow @nogc:
	void add(double ms)
	{
		if (ms < 0)
			return;
		++count;
		total += ms;
		minimum = min(minimum, ms);
		maximum = max(maximum, ms);
	}

	void print(const(char)* stage) const
	{
		printf("PROFILE_SUMMARY stage=%s samples=%zu total_ms=%.3f mean_ms=%.3f min_ms=%.3f max_ms=%.3f\n",
				stage, count, total, count ? total / count : 0, count ? minimum : 0, maximum);
	}
}

private void frame(const(char)* phase, size_t requested, Position before,
		NativeReaderSession session, double elapsed, bool ok) nothrow
{
	if (!ok) {
		fprintf(stderr,
				"PROFILE_FRAME phase=%s requested_section=%zu status=FAIL ms=%.3f code=%u detail=%s rss_kib=%lld\n",
				phase, requested, elapsed, cast(uint) session.errorCode, session.error, peakRss());
		return;
	}
	const m = session.metrics, media = session.mediaStats, diagram = session.mermaidStats;
	const p = session.position;
	printf("PROFILE_FRAME phase=%s requested_section=%zu status=OK ms=%.3f from_section=%zu from_y=%.0f "
			~ "section=%zu y=%.0f changed=%u height=%u max_y=%u lines=%zu glyphs=%zu painted=%zu tables=%zu rows=%zu "
			~ "objects=%zu visible_objects=%zu inline_atoms=%zu inline_raw=%zu diagram_hits=%zu media_hits=%zu "
			~ "inline_hits=%zu unsupported=%zu/%zu/%zu rss_kib=%lld\n",
			phase, requested, elapsed, before.section, before.offset,
			p.section, p.offset, cast(uint) !same(before, p),
			session.contentHeight, session.maxScroll, m.lines, m.glyphs,
			m.paintedGlyphs, m.tables, m.tableRows, m.objects, m.visibleObjects,
			m.inlineObjects, m.inlineFallbacks, diagram.hits, media.hits, media.inlineHits,
			m.unsupportedElements, m.unsupportedProperties, m.unsupportedValues, peakRss());
}

private int applicationMain(int argc, char** argv)
{
	if (argc < 5 || argc > 7) {
		fprintf(stderr,
				"usage: native_session_profile ABSOLUTE.md REGULAR.ttf MONO.ttf CACHE_DIR [MAX_SECTIONS] [SEARCH_QUERY]\n");
		return 2;
	}
	foreach (i; 1 .. 5)
		if (argv[i][0] != '/') {
			fprintf(stderr, "profile requires absolute local paths\n");
			return 2;
		}
	size_t limit = size_t.max;
	if (argc >= 6 && !parseLimit(argv[5], limit)) {
		fprintf(stderr, "invalid section limit\n");
		return 2;
	}
	const(char)[] searchQuery = argc == 7 ? argv[6][0 .. strlen(argv[6])] : "initramfs";
	const start = nowMs();
	if (start < 0) {
		fprintf(stderr, "monotonic clock unavailable\n");
		return 1;
	}
	printf("PROFILE_CONFIG width=1404 height=1872 font=34 margin=64 background=off images=off "
			~ "cache=%s document=%s\n", argv[4], argv[1]);

	// Isolate Markdown conversion and native DOM parse from session open/layout.
	// Release this independent model before opening the real session.
	md.Document model;
	auto t = nowMs();
	if (!md.loadMarkdown(argv[1], model)) {
		fprintf(stderr, "PROFILE_MODEL status=FAIL detail=%s\n", md.markdownError());
		return 1;
	}
	const modelMs = nowMs() - t;
	const sections = min(model.sectionCount, limit);
	printf("PROFILE_MODEL status=OK ms=%.3f source_bytes=%zu sections=%zu headings=%zu diagrams=%zu "
			~ "charts=%zu math=%zu inline_math=%zu highlights=%zu rss_kib=%lld\n",
			modelMs, model.sourceBytes,
			model.sectionCount, model.headingCount, model.diagramCount, model.chartCount,
			model.mathCount, model.inlineMathCount, model.highlightCount, peakRss());
	Samples parseTimes;
	size_t parseFailures;
	foreach (i; 0 .. sections) {
		Document tree;
		HtmlDiagnostic issue;
		t = nowMs();
		const ok = parseSection(model, i, tree, issue), elapsed = nowMs() - t;
		if (ok)
			parseTimes.add(elapsed);
		else
			++parseFailures;
		printf("PROFILE_PARSE section=%zu status=%s ms=%.3f html_bytes=%zu nodes=%zu attributes=%zu strings=%zu "
				~ "warnings=%zu error=%u rss_kib=%lld\n", i, ok ? "OK".ptr
				: "FAIL".ptr, elapsed, model.sections[i].htmlLength,
				tree is null ? 0 : tree.nodeCount, tree is null ? 0 : tree.attributeCount,
				tree is null ? 0 : tree.stringBytes, issue.warnings,
				cast(uint) issue.error, peakRss());
	}
	md.destroyDocument(model);

	NativeSessionOptions options;
	options.regularFontPath = argv[2];
	options.monoFontPath = argv[3];
	options.cacheDirectory = argv[4];
	options.background = false;
	options.localImages = false;
	options.restoreBookmark = false;
	auto session = new NativeReaderSession;
	scope (exit)
		session.close();
	t = nowMs();
	const opened = session.open(argv[1], options), openMs = nowMs() - t;
	if (!opened) {
		fprintf(stderr, "PROFILE_OPEN status=FAIL ms=%.3f code=%u detail=%s\n",
				openMs, cast(uint) session.errorCode, session.error);
		return 1;
	}
	printf("PROFILE_OPEN status=OK ms=%.3f section=%zu height=%u lines=%zu glyphs=%zu rss_kib=%lld\n",
			openMs, session.position.section,
			session.contentHeight, session.metrics.lines, session.metrics.glyphs, peakRss());
	auto before = session.position;
	t = nowMs();
	const idleScroll = session.scrollTo(before.offset);
	frame("same-offset", before.section, before, session, nowMs() - t, idleScroll);

	Samples firstTimes, nextTimes, previousTimes;
	size_t layoutFailures;
	foreach (i; 0 .. sections) {
		before = session.position;
		t = nowMs();
		// When already at the first page, force actual current-DOM layout
		// instead of timing the intentionally cheap same-offset no-op.
		const ok = before.section == i && before.offset == 0
			? session.refresh() : session.gotoSection(i, 0);
		const elapsed = nowMs() - t;
		frame("first", i, before, session, elapsed, ok);
		if (!ok) {
			++layoutFailures;
			continue;
		}
		firstTimes.add(elapsed);
		before = session.position;
		t = nowMs();
		const next = session.page(1), nextMs = nowMs() - t;
		frame("next", i, before, session, nextMs, next);
		if (next)
			nextTimes.add(nextMs);
		else {
			++layoutFailures;
			continue;
		}
		before = session.position;
		t = nowMs();
		const previous = session.page(-1), previousMs = nowMs() - t;
		frame("previous", i, before, session, previousMs, previous);
		if (previous)
			previousTimes.add(previousMs);
		else
			++layoutFailures;
	}

	// Navigation and search are the real session operations, not synthetic
	// text processing. Search may stop at its bounded hit limit.
	size_t navigationFailures;
	if (session.model.headingCount) {
		const heading = session.model.headingCount - 1;
		before = session.position;
		t = nowMs();
		const ok = session.gotoHeading(heading), elapsed = nowMs() - t;
		frame("heading-last", session.model.headings[heading].sectionIndex,
				before, session, elapsed, ok);
		if (!ok)
			++navigationFailures;
	}
	auto results = new SearchResults;
	t = nowMs();
	const found = session.search(searchQuery, results), searchMs = nowMs() - t;
	printf("PROFILE_SEARCH status=%s ms=%.3f query_bytes=%zu hits=%zu truncated=%u error=%u rss_kib=%lld\n",
			found ? "OK".ptr : "FAIL".ptr,
			searchMs, searchQuery.length, results.count,
			cast(uint) results.truncated, cast(uint) results.error, peakRss());
	if (!found)
		++navigationFailures;
	else if (results.count) {
		before = session.position;
		t = nowMs();
		const hit = results.hits[0], ok = session.jump(hit), jumpMs = nowMs() - t;
		frame("search-jump", hit.section, before, session, jumpMs, ok);
		if (!ok)
			++navigationFailures;
	}
	parseTimes.print("section-dom-parse");
	firstTimes.print("first-page");
	nextTimes.print("next-page");
	previousTimes.print("previous-page");
	const workers = session.queueStats.started;
	const failures = parseFailures + layoutFailures + navigationFailures + (!idleScroll ? 1 : 0);
	printf("PROFILE_RESULT status=%s sections=%zu parse_failures=%zu layout_failures=%zu navigation_failures=%zu "
			~ "workers_started=%zu peak_rss_kib=%lld wall_ms=%.3f\n", !failures && !workers
			? "OK".ptr : "FAIL".ptr, sections, parseFailures, layoutFailures,
			navigationFailures, workers, peakRss(), nowMs() - start);
	return failures || workers ? 1 : 0;
}
