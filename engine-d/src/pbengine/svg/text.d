// Horizontal SVG text and tspan labels. Metrics and raster use the same
// FreeType face and UTF-8 decoder. Affine glyph masks sample in inverse space.
module pbengine.svg.text;
import pbengine.dom : DocumentView, Document, NodeId, NodeKind, asciiEqual;
import pbengine.css : StyleSheetView, StyleSheet, CascadedStyle, CssDiagnostic, cascade;
import pbengine.font : Font, GlyphView, FontMetrics;
import pbengine.typography.metrics : GlyphMetrics;
import pbengine.surface : GraySurface;
import pbengine.vector : Matrix, Point;
import pbengine.svg.model;
import pbengine.svg.numbers;
import pbengine.svg.colors;
import pbengine.svg.style;
import pbengine.svg.shapes : numberAttr;
import pbengine.svg.stylesheet : enclosingSvg;
import pbengine.svg.viewport : readViewBox;
import pbengine.svg.style_cache : SvgStyleCache;
import core.stdc.math : floor, ceil;
import std.algorithm.comparison : min, max;
import core.stdc.stdlib : malloc, realloc, free;
import core.stdc.string : memcpy;

package:
nothrow:
private bool nextScalar(ref const(char)[] s, out dchar scalarValue)
{
	if (!s.length)
		return false;
	const b0 = cast(ubyte) s[0];
	uint n, cp, m;
	if (b0 < 128) {
		n = 1;
		cp = b0;
		m = 0;
	} else if (b0 >= 0xC2 && b0 <= 0xDF) {
		n = 2;
		cp = b0 & 31;
		m = 128;
	} else if (b0 >= 0xE0 && b0 <= 0xEF) {
		n = 3;
		cp = b0 & 15;
		m = 0x800;
	} else if (b0 >= 0xF0 && b0 <= 0xF4) {
		n = 4;
		cp = b0 & 7;
		m = 0x10000;
	} else
		return false;
	if (s.length < n)
		return false;
	foreach (i; 1 .. n) {
		auto b = cast(ubyte) s[i];
		if ((b & 0xC0) != 0x80)
			return false;
		cp = (cp << 6) | (b & 63);
	}
	if (cp < m || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF))
		return false;
	scalarValue = cast(dchar) cp;
	s = s[n .. $];
	return true;
}
/// Exact metrics of a glyph at the font's current size from the per-face
/// cache (filled by the same FT_LOAD_RENDER load). Measuring never needs
/// the bitmap, so repeated geometry queries skip FreeType entirely.
private bool glyphMetrics(ref Font font, dchar cp, out GlyphMetrics metrics)
{
	return font.measureGlyph(cp, font.pixelSize, metrics);
}

