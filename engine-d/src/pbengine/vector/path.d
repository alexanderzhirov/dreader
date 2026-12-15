// Owning path storage and adaptive Bézier flattening, independent of raster.
module pbengine.vector.path;

import pbengine.vector.geometry : Point, Matrix;
import core.stdc.stdlib : realloc, free;
import std.algorithm.comparison : min, max;

enum size_t maxPathPoints = 65_536, maxPathContours = 32_768;
struct Contour {
	size_t first, count;
	bool closed;
}

private nothrow @nogc bool reserve(T)(ref T* items, ref size_t capacity, size_t need, size_t limit)
{
	if (need > limit)
		return false;
	if (need <= capacity)
		return true;
	const next = min(limit, max(need, max(32, capacity + capacity / 2)));
	auto grown = cast(T*) realloc(items, next * T.sizeof);
	if (grown is null)
		return false;
	items = grown;
	capacity = next;
	return true;
}

struct Path {
	private Point* vertices;
	private Contour* parts;
	private size_t used, pointCapacity, partCount, partCapacity;
	@disable this(this);
	~this() nothrow @nogc
	{
		dispose();
	}

nothrow @nogc:
	@property const(Point)[] points() const
	{
		return vertices[0 .. used];
	}

	@property const(Contour)[] contours() const
	{
		return parts[0 .. partCount];
	}

	void clear()
	{
		used = partCount = 0;
	}

	void dispose()
	{
		free(vertices);
		free(parts);
		vertices = null;
		parts = null;
		used = pointCapacity = partCount = partCapacity = 0;
	}

	bool current(out Point point) const
	{
		if (!partCount)
			return false;
		const c = parts[partCount - 1];
		point = vertices[c.closed ? c.first : c.first + c.count - 1];
		return true;
	}

	bool moveTo(Point p)
	{
		if (!p.valid || !reserve(parts, partCapacity, partCount + 1, maxPathContours)
				|| !reserve(vertices, pointCapacity, used + 1, maxPathPoints))
			return false;
		parts[partCount++] = Contour(used, 1, false);
		vertices[used++] = p;
		return true;
	}

	bool lineTo(Point p)
	{
		if (!p.valid)
			return false;
		if (!partCount)
			return moveTo(p);
		if (parts[partCount - 1].closed) {
			Point first = vertices[parts[partCount - 1].first];
			if (!reserve(parts, partCapacity, partCount + 1, maxPathContours)
					|| !reserve(vertices, pointCapacity, used + 2, maxPathPoints))
				return false;
			parts[partCount++] = Contour(used, 1, false);
			vertices[used++] = first;
		} else if (!reserve(vertices, pointCapacity, used + 1, maxPathPoints))
			return false;
		vertices[used++] = p;
		++parts[partCount - 1].count;
		return true;
	}

	bool close()
	{
		if (partCount)
			parts[partCount - 1].closed = true;
		return true;
	}
	// Curves are flattened in device coordinates (flatness <= 0.25px).
	bool quadraticTo(Point control, Point endpoint)
	{
		if (!control.valid || !endpoint.valid)
			return false;
		const mark = checkpoint;
		Point first;
		if (!current(first)) {
			first = control;
			if (!moveTo(first))
				return false;
		}
		if (flatQuad(first, control, endpoint, 0))
			return true;
		rollback(mark);
		return false;
	}

	bool cubicTo(Point c1, Point c2, Point endpoint)
	{
		if (!c1.valid || !c2.valid || !endpoint.valid)
			return false;
		const mark = checkpoint;
		Point first;
		if (!current(first)) {
			first = c1;
			if (!moveTo(first))
				return false;
		}
		if (flatCubic(first, c1, c2, endpoint, 0))
			return true;
		rollback(mark);
		return false;
	}
	// Transform a copy into a separate path. A failure clears the destination.
	bool transformed(Matrix transform, ref Path result) const
	{
		if (&result is &this || !transform.valid)
			return false;
		result.clear();
		foreach (c; contours) {
			const ps = points[c.first .. c.first + c.count];
			if (!result.moveTo(transform.apply(ps[0]))) {
				result.clear();
				return false;
			}
			foreach (p; ps[1 .. $])
				if (!result.lineTo(transform.apply(p))) {
					result.clear();
					return false;
				}
			if (c.closed)
				result.close();
		}
		return true;
	}

	private struct Checkpoint {
		size_t used, parts;
		Contour last;
	}

	private Checkpoint checkpoint() const
	{
		return Checkpoint(used, partCount, partCount ? parts[partCount - 1] : Contour.init);
	}

	private void rollback(Checkpoint mark)
	{
		used = mark.used;
		partCount = mark.parts;
		if (partCount)
			parts[partCount - 1] = mark.last;
	}
	// Bound control point distance to the chord, including projection
	// outside the segment (collinear curves can reverse direction).
	private static double chordDistance2(Point p, Point a, Point b)
	{
		const axis = b - a, length2 = axis.dot(axis);
		const t = length2 ? min(1.0, max(0.0, (p - a).dot(axis) / length2)) : 0.0;
		const delta = p - (a + axis * t);
		return delta.dot(delta);
	}

	private bool flatQuad(Point a, Point c, Point b, uint depth)
	{
		if (chordDistance2(c, a, b) <= 0.0625)
			return lineTo(b);
		if (depth >= 20)
			return false;
		const ab = (a + c) * 0.5, bc = (c + b) * 0.5, mid = (ab + bc) * 0.5;
		return flatQuad(a, ab, mid, depth + 1) && flatQuad(mid, bc, b, depth + 1);
	}

	private bool flatCubic(Point a, Point c1, Point c2, Point b, uint depth)
	{
		if (max(chordDistance2(c1, a, b), chordDistance2(c2, a, b)) <= 0.0625)
			return lineTo(b);
		if (depth >= 20)
			return false;
		const p = (a + c1) * 0.5, q = (c1 + c2) * 0.5, r = (c2 + b) * 0.5,
			s = (p + q) * 0.5, t = (q + r) * 0.5, m = (s + t) * 0.5;
		return flatCubic(a, p, s, m, depth + 1) && flatCubic(m, t, r, b, depth + 1);
	}
}
