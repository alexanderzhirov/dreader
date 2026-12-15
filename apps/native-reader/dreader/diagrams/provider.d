// Native reader block provider: cache reads/paint only. No synchronous JS,
// worker startup or cache writes in the text layout path.
module dreader.diagrams.provider;

import dreader.diagrams.source : MermaidSource, isMermaidBlock, extractMermaidSource;
import dreader.media.paint : placeholder, composite;
import reader.native_diagrams : DiagramCache, CacheStatus, SvgData, CacheLimits,
	nativeDiagramVersion;
import pbengine.dom : Document, NodeId, NodeKind, DomNamespace, invalidNode;
import pbengine.html : HtmlDiagnostic, parseHtml;
import pbengine.css : StyleSheet;
import pbengine.svg : SvgViewport, SvgBounds, SvgResult, SvgError, readSvgViewBox, renderSvg;
import pbengine.surface : GraySurface, maxSurfaceDimension;
import pbengine.font : Font, drawText, TextMetrics;
import pbengine.layout : LayoutObjectProvider, LayoutObjectStatus,
	LayoutObjectBox, BlockObjectProvider;
import std.algorithm.comparison : min, max;
import core.stdc.stdio : printf;
import core.stdc.string : memcpy;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC;

private double nowMs() nothrow
{
	timespec t;
	if (clock_gettime(CLOCK_MONOTONIC, &t) != 0)
		return 0;
	return cast(double) t.tv_sec * 1000 + t.tv_nsec / 1_000_000.0;
}

enum uint nativeDiagramHeight = 720;
private enum size_t maxPending = 16;

struct DiagramMetrics {
	size_t reserved, visible, hits, misses, invalid, ioErrors, renderErrors,
		sourceErrors, partialSvgs;
}

struct PendingDiagram {
	NodeId node;
	CacheStatus status;
}

/// Mermaid blocks painted from the verified SVG cache, or a placeholder.
final class MermaidBlocks : BlockObjectProvider {
	private DiagramCache cache;
	private Font* regular;
	private Font* mono;
	private DiagramMetrics counters;
	private PendingDiagram[maxPending] candidates;
	private size_t count;

	this()
	{
		cache = new DiagramCache;
	}

nothrow:
	bool configure(const(char)* absoluteDir, ref Font regularFont,
			Font* monoFont = null, CacheLimits limits = CacheLimits.init)
	{
		regular = &regularFont;
		mono = monoFont;
		startPass();
		return regularFont.pixelSize != 0 && cache.configure(absoluteDir,
				nativeDiagramVersion, limits);
	}

	void close()
	{
		regular = mono = null;
		startPass();
	}

	void startPass()
	{
		counters = DiagramMetrics.init;
		count = 0;
	}

	LayoutObjectProvider provider()
	{
		return LayoutObjectProvider.of(this);
	}

	/// Fixed height, independent of source complexity or cache state.
	LayoutObjectStatus queryBlock(const Document doc, NodeId id, uint width, out uint height)
	{
		if (!isMermaidBlock(doc, id))
			return LayoutObjectStatus.unhandled;
		if (regular is null || width < 48 || width > maxSurfaceDimension)
			return LayoutObjectStatus.error;
		++counters.reserved;
		height = nativeDiagramHeight;
		return LayoutObjectStatus.handled;
	}

	@property const(DiagramMetrics) stats() const
	{
		return counters;
	}

	@property const(PendingDiagram)[] pending() const
	{
		return candidates[0 .. count];
	}

	private bool recordPending(NodeId id, CacheStatus status)
	{
		if (count == candidates.length)
			return false;
		candidates[count++] = PendingDiagram(id, status);
		return true;
	}