private bool glyphAdvance(ref Font font, const(char)[] text, out double advance)
{
	advance = 0;
	while (text.length) {
		dchar cp;
		if (!nextScalar(text, cp))
			return false;
		GlyphMetrics g;
		if (!glyphMetrics(font, cp, g))
			return false;
		advance += g.advance64 / 64.0;
	}
	return true;
}
/// Largest destination span (pixels) sampled through per-glyph tables.
private enum int separableSpan = 1024;
/// `bitmap` for a transform without rotation or skew (horizontal text):
/// a subsample's source column depends on x alone and its row on y alone.
/// `Matrix.apply` adds `c*y` (or `b*x`), which is a signed zero here, so
/// each table entry is the exact double of the per-pixel computation and
/// the output is pixel-identical; it only avoids four affine maps a pixel.
private void separableBitmap(ref GraySurface surface, const ref Matrix inverse,
		int x0, int y0, int x1, int y1, int left, int top, const ref GlyphView glyph,
		uint pitch, Paint paint, uint shadeAlpha, const(ubyte)[] clip)
{
	int[2 * separableSpan] columns = void; // source column or -1
	ptrdiff_t[2 * separableSpan] rows = void; // source row offset or -1
	// Sample in canvas coordinates: pixel + the surface's integer origin.
	const cx0 = x0 + surface.originX, cy0 = y0 + surface.originY;
	foreach (i; 0 .. x1 - x0)
		foreach (dx; 0 .. 2) {
			const px = inverse.apply(Point(cx0 + i + (dx + 0.5) / 2, cy0)).x;
			columns[2 * i + dx] = px < left || px >= cast(double) left + glyph.width
				? -1 : cast(int) cast(uint)(px - left);
		}
	foreach (i; 0 .. y1 - y0)
		foreach (dy; 0 .. 2) {
			const py = inverse.apply(Point(cx0, cy0 + i + (dy + 0.5) / 2)).y;
			if (py < top || py >= cast(double) top + glyph.rows) {
				rows[2 * i + dy] = -1;
				continue;
			}
			const row = cast(uint)(py - top);
			rows[2 * i + dy] = cast(ptrdiff_t)(glyph.pitch < 0 ? glyph.rows - 1 - row : row) * pitch;
		}
	foreach (i; 0 .. y1 - y0) {
		const y = y0 + i, r0 = rows[2 * i], r1 = rows[2 * i + 1];
		if (r0 < 0 && r1 < 0)
			continue;
		foreach (j; 0 .. x1 - x0) {
			const c0 = columns[2 * j], c1 = columns[2 * j + 1];
			uint sum;
			if (r0 >= 0) {
				if (c0 >= 0)
					sum += glyph.buffer[r0 + c0];
				if (c1 >= 0)
					sum += glyph.buffer[r0 + c1];
			}
			if (r1 >= 0) {
				if (c0 >= 0)
					sum += glyph.buffer[r1 + c0];
				if (c1 >= 0)
					sum += glyph.buffer[r1 + c1];
			}
			if (!sum)
				continue;
			const x = x0 + j;
			uint a = (sum * shadeAlpha + 510) / 1020;
			if (clip.length)
				a = (a * clip[cast(size_t) y * surface.width + x] + 127) / 255;
			if (a)
				surface.blend(x, y, paint.shade, cast(ubyte) a);
		}
	}
}

