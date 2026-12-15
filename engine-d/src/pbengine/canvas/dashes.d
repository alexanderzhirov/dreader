// Segment a flattened path by arclength before constructing the stroke.
module pbengine.canvas.dashes;

import pbengine.vector : Path, Point, Matrix, length;
import std.algorithm.comparison : min;
import core.stdc.math : fmod;

private bool same(Point a, Point b) pure nothrow @nogc @safe
{
	return a.x == b.x && a.y == b.y;
}

private bool addContour(ref Path outPath, const(Point)[] points, bool close) nothrow @nogc
{
	if (!points.length)
		return true;
	if (!outPath.moveTo(points[0]))
		return false;
	foreach (p; points[1 .. $])
		if (!outPath.lineTo(p))
			return false;
	return !close || outPath.close();
}

// Closed contour seam is joined when the last and first painted intervals
// meet. Individual dashed intervals otherwise remain open for line caps.
private bool appendDashed(ref Path dest, const ref Path parts, bool closed, Point seam) nothrow @nogc
{
	const cs = parts.contours, ps = parts.points;
	if (!cs.length)
		return true;
	const a = cs[0], b = cs[$ - 1];
	const joins = closed && same(ps[a.first], seam) && same(ps[b.first + b.count - 1], seam);
	if (!joins) {
		foreach (c; cs)
			if (!addContour(dest, ps[c.first .. c.first + c.count], false))
				return false;
		return true;
	}
	if (cs.length == 1)
		return addContour(dest, ps[a.first .. a.first + a.count], true);
	if (!addContour(dest, ps[b.first .. b.first + b.count], false))
		return false;
	foreach (p; ps[a.first + 1 .. a.first + a.count])
		if (!dest.lineTo(p))
			return false;
	foreach (c; cs[1 .. $ - 1])
		if (!addContour(dest, ps[c.first .. c.first + c.count], false))
			return false;
	return true;
}

package bool dashPath(const ref Path source, const(double)[] pattern, double offset, ref Path dest) nothrow @nogc
{
	double total = 0;
	foreach (v; pattern)
		total += v;
	if (!pattern.length || total == 0)
		return source.transformed(Matrix.init, dest);
	if (pattern.length % 2)
		return false;
	dest.clear();
	size_t steps;
	foreach (c; source.contours) {
		const ps = source.points[c.first .. c.first + c.count];
		if (ps.length < 2)
			continue;
		size_t index = 0;
		double phase = fmod(offset, total);
		if (phase < 0)
			phase += total;
		// At most one pass since 0<=phase<total; also skips zero entries.
		size_t phaseSteps;
		while (phase >= pattern[index]) {
			if (++phaseSteps > pattern.length * 2)
				return false;
			phase -= pattern[index];
			index = (index + 1) % pattern.length;
		}
		double remaining = pattern[index] - phase;
		bool connected = false;
		Path pieces;
		const segments = ps.length - 1 + (c.closed ? 1 : 0);
		foreach (i; 0 .. segments) {
			const a = ps[i], b = ps[(i + 1) % ps.length], delta = b - a;
			const len = length(delta);
			if (len == 0)
				continue;
			double cursor = 0;
			while (cursor < len) {
				if (++steps > 262_144)
					return false;
				const available = len - cursor, take = min(remaining, available);
				if (take <= 0 || cursor + take <= cursor)
					return false;
				const begin = cursor == 0 ? a : a + delta * (cursor / len);
				const endpoint = take == available ? b : a + delta * ((cursor + take) / len);
				if (index % 2 == 0) {
					if (!connected && !pieces.moveTo(begin))
						return false;
					if (!pieces.lineTo(endpoint))
						return false;
					connected = true;
				} else
					connected = false;
				cursor = take == available ? len : cursor + take;
				remaining -= take;
				if (remaining <= 0) {
					do {
						index = (index + 1) % pattern.length;
					}
					while (pattern[index] == 0);
					remaining = pattern[index];
				}
			}
		}
		if (!appendDashed(dest, pieces, c.closed, ps[0]))
			return false;
	}
	return true;
}
