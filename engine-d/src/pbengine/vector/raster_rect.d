// Separable coverage for a simple axis-aligned rectangular contour.
// Same horizontal fractional coverage and four vertical subrows as the
// general scan converter, without per-pixel double rows or edge sorting.
module pbengine.vector.raster_rect;

import pbengine.surface : GraySurface;
import pbengine.vector.path : Path;
import core.stdc.math : floor, ceil;
import std.algorithm.comparison : min, max;

package enum uint rasterSubRows = 4;

private bool bounds(const ref Path path, out double left, out double top,
		out double right, out double bottom) nothrow @nogc
{
	if (path.contours.length != 1)
		return false;
	const c = path.contours[0];
	if (c.first != 0 || c.count != 4 || path.points.length != 4)
		return false;
	const p = path.points;
	// Accept either corner order, including mirrored transforms. The same
	// orientation-independent result applies to nonzero and even-odd fill.
	if (!((p[0].x == p[1].x && p[1].y == p[2].y && p[2].x == p[3].x && p[3].y == p[0].y)
			|| (p[0].y == p[1].y && p[1].x == p[2].x && p[2].y == p[3].y && p[3].x == p[0].x)))
		return false;
	left = min(p[0].x, p[2].x);
	right = max(p[0].x, p[2].x);
	top = min(p[0].y, p[2].y);
	bottom = max(p[0].y, p[2].y);
	return true;
}

private uint opacityFor(double horizontal, uint subrows, ubyte alpha) nothrow @nogc
{
	// Do the same additions in the same order as the scan converter.
	// This preserves rounding at the fractional edge, including halfway
	// cases that cannot be replaced by a single rounded area calculation.
	double total = 0;
	foreach (i; 0 .. subrows)
		total += horizontal;
	return cast(uint)(min(1.0, total / rasterSubRows) * alpha + 0.5);
}

private void blendRun(ubyte[] pixels, const(ubyte)[] clip, uint opacity, ubyte shade) nothrow @nogc
{
	if (!opacity || !pixels.length)
		return;
	if (clip.length) {
		foreach (i, ref pixel; pixels) {
			const a = (opacity * clip[i] + 127) / 255;
			pixel = cast(ubyte)((shade * a + pixel * (255 - a) + 127) / 255);
		}
	} else if (opacity == 255)
		pixels[] = shade;
	else {
		// Constant only across the interior span of one scanline.
		const foreground = shade * opacity + 127;
		const inverse = 255 - opacity;
		foreach (ref pixel; pixels)
			pixel = cast(ubyte)((foreground + pixel * inverse) / 255);
	}
}

/// Return false only when the path is not a simple rectangle. All argument
/// validation is performed by the caller. A handled fully offscreen or
/// degenerate rectangle is a successful draw with unchanged pixels.
package bool fillAxisRect(ref GraySurface target, const ref Path path, ubyte shade,
		ubyte alpha, const(ubyte)[] clip) nothrow @nogc
{
	double left, top, right, bottom;
	if (!bounds(path, left, top, right, bottom))
		return false;
	// Canvas to surface: exact for every coordinate at or past the origin;
	// anything before it is clamped away below.
	left -= target.originX;
	right -= target.originX;
	top -= target.originY;
	bottom -= target.originY;
	left = max(0.0, left);
	right = min(cast(double) target.width, right);
	top = max(0.0, top);
	bottom = min(cast(double) target.height, bottom);
	if (left >= right || top >= bottom)
		return true;
	const x0 = cast(size_t) floor(left), x1 = cast(size_t) ceil(right);
	const whole0 = cast(size_t) ceil(left), whole1 = cast(size_t) floor(right);
	const y0 = cast(uint) floor(top), y1 = cast(uint) ceil(bottom);
	auto pixels = target.pixels();
	const leftCoverage = min(right, cast(double)(x0 + 1)) - left;
	const rightCoverage = right - max(left, cast(double)(x1 - 1));
	// Coverage depends on the count of covered vertical subrows, not the row
	// number. Precompute the five possibilities for each horizontal span.
	uint[rasterSubRows + 1] middleOpacity, leftOpacity, rightOpacity;
	foreach (i; 1 .. rasterSubRows + 1) {
		middleOpacity[i] = opacityFor(1, i, alpha);
		leftOpacity[i] = opacityFor(leftCoverage, i, alpha);
		rightOpacity[i] = opacityFor(rightCoverage, i, alpha);
	}
	foreach (y; y0 .. y1) {
		uint subrows = rasterSubRows;
		if (y < top || y + 1 > bottom) {
			subrows = 0;
			foreach (sample; 0 .. rasterSubRows) {
				const scanY = y + (sample + 0.5) / rasterSubRows;
				if (scanY >= top && scanY < bottom)
					++subrows;
			}
		}
		if (!subrows)
			continue;
		const row = cast(size_t) y * target.width;
		if (x1 == x0 + 1) {
			blendRun(pixels[row + x0 .. row + x1], clip.length
					? clip[row + x0 .. row + x1] : null, leftOpacity[subrows], shade);
			continue;
		}
		if (x0 < whole0)
			blendRun(pixels[row + x0 .. row + whole0], clip.length
					? clip[row + x0 .. row + whole0] : null, leftOpacity[subrows], shade);
		if (whole0 < whole1)
			blendRun(pixels[row + whole0 .. row + whole1], clip.length
					? clip[row + whole0 .. row + whole1] : null, middleOpacity[subrows], shade);
		if (whole1 < x1)
			blendRun(pixels[row + whole1 .. row + x1], clip.length
					? clip[row + whole1 .. row + x1] : null, rightOpacity[subrows], shade);
	}
	return true;
}
