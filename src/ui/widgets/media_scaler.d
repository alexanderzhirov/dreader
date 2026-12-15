/// Pixel-exact CPU scaling for full-size media previews. The nearest-neighbor
/// mapping is separable: calculate columns once, then select whole source rows.
/// No full-resolution scaled buffer, GC allocation or borrowed-pixel cache.
module ui.widgets.media_scaler;

import pbengine.surface : GraySurface, maxSurfaceDimension;
import ui.widgets.geometry : Rect;
import std.algorithm.comparison : min, max;
import std.math : isFinite, floor;

/// Placement of a `width`×`height` scaled image in `viewport`: centered
/// when it fits, otherwise positioned so the fractional `center` of the
/// image is in the middle of the viewport, clamped to the image edges.
Rect placeScaled(Rect viewport, int width, int height, double centerX, double centerY) pure nothrow @nogc
{
	static int axis(int view, int size, double center) pure nothrow @nogc
	{
		if (size <= view)
			return (view - size) / 2;
		const c = isFinite(center) ? max(0.0, min(1.0, center)) : 0.5;
		const wanted = cast(long) floor(view / 2.0 - c * size + 0.5);
		return cast(int) max(cast(long)(view - size), min(0L, wanted));
	}

	return Rect(viewport.x + axis(viewport.w, width, centerX),
			viewport.y + axis(viewport.h, height, centerY), width, height);
}

/// Draws `from` scaled by `scale` (screen pixels per source pixel) at
/// `centerX`/`centerY` (fractions of the image) inside `viewport`.
void paintScaledMedia(ref GraySurface destination, Rect viewport,
		const(GraySurface)* from, double scale, double centerX, double centerY) nothrow
{
	if (!destination.valid || from is null || !from.valid || viewport.empty
			|| !from.width || !from.height || !isFinite(scale) || scale <= 0)
		return;
	const width = cast(int) max(1.0, min(1.0e6, from.width * scale + 0.5));
	const height = cast(int) max(1.0, min(1.0e6, from.height * scale + 0.5));
	const target = placeScaled(viewport, width, height, centerX, centerY);
	const screen = Rect(0, 0, cast(int) destination.width, cast(int) destination.height);
	const visible = target.intersect(viewport).intersect(screen);
	if (visible.empty)
		return;

	sampleRows(destination, *from, target, visible);
}

private void sampleRows(ref GraySurface destination, ref const GraySurface from,
		Rect target, Rect visible) nothrow @nogc
{
	const width = target.w, height = target.h;
	auto output = destination.pixels;
	const source = from.pixels;
	const identityX = cast(uint) width == from.width;
	const first = cast(size_t)(visible.x - target.x);
	const count = cast(size_t) visible.w;
	// A valid surface has at most 4096 columns. A ushort can hold every
	// source sample index and keeps scratch storage bounded (8 KiB).
	ushort[maxSurfaceDimension] columns = void;
	if (!identityX)
		foreach (i; 0 .. count)
			columns[i] = cast(ushort) min(from.width - 1,
					cast(uint)(cast(long)(first + i) * from.width / width));

	uint previousY = uint.max;
	size_t previousRow;
	foreach (y; visible.y .. visible.y + visible.h) {
		const sy = min(from.height - 1, cast(uint)(cast(long)(y - target.y) * from.height / height));
		const offset = cast(size_t) y * destination.width + visible.x;
		auto row = output[offset .. offset + count];
		if (sy == previousY) {
			// Magnification repeats source rows. Reuse the already sampled
			// row rather than gathering the same pixels for every output y.
			row[] = output[previousRow .. previousRow + count];
			continue;
		}
		const base = cast(size_t) sy * from.width;
		const samples = source[base .. base + from.width];
		if (identityX)
			row[] = samples[first .. first + count];
		else
			foreach (i, ref pixel; row)
				pixel = samples[columns[i]];
		previousY = sy;
		previousRow = offset;
	}
}

unittest {
	const view = Rect(10, 20, 100, 50);
	assert(placeScaled(view, 40, 30, 0.5, 0.5) == Rect(40, 30, 40, 30)); // fits: centered
	assert(placeScaled(view, 400, 50, 0, 0.5).x == 10); // left edge
	assert(placeScaled(view, 400, 50, 1, 0.5).x == 10 + 100 - 400); // right edge
	assert(placeScaled(view, 400, 50, 0.5, 0.5).x == 10 + 50 - 200); // middle
	assert(placeScaled(view, 400, 50, double.nan, 0.5).x == 10 + 50 - 200);
}
