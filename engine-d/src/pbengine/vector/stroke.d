// Build one nonzero union outline for a stroked flattened path.
// Overlapping segments/joins are painted once, including translucent strokes.
module pbengine.vector.stroke;

import pbengine.vector.geometry : Point, unit, length, bounded, coordinateLimit;
import pbengine.vector.path : Path;
import pbengine.vector.raster : fillPath, FillRule;
import pbengine.surface : GraySurface;
import core.stdc.math : sqrt, cos, sin, ceil, fabs;
import core.stdc.stdlib : malloc, free;
import std.algorithm.comparison : max, min;

enum LineCap : ubyte {
	butt,
	round,
	square
}

enum LineJoin : ubyte {
	miter,
	round,
	bevel
}

private enum double pi = 3.14159265358979323846;
private enum double epsilon = 1e-10;

private pure nothrow @nogc @safe bool same(Point a, Point b)
{
	return a.x == b.x && a.y == b.y;
}

private nothrow @nogc bool polygon(ref Path outline, const(Point)[] points)
{
	if (points.length < 3)
		return true;
	double area = 0;
	// Use local coordinates to avoid cancellation far from origin.
	foreach (i; 1 .. points.length - 1)
		area += (points[i] - points[0]).cross(points[i + 1] - points[0]);
	if (area == 0)
		return true;
	if (area > 0) {
		if (!outline.moveTo(points[0]))
			return false;
		foreach (p; points[1 .. $])
			if (!outline.lineTo(p))
				return false;
	} else {
		if (!outline.moveTo(points[$ - 1]))
			return false;
		foreach_reverse (p; points[0 .. $ - 1])
			if (!outline.lineTo(p))
				return false;
	}
	return outline.close();
}

private nothrow @nogc bool disk(ref Path outline, Point center, double radius)
{
	const steps = max(12u, cast(uint) ceil(2 * pi * sqrt(max(1.0, radius))));
	if (steps > 2048)
		return false; // bounded flattening
	foreach (i; 0 .. steps) {
		const angle = 2 * pi * i / steps;
		const p = center + Point(cos(angle), sin(angle)) * radius;
		if (!(i ? outline.lineTo(p) : outline.moveTo(p)))
			return false;
	}
	return outline.close();
}

private nothrow @nogc bool segment(ref Path outline, Point a, Point b, double radius)
{
	Point u;
	if (!unit(b - a, u))
		return true;
	const n = u.perpendicular() * radius;
	const Point[4] quad = [a + n, b + n, b - n, a - n];
	return polygon(outline, quad[]);
}

private nothrow @nogc bool joinAt(ref Path outline, Point a, Point p, Point b,
		double radius, LineJoin join, double miterLimit)
{
	Point u, v;
	if (!unit(p - a, u) || !unit(b - p, v))
		return true;
	const turn = u.cross(v);
	if (fabs(turn) < epsilon) {
		if (u.dot(v) < 0 && join == LineJoin.round)
			return disk(outline, p, radius);
		return true;
	}
	if (join == LineJoin.round)
		return disk(outline, p, radius);
	const side = turn > 0 ? -radius : radius;
	const x = p + u.perpendicular() * side, y = p + v.perpendicular() * side;
	if (join == LineJoin.miter) {
		const m = x + u * ((y - x).cross(v) / turn);
		if (m.valid && length(m - p) <= radius * miterLimit) {
			const Point[4] diamond = [p, x, m, y];
			return polygon(outline, diamond[]);
		}
	}
	const Point[3] bevel = [p, x, y];
	return polygon(outline, bevel[]);
}

private nothrow @nogc bool squareDot(ref Path outline, Point p, double r)
{
	const Point[4] box = [
		p + Point(-r, -r), p + Point(r, -r), p + Point(r, r), p + Point(-r, r)
	];
	return polygon(outline, box[]);
}

bool strokeOutline(const ref Path path, double width, LineCap cap, LineJoin join,
		double miterLimit, ref Path outline) nothrow @nogc
{
	if (&outline is &path || !(width > 0 && width <= coordinateLimit)
			|| cap > LineCap.square || join > LineJoin.bevel || !(miterLimit > 0
				&& miterLimit <= coordinateLimit))
		return false;
	outline.clear();
	if (!path.points.length)
		return true;
	auto scratch = cast(Point*) malloc(path.points.length * Point.sizeof);
	if (scratch is null)
		return false;
	scope (exit)
		free(scratch);
	bool success = false;
	scope (exit)
		if (!success)
			outline.clear();
	const radius = width / 2;
	foreach (c; path.contours) {
		size_t n;
		foreach (p; path.points[c.first .. c.first + c.count])
			if (!n || !same(p, scratch[n - 1]))
				scratch[n++] = p;
		if (c.closed && n > 1 && same(scratch[0], scratch[n - 1]))
			--n;
		if (n < 2) {
			if (c.count >= 2 && n && cap == LineCap.round && !disk(outline, scratch[0], radius))
				return false;
			if (c.count >= 2 && n && cap == LineCap.square
					&& !squareDot(outline, scratch[0], radius))
				return false;
			continue;
		}
		const ps = scratch[0 .. n];
		foreach (i; 1 .. n)
			if (!segment(outline, ps[i - 1], ps[i], radius))
				return false;
		if (c.closed) {
			if (!segment(outline, ps[$ - 1], ps[0], radius))
				return false;
			foreach (i; 0 .. n)
				if (!joinAt(outline, ps[(i + n - 1) % n], ps[i], ps[(i + 1) % n],
						radius, join, miterLimit))
					return false;
		} else {
			foreach (i; 1 .. n - 1)
				if (!joinAt(outline, ps[i - 1], ps[i], ps[i + 1], radius, join, miterLimit))
					return false;
			if (cap == LineCap.round) {
				if (!disk(outline, ps[0], radius) || !disk(outline, ps[$ - 1], radius))
					return false;
			} else if (cap == LineCap.square) {
				Point first, last;
				if (unit(ps[1] - ps[0], first) && !segment(outline,
						ps[0] - first * radius, ps[0], radius))
					return false;
				if (unit(ps[$ - 1] - ps[$ - 2], last) && !segment(outline,
						ps[$ - 1], ps[$ - 1] + last * radius, radius))
					return false;
			}
		}
	}
	success = true;
	return true;
}

bool strokePath(ref GraySurface target, const ref Path path, double width,
		ubyte shade = 0, ubyte alpha = 255, LineCap cap = LineCap.butt,
		LineJoin join = LineJoin.miter, double miterLimit = 10, const(ubyte)[] clip = null) nothrow @nogc
{
	Path outline;
	return strokeOutline(path, width, cap, join, miterLimit, outline)
		&& fillPath(target, outline, shade, alpha, FillRule.nonzero, clip);
}
