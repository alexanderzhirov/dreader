// Native Canvas arcs as cubic segments transformed when they enter the path.
module pbengine.canvas.arcs;

import pbengine.vector : Path, Point, Matrix, bounded, unit, length;
import core.stdc.math : cos, sin, tan, fmod, fabs, atan2, acos, sqrt, ceil;
import std.algorithm.comparison : min, max;

private enum double pi = 3.14159265358979323846, turn = 2 * pi;

private pure nothrow @nogc @safe Point onEllipse(Point center, Point radii, Matrix spin, Point uv)
{
	return center + spin.apply(Point(uv.x * radii.x, uv.y * radii.y));
}
// Preserve the transformed path's current point. A first arc starts a path;
// an existing path gets the specified connecting straight segment.
package bool appendEllipse(ref Path path, Matrix tx, Point center, Point radii,
		double angle, double start, double end, bool ccw) nothrow @nogc
{
	if (!center.valid || !radii.valid || radii.x < 0 || radii.y < 0
			|| !bounded(angle) || !bounded(start) || !bounded(end))
		return false;
	double sweep = end - start;
	if (!ccw && sweep >= turn)
		sweep = turn;
	else if (ccw && sweep <= -turn)
		sweep = -turn;
	else {
		sweep = fmod(sweep, turn);
		if (!ccw && sweep < 0)
			sweep += turn;
		if (ccw && sweep > 0)
			sweep -= turn;
	}
	const c = cos(angle), s = sin(angle);
	const spin = Matrix(c, s, -s, c, 0, 0);
	const origin = tx.apply(onEllipse(center, radii, spin, Point(cos(start), sin(start))));
	Point previous;
	if (!(path.current(previous) ? path.lineTo(origin) : path.moveTo(origin)))
		return false;
	if (sweep == 0)
		return true;
	const steps = cast(uint) ceil(fabs(sweep) / (pi / 2));
	const increment = sweep / steps;
	foreach (i; 0 .. steps) {
		const a = start + i * increment, b = i + 1 == steps ? start + sweep : a + increment;
		const ca = cos(a), sa = sin(a), cb = cos(b), sb = sin(b), k = 4.0 / 3 * tan((b - a) / 4);
		const p1 = onEllipse(center, radii, spin, Point(ca - k * sa, sa + k * ca));
		const p2 = onEllipse(center, radii, spin, Point(cb + k * sb, sb - k * cb));
		const p3 = onEllipse(center, radii, spin, Point(cb, sb));
		if (!path.cubicTo(tx.apply(p1), tx.apply(p2), tx.apply(p3)))
			return false;
	}
	return true;
}

package bool appendArcTo(ref Path path, Matrix tx, Point p1, Point p2, double radius) nothrow @nogc
{
	if (!p1.valid || !p2.valid || !(radius >= 0 && bounded(radius)))
		return false;
	Point previous;
	if (!path.current(previous))
		return path.moveTo(tx.apply(p1));
	Matrix inverse;
	if (!tx.inverse(inverse))
		return path.lineTo(tx.apply(p1));
	const p0 = inverse.apply(previous);
	Point u, v;
	if (radius == 0 || !unit(p0 - p1, u) || !unit(p2 - p1, v) || fabs(u.cross(v)) < 1e-12)
		return path.lineTo(tx.apply(p1));
	const theta = acos(max(-1.0, min(1.0, u.dot(v))));
	const distance = radius / tan(theta / 2);
	Point bisector;
	if (!unit(u + v, bisector))
		return path.lineTo(tx.apply(p1));
	const a = p1 + u * distance, b = p1 + v * distance,
		center = p1 + bisector * (radius / sin(theta / 2));
	if (!a.valid || !b.valid || !center.valid)
		return false;
	return appendEllipse(path, tx, center, Point(radius, radius), 0,
			atan2(a.y - center.y, a.x - center.x), atan2(b.y - center.y,
				b.x - center.x), u.cross(v) > 0);
}