private bool bitmap(ref GraySurface surface, Matrix m, int left, int top,
		const ref GlyphView glyph, Paint paint, double alpha, const(ubyte)[] clip)
{
	if (!glyph.width || !glyph.rows)
		return true;
	if (glyph.pixelMode != 2 || glyph.numGrays != 256 || glyph.buffer is null
			|| glyph.pitch == int.min || glyph.pitch == 0 || glyph.width > 4096 || glyph.rows > 4096)
		return false;
	auto pitch = cast(uint)(glyph.pitch < 0 ? -glyph.pitch : glyph.pitch);
	if (pitch < glyph.width)
		return false;
	BoundsBuilder extent;
	if (!extent.rect(m, left, top, glyph.width, glyph.rows))
		return false;
	// The mask is placed in canvas coordinates; pixels are relative to the
	// surface's integer origin.
	const ox = surface.originX, oy = surface.originY;
	const x0 = cast(int) max(0.0, min(cast(double) surface.width, floor(extent.left) - ox));
	const y0 = cast(int) max(0.0, min(cast(double) surface.height, floor(extent.top) - oy));
	const x1 = cast(int) max(0.0, min(cast(double) surface.width, ceil(extent.right) - ox));
	const y1 = cast(int) max(0.0, min(cast(double) surface.height, ceil(extent.bottom) - oy));
	Matrix inverse;
	if (!m.inverse(inverse))
		return true; // zero area
	const shadeAlpha = combinedAlpha(paint, alpha, 1);
	if (inverse.b == 0 && inverse.c == 0 && x1 - x0 <= separableSpan && y1 - y0 <= separableSpan) {
		separableBitmap(surface, inverse, x0, y0, x1, y1, left, top, glyph,
				pitch, paint, shadeAlpha, clip);
		return true;
	}
	foreach (y; y0 .. y1)
		foreach (x; x0 .. x1) {
			uint sum;
			// Sample four subpixels to preserve thin strokes at e-ink scale.
			foreach (dy; 0 .. 2)
				foreach (dx; 0 .. 2) {
					auto p = inverse.apply(Point(x + ox + (dx + 0.5) / 2, y + oy + (dy + 0.5) / 2));
					if (p.x < left || p.y < top
							|| p.x >= cast(double) left + glyph.width
							|| p.y >= cast(double) top + glyph.rows)
						continue;
					auto col = cast(uint)(p.x - left), row = cast(uint)(p.y - top);
					sum += glyph.buffer[cast(size_t)(glyph.pitch < 0
								? glyph.rows - 1 - row : row) * pitch + col];
				}
			uint a = (sum * shadeAlpha + 510) / 1020;
			if (clip.length)
				a = (a * clip[cast(size_t) y * surface.width + x] + 127) / 255;
			if (a)
				surface.blend(x, y, paint.shade, cast(ubyte) a);
		}
	return true;
}
/// `bitmap`, repeated `passes` times one device pixel further right each
/// time: synthetic bold, as in page text. One pass paints exactly `bitmap`.
private bool paintGlyph(ref GraySurface surface, Matrix m, int left, int top,
		const ref GlyphView glyph, Paint paint, double alpha, const(ubyte)[] clip, uint passes)
{
	if (passes <= 1)
		return bitmap(surface, m, left, top, glyph, paint, alpha, clip);
	foreach (shift; 0 .. passes)
		if (!bitmap(surface, translate(shift, 0).multiply(m), left, top,
				glyph, paint, alpha, clip))
			return false;
	return true;
}
/// Synthetic bold strength for a device glyph size (about 1/20 em).
private uint boldPasses(const ref Style s, uint size)
{
	return s.bold ? 1 + max(1u, size / 20) : 1;
}
// Raster at the effective device pixel size instead of magnifying a small
// hinted bitmap. Keep the original measured logical advances/anchor: the
// high-resolution run is fitted into that same logical advance. Geometry
// queries still measure the exact same base-size glyphs as before.
private bool paintScaledRun(ref Font font, ref GraySurface surface, Matrix m,
		Style s, const(char)[] text, double x, double y, double advance, uint base,
		uint target, const(ubyte)[] clip, ref SvgResult report)
{
	if (!font.setSize(target))
		return false;
	double targetAdvance;
	if (!glyphAdvance(font, text, targetAdvance))
		return false;
	const yScale = cast(double) base / target;
	const xScale = advance > 0 && targetAdvance > 0 ? advance / targetAdvance : yScale;
	auto mm = m.multiply(translate(x, y)).multiply(scale(xScale, yScale));
	double pen = 0;
	while (text.length) {
		dchar cp;
		if (!nextScalar(text, cp))
			return false;
		GlyphView g;
		if (!font.cachedGlyph(cp, g))
			return false;
		if (g.width && g.rows) {
			auto position = pen + g.left;
			const left = cast(int) floor(position), top = -g.top;
			if (!paintGlyph(surface, mm.multiply(translate(position - left,
					0)), left, top, g, s.fill, s.opacity * s.fillOpacity, clip,
					boldPasses(s, target)))
				return false;
			++report.glyphs;
		}
		pen += g.advance64 / 64.0;
	}
	return true;
}
/// False when a text run's logical box, widened by one em for ink
/// overhang, lies entirely outside the surface: its glyphs need no
/// loading or hinting (a zoomed window shows a small part of a diagram).
private bool runVisible(const GraySurface* surface, Matrix m, double x, double top,
		double width, double height, double em) nothrow @nogc
{
	double left = double.infinity, right = -double.infinity,
		upper = double.infinity, lower = -double.infinity;
	const Point[4] corners = [
		Point(x - em, top - em), Point(x + width + em, top - em),
		Point(x - em, top + height + em), Point(x + width + em, top + height + em)
	];
	foreach (corner; corners) {
		const p = m.apply(corner);
		left = min(left, p.x);
		right = max(right, p.x);
		upper = min(upper, p.y);
		lower = max(lower, p.y);
	}
	const ox = surface.originX, oy = surface.originY;
	return right >= ox && lower >= oy && left <= cast(double) ox + surface.width
		&& upper <= cast(double) oy + surface.height;
}

