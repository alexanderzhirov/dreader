module layout_inline_test;

import pbengine.dom;
import pbengine.html;
import pbengine.css;
import pbengine.layout;
import pbengine.font;
import pbengine.surface;
import core.stdc.stdio : puts, printf;

private struct Probe {
	bool fallback, invalid, failPaint;
	size_t queries, paints, observed;
	NodeId object;
	uint fontPx, availableWidth;
	LayoutInlineBox box;
}

private LayoutInlineStatus query(Probe* p, const Document doc, NodeId node,
		uint fontPx, uint availableWidth, out LayoutInlineMetrics metrics) nothrow @nogc
{
	if (!doc.attribute(node, "data-inline").length)
		return LayoutInlineStatus.unhandled;

	++p.queries;
	p.object = node;
	p.fontPx = fontPx;
	p.availableWidth = availableWidth;
	if (p.fallback)
		return LayoutInlineStatus.sourceFallback;
	metrics = LayoutInlineMetrics(p.invalid ? availableWidth + 1 : 50, 40, 15);
	return LayoutInlineStatus.handled;
}

private bool paint(Probe* p, const Document doc, NodeId node,
		const ref LayoutInlineBox box, ref GraySurface surface) nothrow @nogc
{
	++p.paints;
	p.box = box;
	if (p.failPaint || p.object != node || box.clipLeft < 0
			|| box.clipRight > surface.width || box.clipRight <= box.clipLeft
			|| box.visibleTop + box.visibleHeight > surface.height)
		return false;
	// Real diagnostic pixels reserve and paint the exact atomic content box.
	surface.fillRect(box.clipLeft, cast(int) box.visibleTop,
			box.clipRight - box.clipLeft, cast(int) box.visibleHeight, 70);
	return true;
}

private bool observe(Probe* p, const Document doc, NodeId node, uint fontPx, uint availableWidth) nothrow @nogc
{
	++p.observed;
	return p.object == node && p.fontPx == fontPx && p.availableWidth == availableWidth;
}
/// Inline layout roles backed by the probe's recorded expectations.
private final class ProbeRoles : InlineObjectProvider, InlineFallbackObserver {
	private Probe* p;
	this(Probe* p)
	{
		this.p = p;
	}

nothrow:
	LayoutInlineStatus queryInline(const Document doc, NodeId node, uint fontPx,
			uint availableWidth, out LayoutInlineMetrics metrics)
	{
		return query(p, doc, node, fontPx, availableWidth, metrics);
	}

	bool paintInline(const Document doc, NodeId node, const ref LayoutInlineBox box,
			ref GraySurface surface)
	{
		return paint(p, doc, node, box, surface);
	}

	bool observeInlineFallback(const Document doc, NodeId node, uint fontPx, uint availableWidth)
	{
		return observe(p, doc, node, fontPx, availableWidth);
	}
}

private ubyte pixel(ref GraySurface s, uint x, uint y)
{
	return s.pixels[cast(size_t) y * s.width + x];
}

private bool require(bool condition, const(char)* message, ref Probe p, ref LayoutResult result)
{
	if (!condition)
		printf("FAIL inline %s error=%u node=%u lines=%zu height=%u objects=%zu visible=%zu " ~ "fallbacks=%zu observed=%zu paint=(%d,%d baseline=%d visible=%u+%u clips=%d..%d) anchor=%u/%zu/%d target=%u/%u\n",
				message, cast(uint) result.error, result.errorNode, result.lines,
				result.contentHeight, result.inlineObjects, result.visibleInlineObjects,
				result.inlineFallbacks, p.observed, p.box.x, p.box.y,
				p.box.baseline, p.box.visibleTop, p.box.visibleHeight,
				p.box.clipLeft, p.box.clipRight, result.firstVisibleAnchor.node,
				result.firstVisibleAnchor.byteOffset, result.firstVisibleAnchor.screenY,
				cast(uint) result.targetAnchorFound, result.targetAnchorDocumentY);
	return condition;
}

