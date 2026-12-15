// Native worker-side renderers. Foreground never imports these JS sessions.
module renderers;

import reader.native_media : MediaCache, MediaSpec, InlineMathMetrics, maxInlineMathRasterBytes;
import pbengine.chart : ChartSession;
import pbengine.chart.timing : elapsedMs;
import core.time : MonoTime;
import pbengine.katex : KatexSession;
import pbengine.mathml : MathFonts, MathReport, MathInlineReport, MathError,
	renderMathMl, renderInlineMathMl;
import pbengine.highlight : HighlightSession, HighlightMode, HighlightedCode,
	HighlightDisposition, automaticLanguageSet;
import reader.native_media.spec : automaticHighlightSet;

// Cached automatic results are keyed by the language set the worker uses.
static assert(automaticHighlightSet == automaticLanguageSet,
		"bump reader.native_media.spec.automaticHighlightSet with the engine language set");
import pbengine.highlight.cached : HighlightMarkup, encodeHighlightMarkup, decodeHighlightMarkup;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import pbengine.js_result : JsResult;
import pbengine.script.memory_profile : memoryCheckpoint;
import reader.native_diagrams.warm_protocol : WarmStatus;
import core.stdc.stdio : printf, fprintf, stderr;
import core.stdc.string : strncmp;

struct WorkerAssets {
	const(char)* pack, regular, mono, mathFonts;
}

private bool error(const(char)* stage, const(char)* detail) nothrow @nogc
{
	fprintf(stderr, "native.media stage=%s detail=%s\n", stage, detail is null ? "" : detail);
	return false;
}

private size_t ink(const(ubyte)[] pixels) nothrow @nogc
{
	size_t count;
	foreach (p; pixels)
		if (p < 250)
			++count;
	return count;
}

bool renderChart(WorkerAssets assets, MediaSpec spec, const(char)[] source, MediaCache cache)
{
	auto began = MonoTime.currTime;
	Font regular, mono;
	if (!regular.open(assets.regular, 20) || !mono.open(assets.mono, 20))
		return error("chart-font", "local face");
	const fontMs = elapsedMs(began);
	auto session = new ChartSession;
	scope (exit)
		session.close();
	if (!session.prepare(assets.pack, regular, mono, spec.width,
			spec.height) || !session.loadLibrary())
		return error("chart-prepare", session.errorCString);
	GraySurface* surface;
	if (!session.render(source, surface) || surface is null || !surface.valid
			|| surface.width != spec.width || surface.height != spec.height)
		return error("chart-render", session.errorCString);
	began = MonoTime.currTime;
	const count = ink(surface.pixels);
	const validateMs = elapsedMs(began);
	if (!count)
		return error("chart-validate", "no actual chart ink");
	began = MonoTime.currTime;
	if (!cache.storeRaster(spec, source, surface.pixels))
		return error("chart-cache", cache.error);
	const publishMs = elapsedMs(began);
	const t = session.timing;
	printf("native.media chart_profile fonts_ms=%.3f document_ms=%.3f vm_ms=%.3f platform_ms=%.3f timers_ms=%.3f grapheme_ms=%.3f numberformat_ms=%.3f dom_ms=%.3f canvas_ms=%.3f pack_ms=%.3f import_ms=%.3f render_ms=%.3f validate_ms=%.3f cache_publish_ms=%.3f pack_modules=%u registered_source_bytes=%zu pack_bytes=%zu\n",
			fontMs, t.documentMs, t.vmMs, t.platformMs, t.timersMs,
			t.graphemeMs, t.numberFormatMs, t.domMs, t.canvasMs, t.packMs,
			t.importMs, t.renderMs, validateMs, publishMs, session.pack.modules,
			session.pack.sourceBytes, session.pack.packBytes);
	printf("native.media chart_quickjs instruction_counters=unavailable\n");
	printf("native.media chart version=%s width=%u height=%u pixels=%zu ink=%zu geometry_queries=%zu\n",
			session.chartVersion,
			spec.width, spec.height, surface.pixels.length, count, session.geometryQueries);
	return true;
}