private bool outputGlyphs(ref Font font, GraySurface* surface, Matrix m,
		ref BoundsBuilder bounds, Style s, const(char)[] text, double x, double y,
		const(ubyte)[] clip, ref SvgResult report, double advance)
{
	const base = max(1u, cast(uint)(s.fontSize + 0.5));
	if (!font.setSize(base))
		return false;
	const paint = surface !is null && s.fill.visible && !s.hidden;
	const target = cast(uint) min(512.0, max(cast(double) base, ceil(base * scaleOf(m))));
	const highResolution = paint && target > base;
	auto original = text;
	if (s.anchor == TextAnchor.middle)
		x -= advance / 2;
	else if (s.anchor == TextAnchor.end)
		x -= advance;
	FontMetrics metrics;
	if (!font.metrics(metrics))
		return false;
	// Translate the authored baseline point to the alphabetic glyph
	// baseline using this actual face's metrics. A hanging baseline
	// without a font BASE table is synthesized from its ascent.
	final switch (s.baseline) {
	case Baseline.alphabetic:
		break;
	case Baseline.central:
		y += (metrics.ascent - metrics.descent) / 2;
		break;
	case Baseline.middle:
		y += metrics.xHeight64 > 0 ? metrics.xHeight / 2 : metrics.ascent / 4;
		break;
	case Baseline.hanging:
		y += metrics.ascent * 0.8;
		break;
	case Baseline.beforeEdge:
		y += metrics.ascent;
		break;
	case Baseline.afterEdge:
		y -= metrics.descent;
		break;
	}
	// SVG text bounding boxes include full logical font cells, even for
	// short glyphs/spaces. Ink overhang is included below as well. Mermaid
	// uses getBBox heights for message spacing and shape layout.
	const start = x;
	if (!bounds.rect(m, start, y - metrics.ascent, advance, metrics.ascent + metrics.descent))
		return false;
	double pen = x;
	const visible = paint && runVisible(surface, m, start, y - metrics.ascent,
			advance, metrics.ascent + metrics.descent, max(1.0, s.fontSize));
	const baseRaster = visible && !highResolution;
	while (text.length) {
		dchar cp;
		if (!nextScalar(text, cp))
			return false;
		GlyphView g;
		if (baseRaster) {
			if (!font.cachedGlyph(cp, g))
				return false;
		} else {
			// Bounds only: identical cached metrics, no bitmap load.
			GlyphMetrics cached;
			if (!glyphMetrics(font, cp, cached))
				return false;
			g.width = cached.width;
			g.rows = cached.rows;
			g.left = cached.left;
			g.top = cached.top;
			g.advance64 = cached.advance64;
		}
		if (g.width && g.rows) {
			const left = pen + g.left, top = y - g.top;
			if (!bounds.rect(m, left, top, g.width, g.rows))
				return false;
			if (baseRaster) {
				// Fractional placement remains in the transform.
				const ix = cast(int) floor(left), iy = cast(int) floor(top);
				auto mm = m.multiply(translate(left - ix, top - iy));
				if (!paintGlyph(*surface, mm, ix, iy, g, s.fill,
						s.opacity * s.fillOpacity, clip, boldPasses(s, base)))
					return false;
				++report.glyphs;
			}
		}
		pen += g.advance64 / 64.0;
	}
	if (highResolution && visible && !paintScaledRun(font, *surface, m, s,
			original, start, y, advance, base, target, clip, report))
		return false;
	return true;
}

private bool outputRun(ref Font font, GraySurface* surface, Matrix m,
		ref BoundsBuilder bounds, Style s, const(char)[] text, double x, double y,
		const(ubyte)[] clip, ref SvgResult report, out double advance)
{
	if (!font.setSize(max(1u, cast(uint)(s.fontSize + 0.5))) || !glyphAdvance(font, text, advance))
		return false;
	return outputGlyphs(font, surface, m, bounds, s, text, x, y, clip, report, advance);
}
// Horizontal text is laid out in chunks. An absolute x or y starts a
// fresh SVG text chunk, while nested tspans with only styles/relative
// positioning participate in the same chunk. Every run keeps its own
// computed font/style; text-anchor shifts the complete chunk, not each run.
private struct TextRun {
	const(char)[] text;
	Style style;
	Matrix transform;
	Point origin;
	double advance = 0;
}

private enum maxTextRuns = 4096;
private enum maxTextBytes = 65536;

