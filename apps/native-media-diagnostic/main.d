/// End-to-end reading of a real Markdown model with visible-only scheduling.
/// The only waiting loop is a diagnostic harness, never the foreground path.
module native_media_diagnostic;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;
import reader.markdown : Markdown = Document, loadMarkdown, destroyDocument, markdownError;
import pbengine.dom : Document;
import pbengine.html : HtmlDiagnostic, parseHtml;
import pbengine.css : StyleSheet, CssDiagnostic, parseStylesheet;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import pbengine.layout : LayoutResult;
import dreader.media.provider : MediaBlocks;
import dreader.media.controller : NativeRenderQueue, QueueOptions, QueueEvent, QueueKind;
import media_diagnostic_snapshot;
import inline_checks : checkInlineSection, waitReady;
import core.stdc.stdio : printf, fprintf, stderr, stdout, setvbuf, _IOLBF;
import core.stdc.string : strlen;
import core.sys.posix.stdlib : realpath;
import core.sys.posix.time : timespec, nanosleep;
import core.sys.posix.sys.resource : rusage, getrusage, RUSAGE_SELF;

private int fail(const(char)* phase, const(char)* message) nothrow
{
	fprintf(stderr, "RESULT status=FAIL phase=%s detail=%s\n", phase, message);
	return 1;
}