bool renderMath(WorkerAssets assets, MediaSpec spec, const(char)[] source, MediaCache cache)
{
	MathFonts fonts;
	if (!fonts.open(assets.mathFonts, assets.mono))
		return error("math-font", "local KaTeX faces");
	auto session = new KatexSession;
	scope (exit)
		session.close();
	if (!session.prepare(assets.pack))
		return error("math-prepare", session.errorCString);
	JsResult markup;
	if (!session.render(source, true, markup))
		return error("math-render", session.errorCString);
	GraySurface surface;
	if (!surface.create(spec.width, spec.height))
		return error("math-surface", "allocation");
	MathReport report;
	if (!renderMathMl(markup.text, fonts, surface, 40, report)) {
		fprintf(stderr, "native.media math error=%u node=%u measured=%u\n",
				cast(uint) report.error, report.errorNode, report.measuredNodes);
		return error("math-layout", "unsupported or invalid MathML");
	}
	const count = ink(surface.pixels);
	if (!count)
		return error("math-validate", "no actual formula ink");
	if (!cache.storeRaster(spec, source, surface.pixels))
		return error("math-cache", cache.error);
	printf("native.media math width=%u height=%u pixels=%zu ink=%zu formula_width=%.2f ascent=%.2f descent=%.2f font_px=%u nodes=%u\n",
			spec.width, spec.height, surface.pixels.length, count,
			report.width, report.ascent, report.descent, report.pixelSize, report.measuredNodes);
	return true;
}

private bool inlineRaw(MediaSpec spec, const(char)[] source, MediaCache cache,
		out bool raw, const(char)* reason, uint code = 0) nothrow @nogc
{
	if (!cache.storeRawFallback(spec, source))
		return error("inline-math-cache", cache.error);
	raw = true;
	printf("native.media inline-math raw_fallback=%s error=%u font_px=%u display=%u source_bytes=%zu\n",
			reason, code, spec.fontSize, cast(uint) spec.displayMath, source.length);
	return true;
}

bool renderInlineMath(WorkerAssets assets, MediaSpec spec, const(char)[] source,
		MediaCache cache, out bool raw)
{
	MathFonts fonts;
	if (!fonts.open(assets.mathFonts, assets.mono))
		return error("inline-math-font", "local KaTeX faces");
	auto session = new KatexSession;
	scope (exit)
		session.close();
	if (!session.prepare(assets.pack))
		return error("inline-math-prepare", session.errorCString);
	JsResult markup;
	if (!session.render(source, spec.displayMath, markup)) {
		// Known KaTeX ParseError is deterministic for the exact source and
		// pinned library. Do not cache generic VM/timeout/allocator errors.
		enum parseError = "ParseError: KaTeX parse error";
		const message = session.errorCString;
		if (message !is null && !strncmp(message, parseError.ptr, parseError.length))
			return inlineRaw(spec, source, cache, raw, "invalid-tex");
		return error("inline-math-render", message);
	}
	GraySurface surface;
	MathInlineReport report;
	if (!renderInlineMathMl(markup.text, fonts, surface, spec.fontSize, spec.width, report)) {
		const reason = report.error;
		if (reason == MathError.invalid || reason == MathError.unsupported
				|| reason == MathError.doesNotFit)
			return inlineRaw(spec, source, cache, raw, "unsupported-layout", cast(uint) reason);
		fprintf(stderr, "native.media inline-math error=%u node=%u measured=%u\n",
				cast(uint) reason, report.math.errorNode, report.math.measuredNodes);
		return error("inline-math-layout", "allocation, work limit or paint failure");
	}
	InlineMathMetrics metrics = InlineMathMetrics(report.width, report.ascent, report.descent);
	if (!surface.valid || surface.width != metrics.width
			|| surface.height != metrics.height || metrics.width > spec.width || !metrics.height)
		return error("inline-math-validate", "invalid tight raster dimensions");
	if (surface.pixels.length > maxInlineMathRasterBytes)
		return inlineRaw(spec, source, cache, raw, "raster-budget");
	if (!cache.storeInlineMath(spec, source, metrics, surface.pixels))
		return error("inline-math-cache", cache.error);
	printf(
			"native.media inline-math width=%u ascent=%u descent=%u pixels=%zu ink=%zu font_px=%u display=%u nodes=%u\n",
			metrics.width, metrics.ascent, metrics.descent,
			surface.pixels.length, ink(surface.pixels), spec.fontSize,
			cast(uint) spec.displayMath, report.math.measuredNodes);
	return true;
}

