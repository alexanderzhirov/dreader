module media_diagnostic_snapshot;
import pbengine.dom : Document;
import pbengine.css : StyleSheet;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import pbengine.layout : LayoutOptions, LayoutResult, LayoutAnchor;
import dreader.media.provider : MediaBlocks;
import dreader.media.layout : layoutMedia, layoutMediaAnchored;
import core.stdc.stdio : snprintf, printf;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC;

enum uint screenWidth = 1404, screenHeight = 1872;
enum readerCss = "h1 { font-size:54px; margin-bottom:28px; }" ~ "h2 { font-size:44px; margin-bottom:22px; }"
	~ "pre { margin-left:16px; white-space:pre-wrap; }" ~ "pre code { font-family:JetBrains Mono; }";

double nowMs() nothrow
{
	timespec t;
	if (clock_gettime(CLOCK_MONOTONIC, &t) != 0)
		return 0;
	return cast(double) t.tv_sec * 1000 + t.tv_nsec / 1_000_000.0;
}

private bool capture(const ref LayoutResult result, ref GraySurface surface,
		MediaBlocks media, uint y, const(char)* outputDirectory,
		const(char)* name, double start, double laidOut) nothrow
{
	if (name !is null) {
		char[4096] path;
		const n = snprintf(path.ptr, path.length, "%s/%s", outputDirectory, name);
		if (n < 0 || n >= path.length || !surface.writePng(path.ptr))
			return false;
	}
	const m = media.stats;
	const d = media.mermaidStats;
	const images = media.imageStats;
	printf("MEDIA chart_hits=%zu math_hits=%zu highlight_hits=%zu highlight_raw=%zu mermaid_hits=%zu highlight_visible=%zu raster_errors=%zu highlight_errors=%zu inline_reserved=%zu inline_visible=%zu inline_hits=%zu inline_miss=%zu inline_raw=%zu inline_errors=%zu drawio_hits=%zu images_decoded=%zu tables=%zu table_rows=%zu\n",
			m.chartHits, m.mathHits, m.highlightHits, m.highlightRaw, d.hits,
			m.highlightVisible, m.renderErrors + m.sourceErrors, m.highlightErrors + m.highlightSourceErrors,
			m.inlineReserved, m.inlineVisible, m.inlineHits, m.inlineMisses,
			m.inlineRaw, m.inlineErrors + m.inlineSourceErrors, m.drawioHits,
			images.decoded, result.tables, result.tableRows);
	printf("SNAPSHOT file=%s scroll=%u content_height=%u glyphs=%zu lines=%zu object_count=%zu visible_objects=%zu inline_objects=%zu visible_inline=%zu inline_fallbacks=%zu pending=%zu mermaid_pending=%zu layout_ms=%.3f png_ms=%.3f\n",
			name is null ? "none" : name, y, result.contentHeight, result.glyphs,
			result.lines, result.objects, result.visibleObjects, result.inlineObjects, result.visibleInlineObjects,
			result.inlineFallbacks, media.pending.length,
			media.mermaidPending.length, laidOut - start, nowMs() - laidOut);
	return true;
}

bool snapshot(const Document tree, const StyleSheet styles, ref GraySurface surface,
		ref Font regular, ref Font mono, MediaBlocks media, uint y,
		const(char)* outputDirectory, const(char)* name, out LayoutResult result) nothrow
{
	LayoutOptions options;
	options.margin = 64;
	options.baseFontSize = 34;
	options.scrollY = y;
	const start = nowMs();
	if (!layoutMedia(tree, styles, surface, regular, mono, media, options, result))
		return false;
	return capture(result, surface, media, y, outputDirectory, name, start, nowMs());
}

bool snapshotAnchored(const Document tree, const StyleSheet styles, ref GraySurface surface,
		ref Font regular, ref Font mono, MediaBlocks media, ref uint y, LayoutAnchor anchor,
		const(char)* outputDirectory, const(char)* name, out LayoutResult result) nothrow
{
	LayoutOptions options;
	options.margin = 64;
	options.baseFontSize = 34;
	options.scrollY = y;
	const start = nowMs();
	if (!layoutMediaAnchored(tree, styles, surface, regular, mono, media, options, anchor, result))
		return false;
	y = options.scrollY;
	return capture(result, surface, media, y, outputDirectory, name, start, nowMs());
}
