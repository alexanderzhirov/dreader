// Local horizontal Canvas text, real FreeType metrics and grayscale glyphs.
// Synthetic bold/oblique fallback is native (no fake font or text widths).
// Fractional CSS pixels are rasterized at the next hinted native size and
// scaled to requested size. No bidi/shaping, font discovery or network.
module pbengine.canvas.text;

import pbengine.canvas.state : CanvasState, TextAlign, TextBaseline, FontSlant;
import pbengine.canvas.paint : PaintSampler;
import pbengine.vector : Matrix, Point;
import pbengine.font : Font, GlyphView, FontMetrics;
import pbengine.surface : GraySurface;
import core.stdc.math : floor, ceil;
import std.algorithm.comparison : min, max;

struct CanvasTextMetrics {
	double width = 0;
	double actualBoundingBoxLeft = 0, actualBoundingBoxRight = 0;
	double actualBoundingBoxAscent = 0, actualBoundingBoxDescent = 0;
	double fontBoundingBoxAscent = 0, fontBoundingBoxDescent = 0;
	size_t glyphs;
}

private struct RasterFont {
	double ratio = 1, shear = 0;
	uint bold;
}

private bool prepare(ref Font font, const ref CanvasState state,
		out RasterFont raster, out FontMetrics metrics) nothrow @nogc
{
	const nativeSize = cast(uint) ceil(state.fontSize);
	if (!font.setSize(nativeSize) || !font.metrics(metrics))
		return false;
	raster.ratio = state.fontSize / nativeSize;
	// We own one face per local family; CSS requests for lighter weights
	// fall back to that face. Heavier weights thicken actual glyph masks.
	if (state.fontWeight >= 600)
		raster.bold = min(32u, max(1u,
				cast(uint) ceil(nativeSize * (state.fontWeight - 500) / 8000.0)));
	if (state.slant != FontSlant.normal)
		raster.shear = 0.20;
	return true;
}

private pure nothrow @nogc @safe bool nextChar(ref const(char)[] source, out dchar cp)
{
	if (!source.length)
		return false;
	const lead = cast(ubyte) source[0];
	if (lead < 128) {
		cp = lead;
		source = source[1 .. $];
		return true;
	}
	uint n, v, minimum;
	if (lead >= 0xC2 && lead <= 0xDF) {
		n = 2;
		v = lead & 31;
		minimum = 0x80;
	} else if (lead >= 0xE0 && lead <= 0xEF) {
		n = 3;
		v = lead & 15;
		minimum = 0x800;
	} else if (lead >= 0xF0 && lead <= 0xF4) {
		n = 4;
		v = lead & 7;
		minimum = 0x10000;
	} else
		return false;
	if (n > source.length)
		return false;
	foreach (c; source[1 .. n]) {
		const b = cast(ubyte) c;
		if ((b & 0xC0) != 0x80)
			return false;
		v = (v << 6) | (b & 63);
	}
	if (v < minimum || v > 0x10FFFF || (v >= 0xD800 && v <= 0xDFFF))
		return false;
	cp = cast(dchar) v;
	source = source[n .. $];
	return true;
}

private dchar normalized(dchar cp) pure nothrow @nogc @safe
{
	return cp == '\t' || cp == '\r' || cp == '\n' || cp == '\f' ? ' ' : cp;
}

private double advance(GlyphView glyph, RasterFont raster) pure nothrow @nogc @safe
{
	return glyph.advance64 / 64.0 + (glyph.width && glyph.rows ? raster.bold * 0.5 : 0);
}

package bool measure(ref Font font, const ref CanvasState state,
		const(char)[] source, out CanvasTextMetrics m) nothrow @nogc
{
	RasterFont raster;
	FontMetrics metrics;
	if (source.length > 1024 * 1024 || !prepare(font, state, raster, metrics))
		return false;
	m.fontBoundingBoxAscent = metrics.ascent * raster.ratio;
	m.fontBoundingBoxDescent = metrics.descent * raster.ratio;
	bool ink = false;
	double left = 0, right = 0, pen = 0;
	while (source.length) {
		dchar cp;
		GlyphView g;
		if (!nextChar(source, cp) || !font.glyph(normalized(cp), g)
				|| g.advance64 < 0 || g.width > 4096 || g.rows > 4096)
			return false;
		if (g.width && g.rows) {
			const top = -cast(double) g.top, bottom = top + g.rows;
			const lo = (pen + g.left - raster.shear * bottom) * raster.ratio;
			const hi = (pen + g.left + g.width + raster.bold - raster.shear * top) * raster.ratio;
			left = ink ? min(left, lo) : lo;
			right = ink ? max(right, hi) : hi;
			const above = -top * raster.ratio, below = bottom * raster.ratio;
			m.actualBoundingBoxAscent = ink ? max(m.actualBoundingBoxAscent, above) : above;
			m.actualBoundingBoxDescent = ink ? max(m.actualBoundingBoxDescent, below) : below;
			ink = true;
		}
		pen += advance(g, raster);
		if (++m.glyphs > 100_000 || pen * raster.ratio > 16_000_000)
			return false;
	}
	m.width = pen * raster.ratio;
	m.actualBoundingBoxLeft = -left;
	m.actualBoundingBoxRight = right;
	return true;
}