/// Highlights one block in an already loaded session and publishes the
/// verified spans, or a deterministic raw fallback, to the cache. Shared by
/// the one-shot worker and the warm highlight child.
WarmStatus publishHighlight(HighlightSession session, MediaSpec spec,
		const(char)[] source, MediaCache cache, out bool raw)
{
	HighlightedCode code;
	const mode = spec.language.length ? HighlightMode.explicitLanguage : HighlightMode.automatic;
	memoryCheckpoint("highlight_render_begin");
	if (!session.highlight(source, code, mode, spec.language)) {
		error("highlight-render", "invalid UTF-8 or allocation");
		return WarmStatus.render;
	}
	memoryCheckpoint("highlight_render_end");
	printf(
			"native.media highlight_quickjs automatic=%u instruction_counters=unavailable regexp_counters=unavailable\n",
			cast(uint)(mode == HighlightMode.automatic));
	if (!code.report.highlighted) {
		const disposition = code.report.disposition;
		// Do not mark a transient VM/library failure as a permanent result.
		// Known raw modes (including unknown language) are cached exactly
		// once and the source stays readable without another worker.
		if (disposition == HighlightDisposition.rawLibraryFailure
				|| disposition == HighlightDisposition.rawLibraryUnavailable
				|| disposition == HighlightDisposition.none) {
			error("highlight-render", session.errorCString);
			return WarmStatus.render;
		}
		raw = true;
		if (!cache.storeRawFallback(spec, source)) {
			error("highlight-cache", cache.error);
			return WarmStatus.publish;
		}
		printf("native.media highlight raw_fallback=%u source_bytes=%zu\n",
				cast(uint) disposition, source.length);
		return WarmStatus.success;
	}
	HighlightMarkup fragment;
	HighlightedCode verified;
	if (!encodeHighlightMarkup(code, fragment) || !decodeHighlightMarkup(fragment.text,
			source, verified) || verified.report.spanCount != code.report.spanCount) {
		error("highlight-validate", "serialized spans no longer match source");
		return WarmStatus.validate;
	}
	if (!cache.storeHighlight(spec, source, fragment.text)) {
		error("highlight-cache", cache.error);
		return WarmStatus.publish;
	}
	memoryCheckpoint("highlight_publish_end");
	printf("native.media highlight language=%.*s relevance=%.1f source_bytes=%zu markup_bytes=%zu spans=%zu\n",
			cast(int) code.report.detectedLanguage.length,
			code.report.detectedLanguage.ptr, code.report.relevance,
			source.length, fragment.text.length, verified.report.spanCount);
	return WarmStatus.success;
}

/// Prepares a session and loads the pinned highlight.js library.
WarmStatus loadHighlightSession(HighlightSession session, const(char)* pack)
{
	memoryCheckpoint("highlight_prepare_begin");
	if (!session.prepare(pack)) {
		error("highlight-prepare", session.errorCString);
		return WarmStatus.prepare;
	}
	memoryCheckpoint("highlight_prepare_end");
	memoryCheckpoint("highlight_library_begin");
	if (!session.loadLibrary()) {
		error("highlight-prepare", session.errorCString);
		return WarmStatus.library;
	}
	memoryCheckpoint("highlight_library_end");
	return WarmStatus.success;
}

bool renderHighlight(WorkerAssets assets, MediaSpec spec, const(char)[] source,
		MediaCache cache, out bool raw)
{
	auto session = new HighlightSession;
	scope (exit) {
		session.close();
		memoryCheckpoint("highlight_session_released");
	}
	return loadHighlightSession(session, assets.pack) == WarmStatus.success
		&& publishHighlight(session, spec, source, cache, raw) == WarmStatus.success;
}
