// SVG path syntax, with elliptical arcs converted into cubic segments before
// flattening. Coordinates remain in user space until each Path insertion.
module pbengine.svg.path;

import pbengine.svg.numbers;
import pbengine.vector : Path, Point, Matrix;
import core.stdc.math : sin, cos, tan, sqrt, atan2, ceil, fabs, isfinite;
import std.algorithm.comparison : max, min;

nothrow @nogc:
package struct PathBuilder {
nothrow @nogc:
	Path* path;
	Matrix transform;
	Point current = Point(0, 0), start = Point(0, 0);
	bool move(Point p)
	{
		current = start = p;
		return path.moveTo(transform.apply(p));
	}

	bool line(Point p)
	{
		current = p;
		return path.lineTo(transform.apply(p));
	}

	bool quadratic(Point control, Point end)
	{
		current = end;
		return path.quadraticTo(transform.apply(control), transform.apply(end));
	}

	bool cubic(Point c1, Point c2, Point end)
	{
		current = end;
		return path.cubicTo(transform.apply(c1), transform.apply(c2), transform.apply(end));
	}

	bool close()
	{
		current = start;
		return path.close();
	}
	// W3C endpoint-to-center arc conversion. Split into quadrants; cubic
	// control points approximate each elliptical arc segment.
	bool arc(double rx, double ry, double degrees, bool large, bool sweep, Point end)
	{
		if (current.x == end.x && current.y == end.y)
			return true;
		rx = fabs(rx);
		ry = fabs(ry);
		if (rx < 1e-12 || ry < 1e-12)
			return line(end);
		const phi = degrees * pi / 180, cp = cos(phi), sp = sin(phi);
		const hx = (current.x - end.x) / 2, hy = (current.y - end.y) / 2;
		const xp = cp * hx + sp * hy, yp = -sp * hx + cp * hy;
		auto lambda = xp * xp / (rx * rx) + yp * yp / (ry * ry);
		if (lambda > 1) {
			auto k = sqrt(lambda);
			rx *= k;
			ry *= k;
		}
		const rxs = rx * rx, rys = ry * ry;
		const denom = rxs * yp * yp + rys * xp * xp;
		if (denom == 0)
			return line(end);
		const factor = (large == sweep ? -1 : 1) * sqrt(max(0.0, (rxs * rys - denom) / denom));
		const cxp = factor * rx * yp / ry, cyp = -factor * ry * xp / rx;
		const cx = cp * cxp - sp * cyp + (current.x + end.x) / 2,
			cy = sp * cxp + cp * cyp + (current.y + end.y) / 2;
		auto theta = atan2((yp - cyp) / ry, (xp - cxp) / rx);
		auto delta = atan2((-yp - cyp) / ry, (-xp - cxp) / rx) - theta;
		if (sweep && delta < 0)
			delta += 2 * pi;
		if (!sweep && delta > 0)
			delta -= 2 * pi;
		if (!isfinite(delta) || !isfinite(cx) || !isfinite(cy))
			return false;
		auto segments = max(1, cast(int) ceil(fabs(delta) / (pi / 2)));
		if (segments > 4)
			return false;
		auto step = delta / segments;
		Point map(double x, double y)
		{
			return Point(cx + cp * rx * x - sp * ry * y, cy + sp * rx * x + cp * ry * y);
		}

		foreach (i; 0 .. segments) {
			const t = theta + step, k = 4.0 / 3 * tan(step / 4);
			const c0 = cos(theta), s0 = sin(theta), c1 = cos(t), s1 = sin(t);
			if (!cubic(map(c0 - k * s0, s0 + k * c0), map(c1 + k * s1,
					s1 - k * c1), i == segments - 1 ? end : map(c1, s1)))
				return false;
			theta = t;
		}
		return true;
	}
}

private Point add(Point a, Point b)
{
	return Point(a.x + b.x, a.y + b.y);
}

private Point reflect(Point p, Point c)
{
	return Point(2 * p.x - c.x, 2 * p.y - c.y);
}

private char upper(char ch)
{
	return ch >= 'a' && ch <= 'z' ? cast(char)(ch - 'a' + 'A') : ch;
}
// Appends into a freshly initialized or cleared path. Caller owns the path.
bool parseSvgPath(const(char)[] source, Matrix transform, ref Path path)
{
	if (source.length > 4 * 1024 * 1024 || !validMatrix(transform))
		return false;
	Cursor c = Cursor(source);
	PathBuilder b = PathBuilder(&path, transform);
	char command, previous;
	Point control = Point(0, 0);
	bool hasMove;
	uint operations;
	c.spaces();
	while (!c.empty) {
		if (++operations > 262144)
			return false;
		if ((c.peek >= 'a' && c.peek <= 'z') || (c.peek >= 'A' && c.peek <= 'Z')) {
			command = c.peek;
			++c.pos;
		} else if (!command || !c.hasNumber())
			return false;
		const kind = upper(command), relative = kind != command;
		if (!hasMove && kind != 'M')
			return false;
		const base = b.current;
		Point p, q, r;
		bool readPoint(out Point v)
		{
			if (!c.point(v))
				return false;
			if (relative)
				v = add(v, base);
			return true;
		}

		switch (kind) {
		case 'M':
			if (!readPoint(p) || !b.move(p))
				return false;
			hasMove = true;
			command = relative ? 'l' : 'L';
			break;
		case 'L':
			if (!readPoint(p) || !b.line(p))
				return false;
			break;
		case 'H':
			if (!c.number(p.x))
				return false;
			if (relative)
				p.x += base.x;
			p.y = base.y;
			if (!b.line(p))
				return false;
			break;
		case 'V':
			if (!c.number(p.y))
				return false;
			if (relative)
				p.y += base.y;
			p.x = base.x;
			if (!b.line(p))
				return false;
			break;
		case 'C':
			if (!readPoint(p) || !readPoint(q) || !readPoint(r) || !b.cubic(p, q, r))
				return false;
			control = q;
			break;
		case 'S':
			p = previous == 'C' || previous == 'S' ? reflect(base, control) : base;
			if (!readPoint(q) || !readPoint(r) || !b.cubic(p, q, r))
				return false;
			control = q;
			break;
		case 'Q':
			if (!readPoint(p) || !readPoint(q) || !b.quadratic(p, q))
				return false;
			control = p;
			break;
		case 'T':
			p = previous == 'Q' || previous == 'T' ? reflect(base, control) : base;
			if (!readPoint(q) || !b.quadratic(p, q))
				return false;
			control = p;
			break;
		case 'A':
			double rx, ry, angle;
			bool large, sweep;
			if (!c.number(rx) || !c.number(ry) || !c.number(angle)
					|| !c.flag(large) || !c.flag(sweep) || !readPoint(p)
					|| !b.arc(rx, ry, angle, large, sweep, p))
				return false;
			break;
		case 'Z':
			if (!b.close())
				return false;
			command = 0;
			break;
		default:
			return false;
		}
		previous = kind;
		c.separator();
	}
	return true;
}