private ubyte glyphCoverage(GlyphView glyph, uint stride, uint bold, int x, int y) pure nothrow @nogc
{
	if (y < 0 || cast(uint) y >= glyph.rows || x < 0 || cast(uint) x >= glyph.width + bold)
		return 0;
	const row = glyph.pitch < 0 ? glyph.rows - 1 - cast(uint) y : cast(uint) y;
	auto source = glyph.buffer + cast(size_t) row * stride;
	ubyte alpha = 0;
	// Synthetic emboldening is horizontal dilation of the actual coverage
	// mask, matching the measured extra extents/advance.
	const first = max(0, x - cast(int) bold), last = min(x, cast(int) glyph.width - 1);
	for (int i = first; i <= last; ++i)
		alpha = max(alpha, source[i]);
	return alpha;
}

private bool paintGlyph(ref GraySurface surface, Matrix tx, Matrix inverse, Point origin,
		GlyphView glyph, RasterFont raster, const ref PaintSampler sampler, const(ubyte)[] clip) nothrow @nogc
{
	if (!glyph.width || !glyph.rows)
		return true;
	if (glyph.pixelMode != 2 || glyph.numGrays != 256 || glyph.buffer is null
			|| glyph.pitch == int.min || glyph.width > 4096 || glyph.rows > 4096)
		return false;
	const stride = cast(uint)(glyph.pitch < 0 ? -glyph.pitch : glyph.pitch);
	if (stride < glyph.width)
		return false;
	const gWidth = glyph.width + raster.bold;
	const p0 = tx.apply(origin), p1 = tx.apply(origin + Point(gWidth, 0)),
		p2 = tx.apply(origin + Point(gWidth, glyph.rows)),
		p3 = tx.apply(origin + Point(0, glyph.rows));
	if (!p0.valid || !p1.valid || !p2.valid || !p3.valid)
		return false;
	const x0 = max(0.0, floor(min(min(p0.x, p1.x), min(p2.x, p3.x))));
	const y0 = max(0.0, floor(min(min(p0.y, p1.y), min(p2.y, p3.y))));
	const x1 = min(cast(double) surface.width, ceil(max(max(p0.x, p1.x), max(p2.x, p3.x))));
	const y1 = min(cast(double) surface.height, ceil(max(max(p0.y, p1.y), max(p2.y, p3.y))));
	if (x0 >= x1 || y0 >= y1)
		return true;
	foreach (y; cast(uint) y0 .. cast(uint) y1)
		foreach (x; cast(uint) x0 .. cast(uint) x1) {
			const screen = Point(x + 0.5, y + 0.5);
			const point = inverse.apply(screen) - origin;
			if (point.x < 0 || point.y < 0 || point.x >= gWidth || point.y >= glyph.rows)
				continue;
			const coverage = glyphCoverage(glyph, stride, raster.bold,
					cast(int) point.x, cast(int) point.y);
			if (!coverage)
				continue;
			ubyte shade, alpha;
			sampler.sample(screen, shade, alpha);
			uint opacity = (cast(uint) coverage * alpha + 127) / 255;
			if (clip.length)
				opacity = (opacity * clip[cast(size_t) y * surface.width + x] + 127) / 255;
			if (opacity)
				surface.blend(cast(int) x, cast(int) y, shade, cast(ubyte) opacity);
		}
	return true;
}

package bool paintText(ref GraySurface surface, ref Font font, ref CanvasState state,
		const(char)[] source, Point anchor, double maxWidth) nothrow @nogc
{
	CanvasTextMetrics m;
	if (!measure(font, state, source, m))
		return false;
	RasterFont raster;
	FontMetrics fm;
	if (!prepare(font, state, raster, fm))
		return false;
	const shrink = m.width > maxWidth ? maxWidth / m.width : 1.0;
	if (shrink <= 0)
		return true;
	double x = anchor.x, y = anchor.y;
	if (state.alignment == TextAlign.center)
		x -= m.width * shrink / 2;
	else if (state.alignment == TextAlign.right || state.alignment == TextAlign.end)
		x -= m.width * shrink;
	if (state.baseline == TextBaseline.top)
		y += m.fontBoundingBoxAscent;
	else if (state.baseline == TextBaseline.middle)
		y += (m.fontBoundingBoxAscent - m.fontBoundingBoxDescent) / 2;
	else if (state.baseline == TextBaseline.bottom)
		y -= m.fontBoundingBoxDescent;
	const tx = state.matrix.multiply(Matrix.translation(x, y))
		.multiply(Matrix.scaling(shrink * raster.ratio, raster.ratio)).multiply(
			Matrix(1, 0, -raster.shear, 1, 0, 0));
	if (!tx.valid)
		return false;
	Matrix inverse;
	if (!tx.inverse(inverse))
		return tx.a * tx.d - tx.b * tx.c == 0;
	double pen = 0;
	auto clip = state.coverage;
	PaintSampler sampler;
	if (!sampler.initialize(state.fill, state.matrix, state.opacity))
		return false;
	while (source.length) {
		dchar cp;
		GlyphView g;
		if (!nextChar(source, cp) || !font.glyph(normalized(cp), g))
			return false;
		if (!paintGlyph(surface, tx, inverse, Point(pen + g.left,
				-cast(double) g.top), g, raster, sampler, clip))
			return false;
		pen += advance(g, raster);
	}
	return true;
}