private int run(int argc, char** argv)
{

	if (argc != 4) {
		puts("usage: layout_inline_test REGULAR.ttf MONO.ttf OUTPUT.png");
		return 2;
	}
	Font regular, mono;
	if (!regular.open(argv[1], 20) || !mono.open(argv[2], 20))
		return 1;
	Document doc;
	scope (exit)
		doc = null;
	StyleSheet sheet;
	scope (exit)
		sheet = null;
	HtmlDiagnostic hd;
	CssDiagnostic cd;
	if (!parseStylesheet("", sheet, cd)
			|| !parseHtml("<div><span id='formula' data-inline='ready'>abc</span>!</div>", doc, hd))
		return 1;
	GraySurface surface;
	if (!surface.create(100, 120))
		return 1;
	LayoutOptions options;
	options.margin = 10;
	options.baseFontSize = 20;
	LayoutResult result;
	Probe p;
	auto provider = LayoutObjectProvider.of(new ProbeRoles(&p));

	// Tall inline atom sets the line baseline. Its punctuation remains
	// an ordinary glyph right after the object and supplies a stable anchor.
	if (!require(layoutDocument(doc, sheet, surface, mono, result, options,
			&mono, provider) && p.queries == 1 && p.paints == 1 && !p.observed
			&& result.inlineObjects == 1 && result.visibleInlineObjects == 1
			&& result.glyphs == 1 && result.lines == 1
			&& result.contentHeight == 75 && p.box.x == 10 && p.box.y == 10
			&& p.box.baseline == 50 && p.box.metrics.width == 50
			&& p.box.metrics.ascent == 40 && p.box.metrics.descent == 15
			&& p.box.clipLeft == 10 && p.box.clipRight == 60
			&& p.box.visibleTop == 10 && p.box.visibleHeight == 55
			&& pixel(surface, 10, 10) == 70 && pixel(surface, 59, 64) == 70 && pixel(surface, 9,
			20) == 255 && result.firstVisibleAnchor.node && result.firstVisibleAnchor.byteOffset == 0
			&& result.firstVisibleAnchor.screenY == 50,
			"tall fraction baseline and adjacent punctuation", p, result))
		return 1;
	const anchor = result.firstVisibleAnchor;
	if (doc.text(anchor.node) != "!")
		return 1;
	p = Probe.init;
	p.fallback = true;
	options.targetAnchor = anchor;
	if (!require(layoutDocument(doc, sheet, surface, mono, result, options,
			&mono, provider) && !result.inlineObjects && result.inlineFallbacks == 1
			&& result.visibleInlineFallbacks == 1 && p.observed == 1 && !p.paints
			&& result.glyphs == 4 && result.firstVisibleAnchor.node == anchor.node && result.targetAnchorFound
			&& result.targetAnchorDocumentY == cast(uint) result.firstVisibleAnchor.screenY
			&& result.targetAnchorDocumentY < 50,
			"cold raw fallback and stable text baseline", p, result))
		return 1;

	// An ordinary word already occupying most of the available width
	// pushes the next word (atom + punctuation) onto the next line intact.
	if (!parseHtml("<div>AAAA <span id='formula' data-inline='ready'>raw</span>!</div>", doc, hd))
		return 1;
	p = Probe.init;
	options = LayoutOptions.init;
	options.margin = 10;
	options.baseFontSize = 20;
	if (!require(layoutDocument(doc, sheet, surface, mono, result, options,
			&mono, provider) && result.lines == 2 && p.paints == 1
			&& result.inlineObjects == 1 && p.box.x == 10 && p.box.y > 10
			&& p.box.baseline == p.box.y + 40 && result.glyphs == 5
			&& !result.forcedWordSplits, "atomic word wrap with punctuation", p, result))
		return 1;
	const top = p.box.y;
	const content = result.contentHeight;
	p = Probe.init;
	options.scrollY = cast(uint) top + 13;
	if (!require(layoutDocument(doc, sheet, surface, mono, result, options,
			&mono, provider) && p.paints == 1 && p.box.y == -13
			&& p.box.baseline == 27 && p.box.visibleTop == 0 && p.box.visibleHeight == 42
			&& result.contentHeight == content && pixel(surface, 10, 0) == 70
			&& pixel(surface, 59, 41) == 70 && pixel(surface, 10, 42) == 255 && surface.writePng(argv[3]),
			"vertical clipping and stable geometry while scrolling", p, result))
		return 1;
	p = Probe.init;
	options.scrollY = 10_000;
	if (!require(layoutDocument(doc, sheet, surface, mono, result, options,
			&mono, provider) && result.inlineObjects == 1 && !result.visibleInlineObjects
			&& !p.paints, "offscreen atom does not paint", p, result))
		return 1;
	p = Probe.init;
	p.fallback = true;
	if (!require(layoutDocument(doc, sheet, surface, mono, result, options,
			&mono, provider) && result.inlineFallbacks == 1 && !result.visibleInlineFallbacks
			&& !p.observed, "offscreen raw text never schedules", p, result))
		return 1;

	if (!parseHtml("<div><span data-inline='miss'>raw raw raw raw raw raw raw</span> end</div>",
			doc, hd))
		return 1;
	p = Probe.init;
	p.fallback = true;
	options.scrollY = 0;
	if (!require(layoutDocument(doc, sheet, surface, mono, result, options,
			&mono, provider) && result.lines > 1 && p.observed == 1 && result.visibleInlineFallbacks == 1,
			"wrapped source observed once despite multiple visible lines", p, result))
		return 1;
	if (!parseHtml("<div><span data-inline='miss'>   </span> end</div>", doc, hd))
		return 1;
	p = Probe.init;
	p.fallback = true;
	if (!require(layoutDocument(doc, sheet, surface, mono, result, options,
			&mono, provider) && result.inlineFallbacks == 1 && !result.visibleInlineFallbacks
			&& !p.observed, "whitespace fallback has no visible source ink", p, result))
		return 1;

	p = Probe.init;
	p.invalid = true;
	if (!require(!layoutDocument(doc, sheet, surface, mono, result, options,
			&mono, provider) && result.error == LayoutError.objectProvider
			&& result.errorNode == p.object, "oversized atom rejected", p, result))
		return 1;
	p = Probe.init;
	p.failPaint = true;
	if (!require(!layoutDocument(doc, sheet, surface, mono, result, options,
			&mono, provider) && result.error == LayoutError.objectProvider
			&& result.errorNode == p.object && p.paints == 1,
			"explicit inline painter failure", p, result))
		return 1;
	puts(
			"PASS inline atomic word packing, fraction baseline, clipping, actual fallback visibility, text anchor");
	return 0;
}

int main(string[] args)
{
	import std.string : toStringz;

	auto argv = new char*[args.length + 1];
	foreach (i, arg; args)
		argv[i] = cast(char*) arg.toStringz();
	return run(cast(int) args.length, argv.ptr);
}