private struct TextLayout {
	DocumentView doc;
	StyleSheetView author;
	StyleSheetView local;
	Font* font;
	GraySurface* surface;
	BoundsBuilder* bounds;
	const(ubyte)[] clip;
	SvgResult* report;
	SvgStyleCache cache;
	bool maskOnly; // shadow mask pass: nested runs paint black too
	TextRun* runs;
	size_t used, capacity, totalBytes, totalRuns;
	Point cursor;
	double chunkStart = 0;
	TextAnchor anchor;
	double percentWidth = -1, percentHeight = -1;

nothrow:
	void dispose()
	{
		free(runs);
		runs = null;
		used = capacity = 0;
	}

	void viewport(NodeId id)
	{
		auto svg = enclosingSvg(doc, id);
		if (!svg)
			return;
		SvgBounds box;
		bool present;
		if (readViewBox(doc, svg, box, present) && present) {
			percentWidth = box.width;
			percentHeight = box.height;
			return;
		}
		// A percentage viewport requires its enclosing layout; absent that
		// information don't guess a percentage reference.
		double n;
		if (lengthValue(doc.attribute(svg, "width"), 16, -1, n) && n >= 0)
			percentWidth = n;
		if (lengthValue(doc.attribute(svg, "height"), 16, -1, n) && n >= 0)
			percentHeight = n;
	}

	bool coordinates(NodeId id, Style s, out bool absolute, out Point position, out Point delta)
	{
		const x = doc.attribute(id, "x"), y = doc.attribute(id, "y"),
			dx = doc.attribute(id, "dx"), dy = doc.attribute(id, "dy");
		absolute = x.length != 0 || y.length != 0;
		position = cursor;
		delta = Point(0, 0);
		return (x.length == 0 || lengthValue(x, s.fontSize, percentWidth, position.x)) && (y.length == 0 || lengthValue(y,
				s.fontSize, percentHeight, position.y)) && (dx.length == 0 || lengthValue(dx,
				s.fontSize, percentWidth, delta.x)) && (dy.length == 0
				|| lengthValue(dy, s.fontSize, percentHeight, delta.y));
	}

	bool flush()
	{
		if (!used)
			return true;
		const extent = cursor.x - chunkStart;
		const shift = anchor == TextAnchor.middle ? extent / 2 : anchor == TextAnchor.end
			? extent : 0.0;
		foreach (i; 0 .. used) {
			auto run = &runs[i];
			Style unanchored = run.style;
			unanchored.anchor = TextAnchor.start;
			if (!outputGlyphs(*font, surface, run.transform, *bounds,
					unanchored, run.text, run.origin.x - shift, run.origin.y,
					clip, *report, run.advance))
				return false;
		}
		cursor.x -= shift;
		used = 0;
		return true;
	}

	bool append(const(char)[] text, Style style, Matrix matrix)
	{
		if (!text.length)
			return true;
		// Source slices are borrowed from the immutable DOM. Keep significant
		// spaces between Mermaid's inner tspans (including a leading space in
		// the second run); ignore formatting-only indentation before first ink.
		if (!used && !trimmed(text).length)
			return true;
		if (totalRuns >= maxTextRuns || text.length > maxTextBytes - totalBytes)
			return false;
		if (used == capacity) {
			const next = min(cast(size_t) maxTextRuns, max(cast(size_t) 8, capacity * 2));
			auto mem = cast(TextRun*) realloc(runs, next * TextRun.sizeof);
			if (mem is null)
				return false;
			runs = mem;
			capacity = next;
		}
		double advance;
		if (!font.setSize(max(1u, cast(uint)(style.fontSize + 0.5)))
				|| !glyphAdvance(*font, text, advance))
			return false;
		if (!used) {
			chunkStart = cursor.x;
			anchor = style.anchor;
		}
		runs[used++] = TextRun(text, style, matrix, cursor, advance);
		totalBytes += text.length;
		++totalRuns;
		cursor.x += advance;
		return true;
	}