private int applicationMain(int argc, char** argv)
{
	setvbuf(stdout, null, _IOLBF, 0);
	if (argc != 11)
		return fail("arguments", "Usage: native-media-diagnostic DOCUMENT REGULAR MONO MERMAID_PACK MEDIA_PACK MATH_FONTS MERMAID_WORKER MEDIA_WORKER CACHE_DIR OUTPUT_DIR");
	foreach (i; 1 .. 11)
		if (argv[i][0] != '/')
			return fail("arguments", "absolute paths required");
	const start = nowMs();
	Markdown book;
	scope (exit)
		destroyDocument(book);
	if (!loadMarkdown(argv[1], book))
		return fail("markdown", markdownError());
	if (book.sectionCount != 10 || book.chartCount != 3 || book.mathCount != 2
			|| book.highlightCount != 2 || book.diagramCount != 1
			|| book.inlineMathCount != 8 || book.drawioCount != 1)
		return fail("fixture", "unexpected counts from real Markdown model");
	printf("MODEL sections=%zu charts=%zu math=%zu highlight=%zu mermaid=%zu inline_math=%zu drawio=%zu\n",
			book.sectionCount, book.chartCount,
			book.mathCount, book.highlightCount, book.diagramCount,
			book.inlineMathCount, book.drawioCount);
	Document[10] trees;

	foreach (i, ref tree; trees) {
		HtmlDiagnostic issue;
		auto s = &book.sections[i];
		if (!parseHtml(s.html[0 .. s.htmlLength], tree, issue))
			return fail("html", "section parse");
	}
	Font regular, mono;
	if (!regular.open(argv[2], 34) || !mono.open(argv[3], 34))
		return fail("font", "local fonts");
	GraySurface surface;
	if (!surface.create(screenWidth, screenHeight))
		return fail("surface", "allocation");
	StyleSheet styles;
	CssDiagnostic css;
	if (!parseStylesheet(readerCss, styles, css))
		return fail("css", "reader stylesheet");
	char[4096] bookRoot;
	if (realpath(argv[1], bookRoot.ptr) is null)
		return fail("resources", "resolve source");
	size_t slash = strlen(bookRoot.ptr);
	while (slash && bookRoot[slash - 1] != '/')
		--slash;
	if (!slash)
		return fail("resources", "document directory");
	bookRoot[slash == 1 ? 1 : slash - 1] = 0;
	auto media = new MediaBlocks;
	scope (exit)
		media.close();
	if (!media.configure(argv[9], regular, &mono, bookRoot.ptr))
		return fail("cache", "configure");
	QueueOptions opts;
	opts.maxWorkers = 1;
	opts.mermaid.executable = argv[7];
	opts.mermaid.packPath = argv[4];
	opts.mermaid.fontPath = argv[3];
	opts.localMedia.executable = argv[8];
	opts.localMedia.packPath = argv[5];
	opts.localMedia.regularFontPath = argv[2];
	opts.localMedia.monoFontPath = argv[3];
	opts.localMedia.mathFontDirectory = argv[6];
	auto queue = new NativeRenderQueue;
	scope (exit)
		queue.close();
	if (!queue.configure(argv[9], opts))
		return fail("queue", "configure");
	LayoutResult result;
	bool frame(size_t section, uint scroll, const(char)* name) nothrow
	{
		return snapshot(trees[section], styles, surface, regular, mono, media,
				scroll, argv[10], name, result);
	}

	if (!frame(0, 0, "01-chart-initial.png"))
		return fail("chart", "initial layout");
	const initialChartHeight = result.contentHeight;
	const bool warm = media.pending.length == 0;
	if (!warm && media.pending.length != 1)
		return fail("chart", "one visible pending chart expected");
	queue.update(trees[0], media);
	if (!warm && (!queue.busy || queue.runningKind != QueueKind.chart))
		return fail("queue", "chart must start in background");
	const beforeNav = queue.busy;
	// Leave the old section while the job is owned. Pixels are still
	// produced by the ordinary text-only foreground renderer.
	const navStart = nowMs();
	if (!frame(1, 0, "02-reading.png") || media.pending.length || media.mermaidPending.length)
		return fail("navigation", "text-only section produced an unexpected job");
	queue.update(trees[1], media);
	printf("NAV section=1 work_before=%u work_after=%u ms=%.3f\n",
			cast(uint) beforeNav, cast(uint) queue.busy, nowMs() - navStart);
	if (!waitReady(queue))
		return fail("chart", "background completion");
	if (!frame(0, 0, "03-chart-ready.png") || media.pending.length
			|| media.stats.chartHits != 1 || result.contentHeight != initialChartHeight)
		return fail("chart", "cache publication or stable height");
	// On-demand math and code; process each visible miss in document order.
	bool settle(size_t section, const(char)* initial, const(char)* ready, bool reflow = false)
	{
		if (!frame(section, 0, initial))
			return false;
		const height = result.contentHeight, lines = result.lines;
		foreach (iteration; 0 .. 8) {
			if (!media.pending.length && !media.mermaidPending.length)
				return frame(section, 0, ready) && (reflow
						|| (result.contentHeight == height && result.lines == lines));
			const started = queue.stats.started;
			queue.update(trees[section], media);
			if (!queue.busy || queue.stats.started != started + 1 || !waitReady(queue))
				return false;
			if (!frame(section, 0, null) || (!reflow
					&& (result.contentHeight != height || result.lines != lines)))
				return false;
		}
		return false;
	}

	if (!settle(2, "04-math-initial.png", "05-math-ready.png", true)
			|| media.stats.mathHits != 2 || media.stats.inlineHits != 1)
		return fail("math", "visible display formula rendering");
	if (!settle(3, "06-code-initial.png", "07-code-ready.png")
			|| media.stats.highlightHits != 1 || media.stats.highlightRaw != 1)
		return fail("highlight", "cache, raw fallback or stable code geometry");
	if (!settle(4, "08-mermaid-initial.png", "09-mermaid-ready.png") || media.mermaidStats.hits != 1)
		return fail("mermaid", "shared queue/cache");
	const started = queue.stats.started;
	if (!frame(5, 0, "10-chart-duplicate.png") || media.pending.length || media.stats.chartHits != 1)
		return fail("duplicate", "expected ready repeat");
	queue.update(trees[5], media);
	if (queue.busy || queue.stats.started != started)
		return fail("duplicate", "unexpected render");
	if (!frame(6, 0, "11-offscreen.png") || media.pending.length || media.mermaidPending.length)
		return fail("lazy", "offscreen chart enqueued");
	const maxY = result.contentHeight > screenHeight ? result.contentHeight - screenHeight : 0;
	if (!maxY)
		return fail("lazy", "expected long text");
	queue.update(trees[6], media);
	if (queue.busy || queue.stats.started != started)
		return fail("lazy", "hidden chart started");
	if (!frame(6, maxY, "12-scrolled-initial.png"))
		return fail("lazy", "scroll to chart");
	if (!warm && !media.pending.length)
		return fail("lazy", "visible hidden-chart request missing");
	queue.update(trees[6], media);
	if (!waitReady(queue) || !frame(6, maxY, "13-scrolled-ready.png")
			|| media.pending.length || media.stats.chartHits != 1)
		return fail("lazy", "chart not ready after scroll");
	if (!checkInlineSection(trees[7], styles, surface, regular, mono, media,
			queue, warm, argv[10]))
		return fail("inline", "inline geometry, cache reuse, laziness or anchor");
	if (!settle(8, "20-drawio-initial.png", "21-drawio-ready.png") || media.stats.drawioHits != 1)
		return fail("drawio", "real compressed pages in fenced XML");
	const finalStarted = queue.stats.started;
	if (!frame(9, 0, "22-table-images.png") || media.pending.length
			|| result.tables != 1 || result.tableRows != 4 || result.tableCells != 12
			|| media.imageStats.decoded != 4 || media.imageStats.inlineReserved != 1
			|| media.imageStats.inlineVisible != 1 || media.imageStats.png != 2
			|| media.imageStats.jpeg != 1 || media.imageStats.svg != 1
			|| media.imageStats.missing != 1)
		return fail("images-table", "actual local assets or table geometry");
	queue.update(trees[9], media);
	if (queue.busy || queue.stats.started != finalStarted)
		return fail("images-table", "unexpected worker");
	printf("TABLE_IMAGES status=PASS rows=%zu cells=%zu decoded=%zu\n",
			result.tableRows, result.tableCells, media.imageStats.decoded);
	const stats = queue.stats;
	const expected = warm ? 0u : 15u; // previous 7 + 7 distinct inline (including raw fallback and hidden)
	printf("QUEUE_SUMMARY started=%zu ready=%zu failed=%zu suppressed=%zu mermaid=%zu chart=%zu math=%zu highlight=%zu inline_math=%zu drawio=%zu\n",
			stats.started, stats.ready, stats.failed, stats.suppressed,
			stats.byKind[1], stats.byKind[2], stats.byKind[3], stats.byKind[4],
			stats.byKind[5], stats.byKind[6]);
	if (stats.started != expected || stats.ready != expected || stats.failed || queue.busy)
		return fail("queue", "unexpected number of cold/warm jobs");
	rusage usage;
	getrusage(RUSAGE_SELF, &usage);
	printf("RESULT status=PASS cold=%u total_ms=%.3f reader_peak_rss_kib=%ld\n",
			cast(uint) !warm, nowMs() - start, usage.ru_maxrss);
	return 0;
}
