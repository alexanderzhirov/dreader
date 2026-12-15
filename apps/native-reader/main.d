// Standalone local text + cached diagram renderer. No reference backend, UI or synchronous JS.
module native_reader_main;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;

import reader.markdown : Document, loadMarkdown, destroyDocument, markdownError;
import reader.navigation : Position, clampPosition;
import htmlDom = pbengine.dom;
import pbengine.html : parseHtml, HtmlDiagnostic, htmlErrorMessage;
import pbengine.css : StyleSheet, CssDiagnostic, parseStylesheet;
import pbengine.surface : GraySurface;
import pbengine.font : Font;
import pbengine.layout : LayoutOptions, LayoutResult, LayoutObjectProvider, layoutDocument;
import dreader.diagrams.source : isMermaidBlock, countMermaidBlocks;
import dreader.media.provider : MediaBlocks;
import dreader.images.local : LocalImages;
import dreader.media.layout : layoutMedia;
import core.stdc.stdio : printf, fprintf, puts, stderr;
import core.stdc.string : strlen;
import core.sys.posix.stdlib : realpath;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC;

private enum uint screenWidth = 1404, screenHeight = 1872;
private enum uint margin = 64, fontSize = 34;
private enum readerCss = "h1 { font-size:54px; margin-bottom:28px; }" ~ "h2 { font-size:44px; margin-bottom:22px; }"
	~ "pre { margin-left:16px; white-space:pre-wrap; }"
	~ "pre.native-mermaid-source { color:#555; }" ~ "a { color:#555; }";

private bool unsignedArg(T)(const(char)* raw, out T number) nothrow
{
	static assert(T.min == 0);
	if (raw is null || raw[0] == '\0')
		return false;
	foreach (c; raw[0 .. strlen(raw)]) {
		if (c < '0' || c > '9')
			return false;
		const digit = cast(T)(c - '0');
		if (number > (T.max - digit) / 10)
			return false;
		number = number * 10 + digit;
	}
	return true;
}

private double nowMs() nothrow
{
	timespec ts;
	if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0)
		return -1;
	return cast(double) ts.tv_sec * 1000 + cast(double) ts.tv_nsec / 1_000_000;
}

private void timing(const(char)* stage, double start) nothrow
{
	const end = nowMs();
	printf("TIMING stage=%s ms=%.3f\n", stage, start >= 0 && end >= 0 ? end - start : -1);
}

private int fail(const(char)* stage, const(char)* message) nothrow
{
	fprintf(stderr, "ERROR stage=%s message=%s\n", stage, message);
	puts("RESULT status=FAIL");
	return 1;
}

// Preserve the actual fenced source and mark it honestly as source-only.
// Mermaid code is neither executed nor silently presented as a diagram.
private bool annotateDiagrams(ref htmlDom.Document dom, out size_t count) nothrow
{
	for (auto id = dom.root; id != htmlDom.invalidNode; id = dom.nextInTree(id)) {
		if (!isMermaidBlock(dom, id))
			continue;
		htmlDom.NodeId label;
		if (!dom.appendAttribute(id, "class", "native-mermaid-source")
				|| !dom.appendNode(htmlDom.NodeKind.text, id, null,
					"\n[Mermaid: диаграмма не отрисована — показан исходный код]\n",
					label))
			return false;
		++count;
		printf("UNSUPPORTED kind=mermaid node=%u fallback=source-only\n", id);
	}
	return true;
}

