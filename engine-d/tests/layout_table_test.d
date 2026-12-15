module layout_table_test;

import pbengine.dom;
import pbengine.html;
import pbengine.css;
import pbengine.layout;
import pbengine.table : TableIssue;
import pbengine.font;
import pbengine.surface;
import core.stdc.stdio : puts, printf;
import std.algorithm.comparison : min, max;

private struct Probe {
	size_t readyQueries, fallbackQueries, paints, observed;
	LayoutInlineBox box;
}

private LayoutInlineStatus query(Probe* p, const Document doc, NodeId node,
		uint fontPx, uint availableWidth, out LayoutInlineMetrics metrics) nothrow @nogc
{
	auto value = doc.attribute(node, "data-inline");
	if (!value.length)
		return LayoutInlineStatus.unhandled;

	if (fontPx != 20 || availableWidth != 82)
		return LayoutInlineStatus.error;
	if (byteEqual(value, "ready")) {
		++p.readyQueries;
		metrics = LayoutInlineMetrics(40, 35, 10);
		return LayoutInlineStatus.handled;
	}
	if (byteEqual(value, "miss")) {
		++p.fallbackQueries;
		return LayoutInlineStatus.sourceFallback;
	}
	return LayoutInlineStatus.error;
}

private bool paint(Probe* p, const Document doc, NodeId node,
		const ref LayoutInlineBox box, ref GraySurface surface) nothrow @nogc
{
	++p.paints;
	p.box = box;
	surface.fillRect(box.clipLeft, cast(int) box.visibleTop,
			box.clipRight - box.clipLeft, cast(int) box.visibleHeight, 45);
	return true;
}

