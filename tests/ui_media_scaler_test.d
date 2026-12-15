/// Pixel-exact differential test and reproducible foreground scaler timing.
/// Reference is a straightforward per-pixel division implementation with
/// its own placement arithmetic (absolute scale, fractional view center).
module ui_media_scaler_test;

import ui.widgets.media_scaler : paintScaledMedia;
import ui.widgets.geometry : Rect, ScreenGeometry;
import ui.views.media : mediaViewport;
import pbengine.surface : GraySurface;
import std.algorithm.comparison : min, max, clamp;
import std.math : floor, isFinite;
import std.datetime.stopwatch : StopWatch, AutoStart;
import std.stdio : writeln, writefln;

private struct ViewportCase {
	Rect area;
	double scale = 1;
	double cx = 0.5, cy = 0.5;
}

// Keep the deliberately straightforward algorithm here, not in the
// production UI or as an alternate runtime path.
private void reference(ref GraySurface output, ref const GraySurface from, ViewportCase c)
{
	const viewport = c.area;
	if (viewport.empty || !(c.scale > 0))
		return;
	const width = cast(int) max(1.0, min(1.0e6, from.width * c.scale + 0.5));
	const height = cast(int) max(1.0, min(1.0e6, from.height * c.scale + 0.5));
	int place(int view, int size, double center)
	{
		if (size <= view)
			return (view - size) / 2;
		const f = isFinite(center) ? clamp(center, 0.0, 1.0) : 0.5;
		const wanted = cast(long) floor(view / 2.0 - f * size + 0.5);
		return cast(int) clamp(wanted, cast(long)(view - size), 0L);
	}

	const target = Rect(viewport.x + place(viewport.w, width, c.cx),
			viewport.y + place(viewport.h, height, c.cy), width, height);
	const visible = target.intersect(viewport).intersect(Rect(0, 0,
			cast(int) output.width, cast(int) output.height));
	auto pixels = output.pixels;
	const source = from.pixels;
	foreach (y; visible.y .. visible.bottom) {
		const sy = min(from.height - 1, cast(uint)(cast(long)(y - target.y) * from.height / height));
		foreach (x; visible.x .. visible.right) {
			const sx = min(from.width - 1, cast(uint)(cast(long)(x - target.x) * from.width / width));
			pixels[cast(size_t) y * output.width + x] = source[cast(size_t) sy * from.width + sx];
		}
	}
}

private void pattern(ref GraySurface surface)
{
	uint state = 0x6b24156a;
	foreach (ref shade; surface.pixels) {
		state = state * 1664525 + 1013904223;
		shade = cast(ubyte)(state >> 24);
	}
}

private size_t check(uint width, uint height, uint sw, uint sh, ViewportCase[] cases)
{
	GraySurface source, expected, actual;
	assert(source.create(sw, sh) && expected.create(width, height) && actual.create(width, height));
	pattern(source);
	const original = source.pixels.dup;
	foreach (c; cases) {
		// Nonwhite background catches misplaced writes outside the visible
		// rectangle or incorrect centering after zoom/pan/rotation.
		expected.clear(127);
		actual.clear(127);
		reference(expected, source, c);
		paintScaledMedia(actual, c.area, &source, c.scale, c.cx, c.cy);
		assert(actual.pixels == expected.pixels, "scaled preview must remain pixel-exact");
	}
	assert(original == source.pixels, "borrowed media must remain immutable");
	return cases.length;
}

int main()
{
	size_t count;
	const portrait = mediaViewport(ScreenGeometry(1404, 1872));
	const landscape = mediaViewport(ScreenGeometry(1872, 1404));
	count += check(1404, 1872, 2048, 2048, [
		ViewportCase(portrait, 0.25), ViewportCase(portrait, 0.6),
		ViewportCase(portrait, 1), ViewportCase(portrait, 1.37, 0.2, 0.8),
		ViewportCase(portrait, 4, 0, 1), ViewportCase(portrait, 4, 1, 0),
		ViewportCase(portrait, 0.6, 1, 1), ViewportCase(portrait, 5, 0.43,
				0.61), ViewportCase(portrait, 2, double.nan, -3)
	]);
	count += check(1872, 1404, 1800, 2800, [
		ViewportCase(landscape, 0.5), ViewportCase(landscape, 1.75, 0.1, 0.95),
		ViewportCase(landscape, 3, 1, 0)
	]);
	count += check(702, 936, 317, 89, [
		ViewportCase(Rect(-15, -8, 300, 333), 1),
		ViewportCase(Rect(25, 65, 703, 990), 4, 0, 1),
		ViewportCase(Rect(702, 0, 40, 50), 1), ViewportCase(Rect(4, 4, 0, 40),
				1), ViewportCase(Rect(40, 40, 317, 89), 1)
	]); // identity copy
	count += check(702, 936, 1, 1, [
		ViewportCase(Rect(3, 3, 15, 15), 0.001),
		ViewportCase(Rect(0, 0, 702, 936), 100)
	]);
	count += check(702, 936, 4096, 1, [
		ViewportCase(Rect(48, 54, 604, 800), 4, 0, 1)
	]);
	count += check(702, 936, 1, 4096, [
		ViewportCase(Rect(48, 54, 604, 800), 4, 1, 0)
	]);
	count += check(4096, 8, 4096, 8, [
		ViewportCase(Rect(0, 0, 4096, 8), 1),
		ViewportCase(Rect(0, 0, 4096, 8), 1.25, 0, 0)
	]);

	// Benchmark the dominant 1404x1872 viewport with a 2048-square source:
	// fit, repeated fit, scale and pan.
	GraySurface source, expected, actual;
	assert(source.create(2048, 2048) && expected.create(1404, 1872) && actual.create(1404, 1872));
	pattern(source);
	const fit = min(cast(double) portrait.w / 2048, cast(double) portrait.h / 2048);
	ViewportCase[] sequence = [
		ViewportCase(portrait, fit), ViewportCase(portrait, fit),
		ViewportCase(portrait, fit * 1.25),
		ViewportCase(portrait, fit * 2, 0.4, 0.6),
		ViewportCase(portrait, fit * 4, 0.6, 0.4),
		ViewportCase(portrait, fit * 4, 0.7, 0.3)
	];
	auto sw = StopWatch(AutoStart.yes);
	foreach (c; sequence) {
		expected.clear();
		reference(expected, source, c);
	}
	const oldUs = sw.peek.total!"usecs";
	sw.reset();
	sw.start();
	foreach (c; sequence) {
		actual.clear();
		paintScaledMedia(actual, c.area, &source, c.scale, c.cx, c.cy);
	}
	const newUs = sw.peek.total!"usecs";
	assert(actual.pixels == expected.pixels);
	writefln("UI_MEDIA_SCALER_PASS exact_cases=%d frames=%d baseline_us=%d optimized_us=%d speedup=%.2f",
			count, sequence.length, oldUs, newUs, cast(double) oldUs / max(1L, newUs));
	return 0;
}
