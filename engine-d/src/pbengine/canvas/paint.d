// Shared Canvas paint sampling for native vector coverage and glyph masks.
module pbengine.canvas.paint;

import pbengine.canvas.state : Paint;
import pbengine.canvas.gradient : GradientSampler;
import pbengine.vector : Path, Point, Matrix, FillRule, fillPath;
import pbengine.surface : GraySurface;
import core.stdc.math : floor, ceil;
import std.algorithm.comparison : min, max;

package struct PaintSampler {
	Paint paint;
	GradientSampler gradient;
	double opacity = 1;
nothrow @nogc:
	bool initialize(Paint p, Matrix matrix, double globalAlpha)
	{
		paint = p;
		opacity = globalAlpha;
		return p.gradient is null || gradient.initialize(p.gradient, matrix);
	}

	void sample(Point screen, out ubyte shade, out ubyte alpha) const
	{
		if (paint.gradient is null) {
			shade = paint.shade;
			alpha = paint.alpha;
		} else
			gradient.sample(screen, shade, alpha);
		alpha = cast(ubyte)(alpha * opacity + 0.5);
	}
}

package bool paintPath(ref GraySurface target, const ref Path path, Paint paint,
		Matrix matrix, double opacity, FillRule rule, const(ubyte)[] clip) nothrow @nogc
{
	if (paint.gradient is null)
		return fillPath(target, path, paint.shade,
				cast(ubyte)(paint.alpha * opacity + 0.5), rule, clip);
	if (!path.points.length)
		return true;
	PaintSampler sampler;
	if (!sampler.initialize(paint, matrix, opacity))
		return false;
	GraySurface coverage;
	if (!coverage.create(target.width, target.height))
		return false;
	coverage.clear(0);
	if (!fillPath(coverage, path, 255, 255, rule, clip))
		return false;
	double left = path.points[0].x, right = left, top = path.points[0].y, bottom = top;
	foreach (p; path.points[1 .. $]) {
		left = min(left, p.x);
		right = max(right, p.x);
		top = min(top, p.y);
		bottom = max(bottom, p.y);
	}
	left = max(0.0, floor(left));
	top = max(0.0, floor(top));
	right = min(cast(double) target.width, ceil(right));
	bottom = min(cast(double) target.height, ceil(bottom));
	if (left >= right || top >= bottom)
		return true;
	auto mask = coverage.pixels;
	auto pixels = target.pixels;
	foreach (y; cast(uint) top .. cast(uint) bottom)
		foreach (x; cast(uint) left .. cast(uint) right) {
			const i = cast(size_t) y * target.width + x;
			if (!mask[i])
				continue;
			ubyte shade, alpha;
			sampler.sample(Point(x + 0.5, y + 0.5), shade, alpha);
			const a = (cast(uint) alpha * mask[i] + 127) / 255;
			if (a)
				pixels[i] = cast(ubyte)((shade * a + pixels[i] * (255 - a) + 127) / 255);
		}
	return true;
}