private bool observe(Probe* p, const Document doc, NodeId node, uint fontPx, uint availableWidth) nothrow @nogc
{

	if (fontPx != 20 || availableWidth != 82 || !byteEqual(doc.attribute(node,
			"data-inline"), "miss"))
		return false;
	++p.observed;
	return true;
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

private uint inkLeft(ref GraySurface s, uint left, uint right, uint top, uint bottom)
{
	uint answer = uint.max;
	foreach (y; top .. bottom)
		foreach (x; left .. right)
			if (pixel(s, x, y) < 160)
				answer = min(answer, x);
	return answer;
}

private bool require(bool condition, const(char)* message, ref LayoutResult result, ref Probe p)
{
	if (!condition)
		printf("FAIL table %s error=%u node=%u issue=%u height=%u lines=%zu tables=%zu rows=%zu visible=%zu cells=%zu glyphs=%zu unsupported=%zu/%zu/%zu ready_q=%zu fallback_q=%zu paint=%zu observe=%zu\n",
				message, cast(uint) result.error, result.errorNode,
				cast(uint) result.tableIssue, result.contentHeight, result.lines, result.tables, result.tableRows,
				result.visibleTableRows, result.tableCells, result.glyphs,
				result.unsupportedElements, result.unsupportedProperties,
				result.unsupportedValues, p.readyQueries, p.fallbackQueries, p.paints, p.observed);
	return condition;
}

private int run(int argc, char** argv)
{

	if (argc != 4) {
		puts("usage: layout_table_test REGULAR.ttf MONO.ttf OUTPUT.png");
		return 2;
	}
	Font regular, mono;
	if (!regular.open(argv[1], 20) || !mono.open(argv[2], 20))
		return 1;
	GlyphView glyph;
	if (!mono.glyph('X', glyph))
		return 1;
	const advance = cast(uint)(glyph.advance64 + 32) / 64;
	uint firstInk = glyph.width;
	const stride = cast(uint)(glyph.pitch < 0 ? -glyph.pitch : glyph.pitch);
	foreach (y; 0 .. glyph.rows) {
		const row = glyph.pitch < 0 ? glyph.rows - 1 - y : y;
		foreach (x; 0 .. glyph.width) {
			const alpha = glyph.buffer[cast(size_t) row * stride + x];
			if ((238u * (255 - alpha) + 127) / 255 < 160)
				firstInk = min(firstInk, x);
		}
	}
	if (firstInk == glyph.width)
		return 1;
	const bearing = glyph.left + cast(int) firstInk;
	Document doc;
	scope (exit)
		doc = null;
	StyleSheet sheet;
	scope (exit)
		sheet = null;
	HtmlDiagnostic hd;
	CssDiagnostic cd;
	// This is the exact GFM shape emitted by the Markdown model: thead,
	// tbody, rectangular rows and per-cell text-align declarations.
	enum html = "<table>\n<thead><tr>" ~ "<th style='text-align:left'>X</th>" ~ "<th style='text-align:center'>X</th>" ~ "<th style='text-align:right'>X</th></tr></thead>\n" ~ "<tbody><tr><td><span data-inline='miss'>x+y</span> Длинный русский текст в узкой колонке переносится на несколько строк.</td>" ~ "<td><code>const x = 42;</code></td>" ~ "<td style='text-align:right'><span data-inline='ready'>raw</span>!</td></tr>\n" ~ "<tr><td>Конец</td><td>код</td><td>42</td></tr></tbody></table>";
	if (!parseHtml(html, doc, hd) || !parseStylesheet("", sheet, cd))
		return 1;
	GraySurface surface;
	if (!surface.create(300, 220))
		return 1;
	LayoutOptions options;
	options.margin = 10;
	options.baseFontSize = 20;
	Probe p;
	LayoutResult result;
	auto provider = LayoutObjectProvider.of(new ProbeRoles(&p));
	if (!require(layoutDocument(doc, sheet, surface, mono, result, options,
			&mono, provider) && result.tables == 1 && result.tableRows == 3 && result.tableCells == 9
			&& result.visibleTableRows == 2 && result.contentHeight > 240 && !result.unsupportedElements
			&& !result.unsupportedProperties && !result.unsupportedValues
			&& p.readyQueries == 1 && p.fallbackQueries == 1 && p.paints == 1
			&& p.observed == 1 && result.inlineObjects == 1 && result.inlineFallbacks == 1,
			"GFM rows fit wrapped Cyrillic/code and memoized inline providers", result, p))
		return 1;
	// Equal columns: x=10/103/196/289, five-pixel padding. Header goes
	// from y=17 through 53; horizontal divider at y=54.
	const expectedLeft = cast(uint)(16 + bearing), expectedCenter = cast(uint)(
			109 + cast(int)(82 - advance) / 2 + bearing),
		expectedRight = cast(uint)(202 + cast(int)(82 - advance) + bearing);
	const a = inkLeft(surface, 16, 98, 22, 49), b = inkLeft(surface, 109, 191,
			22, 49), c = inkLeft(surface, 202, 284, 22, 49);
	if (!require(a == expectedLeft && b == expectedCenter && c == expectedRight
			&& pixel(surface, 10, 16) == 80 && pixel(surface, 103, 30) == 80
			&& pixel(surface, 196, 30) == 80 && pixel(surface, 289, 30) == 80
			&& pixel(surface, 90, 18) == 238 && pixel(surface, 100, 54) == 80 && p.box.clipRight <= 284
			&& p.box.metrics.width == 40,
			"exact left/center/right text alignment and shared borders", result, p)) {
		printf("ink x=%u,%u,%u expected=%u,%u,%u glyph advance=%u bearing=%d\n",
				a, b, c, expectedLeft, expectedCenter, expectedRight, advance, bearing);
		return 1;
	}
	if (!surface.writePng(argv[3]))
		return 1;
	const height = result.contentHeight, anchor = result.firstVisibleAnchor;
	if (!anchor.node || doc.text(anchor.node) != "X")
		return 1;
	p = Probe.init;
	options.scrollY = 60;
	options.targetAnchor = anchor;
	if (!require(layoutDocument(doc, sheet, surface, mono, result, options,
			&mono, provider) && result.contentHeight == height && result.targetAnchorFound
			&& result.targetAnchorDocumentY == cast(uint) anchor.screenY
			&& pixel(surface, 10, 0) == 80 && pixel(surface, 103, 0) == 80
			&& pixel(surface, 196, 100) == 80 && pixel(surface, 289, 100) == 80
			&& p.readyQueries == 1 && p.fallbackQueries == 1,
			"viewport clipping, stable row geometry and ordinary anchor", result, p))
		return 1;
	p = Probe.init;
	options.scrollY = 10_000;
	if (!require(layoutDocument(doc, sheet, surface, mono, result, options,
			&mono, provider) && result.contentHeight == height && result.tableRows == 3
			&& !result.visibleTableRows && !p.paints && !p.observed && result.targetAnchorFound && p.readyQueries == 1
			&& p.fallbackQueries == 1,
			"offscreen table no paint/observe, queries only once", result, p))
		return 1;

	options.scrollY = 0;
	options.targetAnchor = LayoutAnchor.init;
	if (!parseHtml("<table><tr><td colspan='2'>unsupported</td></tr></table>", doc, hd))
		return 1;
	p = Probe.init;
	if (!require(!layoutDocument(doc, sheet, surface, mono, result, options,
			&mono, provider) && result.error == LayoutError.table
			&& result.tableIssue == TableIssue.span, "colspan explicit unsupported", result, p))
		return 1;
	if (!parseHtml("<table><tr><td><table><tr><td>nested</td></tr></table></td></tr></table>",
			doc, hd))
		return 1;
	if (!require(!layoutDocument(doc, sheet, surface, mono, result, options,
			&mono, provider) && result.error == LayoutError.table
			&& result.tableIssue == TableIssue.structure,
			"nested table explicit unsupported", result, p))
		return 1;
	if (!parseHtml("<table><tr><td>A</td><td>B</td><td>C</td></tr></table>",
			doc, hd) || !surface.create(40, 100))
		return 1;
	if (!require(!layoutDocument(doc, sheet, surface, mono, result, options,
			&mono, provider) && result.error == LayoutError.narrowBox,
			"too narrow columns explicit error", result, p))
		return 1;
	puts(
			"PASS native GFM table columns, wrapped cell heights, borders, alignment, inline math, anchors and clipping");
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