private int applicationMain(int argc, char** argv)
{
	if (argc != 7 && argc != 8) {
		puts(
				"usage: native-reader ABSOLUTE.md REGULAR.ttf JETBRAINS_MONO.ttf OUTPUT.png SECTION SCROLL_Y [CACHE_DIR]");
		return 2;
	}
	const bool cacheEnabled = argc == 8;
	if (cacheEnabled && argv[7][0] != '/')
		return fail("arguments", "cache path must be absolute local directory");
	foreach (i; 1 .. 5)
		if (argv[i][0] != '/')
			return fail("arguments", "paths must be absolute local paths");
	size_t sectionIndex;
	uint requestedY;
	if (!unsignedArg(argv[5], sectionIndex) || !unsignedArg(argv[6], requestedY))
		return fail("arguments", "section and scroll must be unsigned integers");

	char[4096] bookRoot;
	if (realpath(argv[1], bookRoot.ptr) is null)
		return fail("resources", "cannot resolve local Markdown path");
	size_t slash = strlen(bookRoot.ptr);
	while (slash && bookRoot[slash - 1] != '/')
		--slash;
	if (!slash)
		return fail("resources", "document directory is not absolute");
	bookRoot[slash == 1 ? 1 : slash - 1] = 0;
	auto start = nowMs();
	Document model;
	scope (exit)
		destroyDocument(model);
	if (!loadMarkdown(argv[1], model))
		return fail("markdown", markdownError());
	timing("markdown", start);
	printf("MODEL sections=%zu headings=%zu diagrams=%zu bytes=%zu hash=%016llx\n", model.sectionCount,
			model.headingCount, model.diagramCount, model.sourceBytes, model.contentHash);
	printf("MODEL_MEDIA chart=%zu math=%zu highlight=%zu inline_math=%zu drawio=%zu\n", model.chartCount,
			model.mathCount, model.highlightCount, model.inlineMathCount, model.drawioCount);
	if (sectionIndex >= model.sectionCount)
		return fail("navigation", "section index out of range");
	const ref section = model.sections[sectionIndex];
	printf("SECTION index=%zu title=%s html_bytes=%zu diagrams=%zu requested_scroll=%u\n",
			sectionIndex, section.title, section.htmlLength, section.diagramCount, requestedY);
	printf("SECTION_MEDIA chart=%zu math=%zu highlight=%zu inline_math=%zu drawio=%zu\n", section.chartCount,
			section.mathCount, section.highlightCount,
			section.inlineMathCount, section.drawioCount);

	start = nowMs();
	htmlDom.Document tree;

	HtmlDiagnostic htmlIssue;
	if (!parseHtml(section.html[0 .. section.htmlLength], tree, htmlIssue)) {
		const message = htmlErrorMessage(htmlIssue.error);
		fprintf(stderr, "HTML code=%u byte=%zu line=%zu column=%zu description=%.*s\n", cast(uint) htmlIssue.error,
				htmlIssue.offset, htmlIssue.line, htmlIssue.column,
				cast(int) message.length, message.ptr);
		return fail("html", "cannot parse generated local HTML");
	}
	size_t fallbackCount;
	if (countMermaidBlocks(tree) != section.diagramCount)
		return fail("html", "diagram block count differs from model");
	if (!cacheEnabled) {
		if (!annotateDiagrams(tree, fallbackCount))
			return fail("html", "diagram source annotation failed");
		fallbackCount += section.chartCount + section.mathCount
			+ section.highlightCount + section.inlineMathCount + section.drawioCount;
		if (section.chartCount || section.mathCount || section.highlightCount
				|| section.inlineMathCount || section.drawioCount)
			printf("LOCAL_MEDIA status=raw-source chart=%zu math=%zu code=%zu inline_math=%zu drawio=%zu\n",
					section.chartCount, section.mathCount,
					section.highlightCount, section.inlineMathCount, section.drawioCount);
	}
	printf("HTML nodes=%zu attributes=%zu warnings=%zu\n", tree.nodeCount,
			tree.attributeCount, htmlIssue.warnings);
	StyleSheet css;

	CssDiagnostic cssIssue;
	if (!parseStylesheet(readerCss, css, cssIssue)) {
		fprintf(stderr, "CSS code=%u byte=%zu\n", cast(uint) cssIssue.problem, cssIssue.byteOffset);
		return fail("css", cssIssue.message is null ? "invalid reader stylesheet" : cssIssue
				.message);
	}
	timing("html-css", start);

	start = nowMs();
	Font regular, mono;
	if (!regular.open(argv[2], fontSize))
		return fail("font", "cannot open regular font");
	if (!mono.open(argv[3], fontSize))
		return fail("font", "cannot open monospace font");
	auto media = new MediaBlocks;
	scope (exit)
		media.close();
	auto localImages = new LocalImages;
	scope (exit)
		localImages.close();
	if (cacheEnabled) {
		if (!media.configure(argv[7], regular, &mono, bookRoot.ptr))
			return fail("cache", "cannot configure existing local cache directory");
	} else if (!localImages.configure(bookRoot.ptr, regular, &mono))
		return fail("resources", "cannot open document directory");
	GraySurface surface;
	if (!surface.create(screenWidth, screenHeight))
		return fail("surface", "cannot allocate grayscale viewport");
	timing("setup", start);
	start = nowMs();
	LayoutOptions options;
	options.margin = margin;
	options.baseFontSize = fontSize;
	options.scrollY = requestedY;
	LayoutResult rendered;
	// A first pass measures and paints. If input exceeds the actual page
	// range, crop at the true end with the same pure navigation bound.
	bool render() nothrow
	{
		if (!cacheEnabled)
			localImages.startPass();
		const ok = cacheEnabled ? layoutMedia(tree, css, surface, regular,
				mono, media, options, rendered) : layoutDocument(tree, css, surface,
				regular, rendered, options, &mono, localImages.provider);
		if (ok)
			return true;
		fprintf(stderr, "LAYOUT code=%u node=%u css=%u\n", cast(uint) rendered.error,
				rendered.errorNode, cast(uint) rendered.css.problem);
		return false;
	}

	if (!render())
		return fail("layout", "layout or glyph rasterization failed");
	const maxY = rendered.contentHeight > screenHeight ? rendered.contentHeight - screenHeight : 0;
	const position = clampPosition(Position(sectionIndex, requestedY), model.sectionCount, maxY);
	if (options.scrollY != cast(uint) position.offset) {
		options.scrollY = cast(uint) position.offset;
		if (!render())
			return fail("layout", "failed to paint clamped viewport");
	}
	timing("layout", start);
	printf("LAYOUT content_height=%u max_scroll=%u scroll=%u glyphs=%zu painted_glyphs=%zu lines=%zu blocks=%zu clipped_lines=%zu overflow_lines=%zu split_words=%zu opportunity_breaks=%zu objects=%zu visible_objects=%zu\n",
			rendered.contentHeight, maxY, options.scrollY, rendered.glyphs, rendered.paintedGlyphs,
			rendered.lines, rendered.blocks, rendered.clippedLines,
			rendered.horizontalOverflowLines, rendered.forcedWordSplits,
			rendered.opportunityBreaks, rendered.objects, rendered.visibleObjects);
	const metrics = media.mermaidStats;
	const local = media.stats;
	const images = cacheEnabled ? media.imageStats : localImages.stats;
	if (cacheEnabled) {
		if (metrics.reserved != section.diagramCount || local.chartReserved != section.chartCount
				|| local.mathReserved != section.mathCount || local.inlineReserved != section.inlineMathCount
				|| local.drawioReserved != section.drawioCount
				|| metrics.reserved + local.reserved + images.reserved != rendered.objects
				|| metrics.visible + local.visible + images.visible != rendered.visibleObjects)
			return fail("layout", "diagram provider counts mismatch");
		fallbackCount = metrics.misses + metrics.invalid + metrics.ioErrors
			+ metrics.renderErrors + metrics.sourceErrors;
		printf("DIAGRAM_CACHE enabled=1 reserved=%zu visible=%zu hits=%zu misses=%zu invalid=%zu io_errors=%zu render_errors=%zu source_errors=%zu partial_svg=%zu pending=%zu\n",
				metrics.reserved, metrics.visible, metrics.hits, metrics.misses, metrics.invalid,
				metrics.ioErrors, metrics.renderErrors, metrics.sourceErrors,
				metrics.partialSvgs, media.mermaidPending.length);
		foreach (candidate; media.mermaidPending)
			printf("DIAGRAM_PENDING node=%u cache_status=%u\n", candidate.node,
					cast(uint) candidate.status);
		fallbackCount += local.misses + local.invalid + local.ioErrors + local.renderErrors + local.sourceErrors
			+ local.highlightMisses + local.highlightInvalid + local.highlightIoErrors + local.highlightErrors
			+ local.highlightSourceErrors + local.highlightRaw + local.inlineMisses + local.inlineRaw
			+ local.inlineInvalid + local.inlineIoErrors + local.inlineErrors
			+ local.inlineSourceErrors;
		printf("LOCAL_MEDIA reserved=%zu visible=%zu hit=%zu misses=%zu chart_hits=%zu math_hits=%zu code_visible=%zu code_hits=%zu code_raw=%zu code_miss=%zu pending=%zu overflow=%zu\n",
				local.reserved, local.visible, local.hits, local.misses, local.chartHits,
				local.mathHits, local.highlightVisible, local.highlightHits, local.highlightRaw,
				local.highlightMisses, media.pending.length, local.pendingOverflow);
		printf("INLINE_MEDIA reserved=%zu visible=%zu hits=%zu misses=%zu raw=%zu invalid=%zu io_errors=%zu errors=%zu metrics_reads=%zu\n",
				local.inlineReserved, local.inlineVisible, local.inlineHits, local.inlineMisses, local.inlineRaw,
				local.inlineInvalid, local.inlineIoErrors,
				local.inlineErrors + local.inlineSourceErrors, local.inlineMetricsReads);
		foreach (candidate; media.pending)
			printf("MEDIA_PENDING node=%u kind=%u cache_status=%u\n",
					candidate.node, cast(uint) candidate.kind, cast(uint) candidate.status);
	}
	printf("LOCAL_IMAGES reserved=%zu visible=%zu inline_reserved=%zu inline_visible=%zu decoded=%zu png=%zu jpeg=%zu svg=%zu partial_svg=%zu missing=%zu blocked=%zu unsupported=%zu invalid=%zu errors=%zu\n",
			images.reserved, images.visible, images.inlineReserved,
			images.inlineVisible, images.decoded, images.png, images.jpeg,
			images.svg, images.partialSvg, images.missing, images.blocked, images.unsupported,
			images.invalid,
			images.decodeErrors + images.ioErrors + images.changed + images.limit
			+ images.allocationErrors);
	printf("UNSUPPORTED elements=%zu properties=%zu values=%zu diagrams=%zu missing_mono=%zu inert_links=%zu ignored_nonvisual=%zu\n",
			rendered.unsupportedElements, rendered.unsupportedProperties, rendered.unsupportedValues, fallbackCount,
			rendered.missingMonoFont, rendered.inertLinks, rendered.ignoredNonVisual);
	if (rendered.firstUnsupportedElement) {
		auto name = tree.name(rendered.firstUnsupportedElement);
		printf("UNSUPPORTED first_element=%.*s node=%u\n",
				cast(int) name.length, name.ptr, rendered.firstUnsupportedElement);
	}
	if (rendered.firstUnsupportedPropertyNode)
		printf("UNSUPPORTED first_property=%s node=%u\n",
				rendered.firstUnsupportedProperty.ptr, rendered.firstUnsupportedPropertyNode);

	start = nowMs();
	if (!surface.writePng(argv[4]))
		return fail("png", "cannot write grayscale viewport");
	timing("png", start);
	const partial = fallbackCount || images.partialSvg || images.missing || images.blocked
		|| images.unsupported || images.invalid || images.decodeErrors || images.ioErrors || images.changed
		|| images.limit || images.allocationErrors || metrics.partialSvgs
		|| htmlIssue.warnings || rendered.unsupportedElements
		|| rendered.unsupportedProperties || rendered.unsupportedValues
		|| rendered.missingMonoFont || rendered.inertLinks || rendered.horizontalOverflowLines;
	printf("RESULT status=OK backend=%s partial=%u diagrams_rendered=%zu diagrams_visible=%zu diagrams_pending=%zu section=%zu scroll=%u width=%u height=%u\n",
			cacheEnabled ? "native-d-cache".ptr : "native-d-text".ptr, cast(uint) partial,
			metrics.hits, metrics.visible, media.mermaidPending.length,
			sectionIndex, options.scrollY, surface.width, surface.height);
	printf("RESULT_MEDIA chart_hits=%zu math_hits=%zu highlighted=%zu raw_code=%zu pending=%zu inline_math=%zu inline_hits=%zu inline_raw=%zu inline_misses=%zu drawio_hits=%zu\n",
			local.chartHits, local.mathHits, local.highlightHits, local.highlightRaw,
			media.pending.length, section.inlineMathCount, local.inlineHits,
			local.inlineRaw, local.inlineMisses, local.drawioHits);
	return 0;
}