	bool paintBlock(const Document doc, NodeId id, const ref LayoutObjectBox box,
			ref GraySurface surface)
	{
		++counters.visible;
		// Render to a full offscreen block. Its dimensions are fixed before
		// and after cache publication, and failure cannot leave partial SVG
		// pixels on the reading viewport.
		GraySurface block;
		if (!block.create(box.width, box.height))
			return false;
		MermaidSource source;
		if (!extractMermaidSource(doc, id, source)) {
			++counters.sourceErrors;
			printf("DIAGRAM node=%u status=source-error\n", id);
			if (!placeholder(block, *regular, mono,
					"Mermaid: исходный код недоступен", null))
				return false;
		} else {
			SvgData svg;
			const cacheStart = nowMs();
			const status = cache.load(source.text, svg);
			const cacheMs = nowMs() - cacheStart;
			final switch (status) {
			case CacheStatus.hit:
				SvgResult svgResult;
				const paintStart = nowMs();
				if (renderCached(svg.text, block, *(mono is null ? regular : mono), svgResult)) {
					++counters.hits;
					const partial = svgResult.unsupportedElements
						|| svgResult.unsupportedProperties || svgResult.unsupportedValues
						|| svgResult.skippedCssRules || svgResult.skippedInlineDeclarations;
					if (partial)
						++counters.partialSvgs;
					printf("DIAGRAM node=%u status=hit source_bytes=%zu svg_bytes=%zu geometry=%zu glyphs=%zu markers=%zu partial=%u unsupported_elements=%zu unsupported_properties=%zu unsupported_values=%zu skipped_css=%zu skipped_inline=%zu cache_ms=%.3f paint_ms=%.3f\n",
							id, source.text.length, svg.text.length, svgResult.geometry,
							svgResult.glyphs, svgResult.markers, cast(uint) partial,
							svgResult.unsupportedElements, svgResult.unsupportedProperties,
							svgResult.unsupportedValues, svgResult.skippedCssRules,
							svgResult.skippedInlineDeclarations, cacheMs, nowMs() - paintStart);
				} else {
					++counters.renderErrors;
					printf("DIAGRAM node=%u status=render-error source_bytes=%zu svg_error=%u svg_node=%u\n", id,
							source.text.length, cast(uint) svgResult.error, svgResult.errorNode);
					block.clear();
					if (!placeholder(block, *regular, mono,
							"Mermaid: кеш есть, SVG не поддержан", source.text))
						return false;
				}
				break;
			case CacheStatus.miss:
				++counters.misses;
				printf("DIAGRAM node=%u status=miss source_bytes=%zu cache_ms=%.3f\n",
						id, source.text.length, cacheMs);
				if (!recordPending(id, status) || !placeholder(block, *regular, mono,
						"Mermaid: ожидается фоновый рендер", source.text))
					return false;
				break;
			case CacheStatus.invalid:
				++counters.invalid;
				printf("DIAGRAM node=%u status=invalid source_bytes=%zu cache_ms=%.3f\n",
						id, source.text.length, cacheMs);
				if (!recordPending(id, status) || !placeholder(block, *regular, mono,
						"Mermaid: кеш недействителен", source.text))
					return false;
				break;
			case CacheStatus.ioError:
				++counters.ioErrors;
				printf("DIAGRAM node=%u status=io-error source_bytes=%zu cache_ms=%.3f\n",
						id, source.text.length, cacheMs);
				if (!recordPending(id, status) || !placeholder(block, *regular,
						mono, "Mermaid: ошибка чтения кеша", source.text))
					return false;
				break;
			}
		}
		return composite(block, box, surface);
	}
}

// Cache contains serialized SVG; the native SVG rasterizer handles its
// embedded styles and viewBox. Require a viewBox to scale without guessing.
private bool renderCached(const(char)[] bytes, ref GraySurface block,
		ref Font font, out SvgResult result) nothrow
{
	Document svg;

	HtmlDiagnostic issue;
	if (!parseHtml(bytes, svg, issue)) {
		result.error = SvgError.syntax;
		return false;
	}
	const id = svg.firstElementByTag("svg");
	auto n = svg.node(id);
	if (n is null || n.kind != NodeKind.element || n.namespaceId != DomNamespace.svg) {
		result.error = SvgError.invalid;
		return false;
	}
	SvgBounds view;
	bool present;
	if (!readSvgViewBox(svg, id, view, present) || !present) {
		result.error = SvgError.syntax;
		result.errorNode = id;
		return false;
	}
	// Keep the complete diagram in the reserved block rather than crop or
	// stretch it. Inner rectangle leaves a small e-ink breathing margin.
	enum double padding = 16;
	const availableW = block.width - 2 * padding, availableH = block.height - 2 * padding;
	const scale = min(availableW / view.width, availableH / view.height);
	const w = view.width * scale, h = view.height * scale;
	if (!(w > 0 && h > 0 && w <= availableW + 0.001 && h <= availableH + 0.001)) {
		result.error = SvgError.invalid;
		return false;
	}
	SvgViewport viewport = SvgViewport((block.width - w) / 2, (block.height - h) / 2, w, h);
	StyleSheet author;
	if (!renderSvg(svg, id, author, block, font, viewport, result, true))
		return false;
	if (!result.geometry && !result.glyphs && !result.markers) {
		result.error = SvgError.invalid;
		return false;
	}
	return true;
}