	bool element(NodeId id, Style style, Matrix matrix, uint depth)
	{
		if (depth > 128)
			return false;
		if (style.displayNone)
			return true;
		bool absolute;
		Point position, delta;
		if (!coordinates(id, style, absolute, position, delta)) {
			unsupported(*report, id, "text coordinates", false, true);
			return true;
		}
		if (absolute) {
			if (!flush())
				return false;
			// A coordinate not supplied on the element inherits the current
			// anchored location (possibly changed by flushing the last chunk).
			if (!doc.attribute(id, "x").length)
				position.x = cursor.x;
			if (!doc.attribute(id, "y").length)
				position.y = cursor.y;
			cursor = position;
		}
		cursor = cursor + delta;
		for (NodeId child = doc.node(id).firstChild; child; child = doc.node(child).nextSibling) {
			auto node = doc.node(child);
			if (node.kind == NodeKind.text) {
				auto text = doc.text(child);
				if (!trimmed(text).length) {
					// Preserve an intentional ASCII space between text runs,
					// but skip serializer indentation containing newlines.
					bool indentation = false;
					foreach (ch; text)
						if (ch != ' ') {
							indentation = true;
							break;
						}
					if (indentation)
						continue;
				}
				if (!append(text, style, matrix))
					return false;
			} else if (node.kind == NodeKind.element) {
				auto tag = doc.name(child);
				if (!asciiEqual(tag, "tspan") && !asciiEqual(tag, "a")) {
					unsupported(*report, child, tag, true);
					continue;
				}
				Style nested;
				if (!resolveStyle(doc, child, author, local, style, nested, *report, cache))
					return false;
				if (maskOnly)
					blacken(nested);
				Matrix t;
				if (!parseSvgTransform(doc.attribute(child, "transform"), t))
					return false;
				if (!element(child, nested, matrix.multiply(t), depth + 1))
					return false;
			}
		}
		return true;
	}
}

