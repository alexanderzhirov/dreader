/// Zoom and pan of an inspected object. The percent is relative to the
/// object's natural size (100% shows diagram text at reading size, raster
/// objects pixel for pixel); "fit" follows the available screen area.
module ui.reading.zoom;

import std.algorithm.comparison : min, max, clamp;
import std.algorithm.searching : find;
import std.range : retro;
import std.math : isFinite;

/// The quick buttons under an object.
immutable uint[5] zoomPresets = [10, 25, 50, 75, 100];
/// "Меньше"/"Больше" walk these steps (presets included).
private immutable uint[16] zoomSteps = [
	5, 10, 15, 20, 25, 33, 50, 67, 75, 100, 125, 150, 200, 250, 300, 400
];
enum uint maxZoom = 400;

struct ZoomState {
	bool fitted = true;
	uint percent = 100; // meaningful when not fitted
	double centerX = 0.5, centerY = 0.5; // fractions of the object

	/// Percent at which a natural `width`×`height` object fits the area.
	static double fitPercent(double width, double height, int areaW, int areaH) pure nothrow @nogc
	{
		if (!(width > 0) || !(height > 0) || areaW <= 0 || areaH <= 0)
			return 100;
		return 100 * min(areaW / width, areaH / height);
	}

	double effective(double fit) const pure nothrow @nogc
	{
		return fitted ? fit : percent;
	}

	void fit() pure nothrow @nogc
	{
		fitted = true;
		centerX = centerY = 0.5;
	}

	void set(uint value) pure nothrow @nogc
	{
		fitted = false;
		percent = clamp(value, 1u, maxZoom);
	}

	/// Next larger step; the fit level is a stop on the way.
	void zoomIn(double fit) pure nothrow @nogc
	{
		const current = effective(fit);
		auto next = zoomSteps[].find!(s => s > current + 0.5);
		if (next.length && !fitted && fit > current + 0.5 && fit < next[0]) {
			this.fit();
			return;
		}
		if (next.length)
			set(next[0]);
		else if (current < maxZoom)
			set(maxZoom);
	}

	/// Next smaller step; never below the fit level of a large object
	/// once it is smaller than the smallest step.
	void zoomOut(double fit) pure nothrow @nogc
	{
		const current = effective(fit);
		auto previous = zoomSteps[].retro.find!(s => s < current - 0.5);
		if (!fitted && fit < current - 0.5 && (!previous.length || fit > previous.front)) {
			this.fit();
			return;
		}
		if (previous.length)
			set(previous.front);
	}

	/// Keeps the view inside a `scaledW`×`scaledH` object; an axis that
	/// fits the area is centered.
	void clampTo(double scaledW, double scaledH, int areaW, int areaH) pure nothrow @nogc
	{
		static double axis(double center, double size, int area) pure nothrow @nogc
		{
			if (!(size > area) || area <= 0)
				return 0.5;
			const half = area / 2.0 / size;
			return clamp(isFinite(center) ? center : 0.5, half, 1 - half);
		}

		centerX = axis(centerX, scaledW, areaW);
		centerY = axis(centerY, scaledH, areaH);
	}

	/// Moves the content with the finger: a positive `dx` reveals what lies
	/// to the left.
	void pan(double dx, double dy, double scaledW, double scaledH, int areaW, int areaH) pure nothrow @nogc
	{
		if (scaledW > 0)
			centerX -= dx / scaledW;
		if (scaledH > 0)
			centerY -= dy / scaledH;
		clampTo(scaledW, scaledH, areaW, areaH);
	}
}

unittest {
	ZoomState z;
	const fit = ZoomState.fitPercent(4000, 1000, 1000, 1000); // 25%
	assert(fit == 25 && z.effective(fit) == 25);
	z.zoomIn(fit);
	assert(!z.fitted && z.percent == 33);
	z.zoomOut(fit);
	assert(z.percent == 25 && !z.fitted);
	z.zoomOut(fit);
	assert(z.percent == 20); // a step below fit is still allowed
	z.zoomIn(fit);
	assert(z.percent == 25);
	z.set(50);
	z.zoomOut(fit); // 33 is above fit 25
	assert(z.percent == 33);
	z.zoomOut(ZoomState.fitPercent(4000, 1000, 1200, 1000)); // fit 30 lies in (25, 33)
	assert(z.fitted);
	z.set(400);
	z.zoomIn(fit);
	assert(z.percent == 400);
	z.set(5);
	z.zoomOut(fit);
	assert(z.percent == 5);

	// Center clamping: a 2000 px wide object in a 1000 px area.
	z.centerX = 0;
	z.clampTo(2000, 500, 1000, 1000);
	assert(z.centerX == 0.25 && z.centerY == 0.5);
	z.pan(-500, 0, 2000, 500, 1000, 1000); // finger left: move right
	assert(z.centerX == 0.5);
	z.pan(-5000, 0, 2000, 500, 1000, 1000);
	assert(z.centerX == 0.75);
}
