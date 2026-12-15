/// Local mathematical glyph faces. Fonts are loaded on demand for math only.
module pbengine.mathml.fonts;
import pbengine.font : Font, GlyphView, FontMetrics, Utf8Range;
import pbengine.surface : GraySurface;
import std.algorithm.comparison : min, max;
import core.stdc.stdio : snprintf;
import core.stdc.math : floor, ceil;

enum MathFace : ubyte {
	normal,
	italic,
	ams,
	large1,
	large2,
	large3,
	large4,
	bold,
	boldItalic,
	script,
	fraktur,
	sans,
	mono
}

struct MathFonts {
	private Font[13] faces;
	@disable this(this);
nothrow @nogc:
	bool open(const(char)* directory, const(char)* monoPath = null)
	{
		if (directory is null)
			return false;
		foreach (i, name; [
			"KaTeX_Main-Regular.ttf", "KaTeX_Math-Italic.ttf",
			"KaTeX_AMS-Regular.ttf", "KaTeX_Size1-Regular.ttf",
			"KaTeX_Size2-Regular.ttf", "KaTeX_Size3-Regular.ttf",
			"KaTeX_Size4-Regular.ttf", "KaTeX_Main-Bold.ttf",
			"KaTeX_Math-BoldItalic.ttf", "KaTeX_Caligraphic-Regular.ttf",
			"KaTeX_Fraktur-Regular.ttf", "KaTeX_SansSerif-Regular.ttf"
		]) {
			char[4096] path;
			const n = snprintf(path.ptr, path.length, "%s/%s", directory, name.ptr);
			if (n < 0 || n >= path.length || !faces[i].open(path.ptr, 40))
				return false;
		}
		faces[cast(uint) MathFace.mono].close();
		return monoPath is null || faces[cast(uint) MathFace.mono].open(monoPath, 40);
	}

	package bool available(MathFace face) const
	{
		return faces[cast(uint) face].pixelSize != 0;
	}

	package Font* choose(MathFace face, dchar cp, uint size, bool exact = false)
	{
		if (exact || face >= MathFace.bold) {
			auto f = &faces[cast(uint) face];
			return f.hasGlyph(cp) && f.setSize(size) ? f : null;
		}
		foreach (i; [cast(uint) face, 0u, 2u, 1u]) {
			auto f = &faces[i];
			if (f.hasGlyph(cp) && f.setSize(size))
				return f;
		}
		return null;
	}

	package bool metrics(uint size, out FontMetrics result)
	{
		auto f = choose(MathFace.normal, 'x', size, true);
		return f !is null && f.metrics(result);
	}
}

package struct TokenMetrics {
	double width = 0, above = 0, below = 0;
	double inkLeft = 0, inkRight = 0;
	bool hasInk;
}
// Stretch a real font bitmap along its required axis. Keep the native
// advance/bearings and use bounded interpolation for fractional coverage.
private bool scaledMask(ref GraySurface surface, const ref GlyphView g, double left,
		double top, double sx, double sy) nothrow @nogc
{
	if (g.pixelMode != 2 || g.numGrays != 256 || g.buffer is null || !g.pitch
			|| g.pitch == int.min || !(sx > 0 && sy > 0) || sx > 4096 || sy > 4096)
		return false;
	const stride = cast(uint)(g.pitch < 0 ? -g.pitch : g.pitch);
	if (stride < g.width)
		return false;
	const x0 = cast(int) max(0.0, min(cast(double) surface.width, floor(left)));
	const y0 = cast(int) max(0.0, min(cast(double) surface.height, floor(top)));
	const x1 = cast(int) max(0.0, min(cast(double) surface.width, ceil(left + g.width * sx)));
	const y1 = cast(int) max(0.0, min(cast(double) surface.height, ceil(top + g.rows * sy)));
	if (x1 <= x0 || y1 <= y0)
		return true;
	ubyte sample(int x, int y)
	{
		if (x < 0 || y < 0 || cast(uint) x >= g.width || cast(uint) y >= g.rows)
			return 0;
		return g.buffer[cast(size_t)(g.pitch < 0 ? g.rows - 1 - cast(uint) y : cast(uint) y)
			* stride + x];
	}

	foreach (y; y0 .. y1)
		foreach (x; x0 .. x1) {
			const u = (x + 0.5 - left) / sx - 0.5, v = (y + 0.5 - top) / sy - 0.5;
			const ix = cast(int) floor(u), iy = cast(int) floor(v);
			const fx = u - ix, fy = v - iy;
			auto alpha = (sample(ix, iy) * (1 - fx) + sample(ix + 1, iy) * fx) * (
					1 - fy) + (sample(ix, iy + 1) * (1 - fx) + sample(ix + 1, iy + 1) * fx) * fy;
			if (alpha > 0)
				surface.blend(x, y, 0, cast(ubyte)(alpha + 0.5));
		}
	return true;
}
/// HTML parser has already validated the UTF-8; use real glyph bearings.
package bool token(ref MathFonts fonts, MathFace face, const(char)[] value,
		uint size, out TokenMetrics m, GraySurface* dst = null, double x = 0,
		double baseline = 0, bool exactFace = false, double scaleX = 1, double scaleY = 1) nothrow @nogc
{
	foreach (cp; Utf8Range(value)) {
		auto f = fonts.choose(face, cp, size, exactFace);
		GlyphView g;
		if (f is null || !f.glyph(cp, g))
			return false;
		if (g.width && g.rows) {
			// Measure actual horizontally overhanging glyph masks relative
			// to their unrounded baseline advance, not just advance width.
			const left = m.width + g.left * scaleX, right = left + g.width * scaleX;
			if (!m.hasInk) {
				m.inkLeft = left;
				m.inkRight = right;
				m.hasInk = true;
			} else {
				m.inkLeft = min(m.inkLeft, left);
				m.inkRight = max(m.inkRight, right);
			}
			m.above = max(m.above, g.top * scaleY);
			m.below = max(m.below, (cast(double) g.rows - g.top) * scaleY);
			if (dst !is null) {
				if (scaleX == 1 && scaleY == 1) {
					if (g.pixelMode != 2 || g.numGrays != 256
							|| !dst.blendMask(cast(int)(x + m.width + 0.5) + g.left,
								cast(int)(baseline + 0.5) - g.top, g.width,
								g.rows, g.buffer, g.pitch))
						return false;
				} else if (!scaledMask(*dst, g, x + left, baseline - g.top * scaleY, scaleX, scaleY))
					return false;
			}
		}
		m.width += g.advance64 / 64.0 * scaleX;
	}
	return true;
}