bool renderText(const Document doc, NodeId id, const StyleSheet author, const StyleSheet local,
		ref Font font, GraySurface* surface, Matrix matrix, ref BoundsBuilder bounds,
		Style s, const(ubyte)[] clip, ref SvgResult report,
		SvgStyleCache cache = null, bool maskOnly = false)
{
	TextLayout layout;
	layout.doc = doc;
	layout.author = author;
	layout.local = local;
	layout.font = &font;
	layout.cache = cache;
	layout.maskOnly = maskOnly;
	layout.surface = surface;
	layout.bounds = &bounds;
	layout.clip = clip;
	layout.report = &report;
	scope (exit)
		layout.dispose();
	layout.viewport(id);
	return layout.element(id, s, matrix, 0) && layout.flush();
}
// Deliberate narrow foreignObject reader: a bounded flattened text block with
// SVG viewport, explicit line breaks and word wrap; HTML layout is diagnosed.
bool renderForeignText(const Document doc, NodeId id, const StyleSheet author, const StyleSheet local,
		ref Font font, GraySurface* surface, Matrix matrix, ref BoundsBuilder bounds,
		Style s, const(ubyte)[] clip, ref SvgResult report,
		SvgStyleCache cache = null, bool maskOnly = false)
{
	double x, y, w, h;
	if (!numberAttr(doc, id, "x", 0, x) || !numberAttr(doc, id, "y", 0, y)
			|| !numberAttr(doc, id, "width", 0, w) || !numberAttr(doc, id,
				"height", 0, h) || w < 0 || h < 0)
		return false;
	if (!bounds.rect(matrix, x, y, w, h))
		return false;
	if (w == 0 || h == 0 || surface is null)
		return true;
	// Mermaid creates one HTML div with explicit nowrap/break-spaces and
	// line-height. Respect those authored label constraints while keeping
	// arbitrary layout outside this restricted foreignObject subset.
	bool nowrap;
	double lineHeight = s.fontSize * 1.5;
	for (NodeId element = doc.node(id).firstChild; element; element = doc.node(element).nextSibling) {
		if (doc.node(element).kind != NodeKind.element)
			continue;
		Style computed;
		if (!resolveStyle(doc, element, author, local, s, computed, report, cache))
			return false;
		if (maskOnly)
			blacken(computed);
		s = computed;
		CascadedStyle declarations;
		scope (exit)
			declarations.dispose();
		CssDiagnostic issue;
		if (!cascade(doc, element, local, declarations, issue)) {
			report.css = issue;
			report.error = SvgError.css;
			report.errorNode = element;
			return false;
		}
		const(char)[] value;
		if (declarations.get("white-space", value))
			nowrap = trimmed(value) == "nowrap";
		if (declarations.get("line-height", value)) {
			value = trimmed(value);
			double n;
			if (scalar(value, n) && n > 0)
				lineHeight = value.length >= 2 && value[$ - 2 .. $] == "px" ? n : n * s.fontSize;
		}
		break;
	}
	if (!(lineHeight >= 1 && lineHeight <= 2048))
		lineHeight = s.fontSize * 1.5;
	auto buffer = cast(char*) malloc(65536);
	if (buffer is null)
		return false;
	scope (exit)
		free(buffer);
	size_t used;
	bool pending;
	for (NodeId at = doc.node(id).firstChild; at; at = doc.nextInTree(at)) {
		// nextInTree can leave this subtree; check ancestry first.
		auto n = doc.node(at);
		NodeId owner = n.parent;
		while (owner && owner != id)
			owner = doc.node(owner).parent;
		if (owner != id)
			break;
		if (n.kind == NodeKind.element && asciiEqual(doc.name(at), "br")) {
			if (used == 65536)
				return false;
			buffer[used++] = '\n';
			pending = false;
		}
		if (n.kind != NodeKind.text)
			continue;
		bool metadata;
		for (NodeId parent = n.parent; parent && parent != id; parent = doc.node(parent).parent) {
			auto tag = doc.name(parent);
			if (asciiEqual(tag, "script") || asciiEqual(tag, "style") || asciiEqual(tag, "title")) {
				metadata = true;
				break;
			}
		}
		if (metadata)
			continue;
		foreach (ch; doc.text(at)) {
			if (whitespace(ch)) {
				pending = true;
				continue;
			}
			if (pending && used && buffer[used - 1] != '\n') {
				if (used == 65536)
					return false;
				buffer[used++] = ' ';
			}
			pending = false;
			if (used == 65536)
				return false;
			buffer[used++] = ch;
		}
	}
	auto all = buffer[0 .. used];
	if (!font.setSize(cast(uint)(s.fontSize + 0.5)))
		return false;
	s.anchor = TextAnchor.middle;
	s.baseline = Baseline.alphabetic;
	s.fill = s.currentColor;
	double baseline = y + (lineHeight - s.fontSize) / 2 + s.fontSize * 0.82;
	size_t offset;
	while (offset < all.length && baseline <= y + h) {
		size_t lineEnd = offset, lastBreak = offset, index = offset;
		double width = 0;
		while (index < all.length && all[index] != '\n') {
			auto remaining = cast(const(char)[]) all[index .. $];
			const before = remaining.length;
			dchar cp;
			if (!nextScalar(remaining, cp))
				return false;
			GlyphMetrics g;
			if (!glyphMetrics(font, cp, g))
				return false;
			const step = before - remaining.length;
			auto nextWidth = width + g.advance64 / 64.0;
			// Font advances are hinted to integer pixels while browser
			// metrics can be fractional; allow one-pixel rounding tolerance.
			if (!nowrap && index > offset && nextWidth > w + max(1.0, w * 0.03)) {
				if (cp == ' ') {
					lineEnd = index;
					break;
				} // preserve an unbroken word
				if (lastBreak > offset) {
					lineEnd = lastBreak;
					break;
				}
			}
			width = nextWidth;
			if (cp == ' ')
				lastBreak = index;
			index += step;
			lineEnd = index;
		}
		if (lineEnd == offset && all[offset] == '\n')
			++offset;
		else {
			double advance;
			if (!outputRun(font, surface, matrix, bounds, s,
					all[offset .. lineEnd], x + w / 2, baseline, clip, report, advance))
				return false;
			offset = lineEnd;
			while (offset < all.length && (all[offset] == ' ' || all[offset] == '\n'))
				++offset;
		}
		baseline += lineHeight;
	}
	if (offset < all.length)
		unsupported(report, id, "foreignObject text overflow", false, true);
	// The restricted renderer cannot implement arbitrary foreignObject flow.
	unsupported(report, id, "foreignObject HTML layout");
	return true;
}
