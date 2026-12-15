// Shared bounded double-precision 2D geometry.
module pbengine.vector.geometry;

import core.stdc.math : sqrt, cos, sin, fabs;

enum double coordinateLimit = 16_000_000.0;
pure nothrow @nogc @safe bool bounded(double x, double limit = coordinateLimit)
{
	return x >= -limit && x <= limit;
}

struct Point {
	double x = 0, y = 0;
pure nothrow @nogc @safe:
	bool valid() const
	{
		return bounded(x) && bounded(y);
	}

	Point opBinary(string op)(Point rhs) const if (op == "+" || op == "-")
	{
		mixin("return Point(x" ~ op ~ "rhs.x,y" ~ op ~ "rhs.y);");
	}

	Point opBinary(string op)(double rhs) const if (op == "*" || op == "/")
	{
		mixin("return Point(x" ~ op ~ "rhs,y" ~ op ~ "rhs);");
	}

	double dot(Point rhs) const
	{
		return x * rhs.x + y * rhs.y;
	}

	double cross(Point rhs) const
	{
		return x * rhs.y - y * rhs.x;
	}

	Point perpendicular() const
	{
		return Point(-y, x);
	}
}

nothrow @nogc double length(Point p)
{
	return sqrt(p.dot(p));
}

nothrow @nogc bool unit(Point p, out Point result)
{
	auto magnitude = length(p);
	if (!(magnitude > 1e-12))
		return false;
	result = p / magnitude;
	return true;
}

struct Matrix {
	// CSS/Canvas/SVG affine form: x'=a*x+c*y+e, y'=b*x+d*y+f.
	double a = 1, b = 0, c = 0, d = 1, e = 0, f = 0;
pure nothrow @nogc @safe:
	bool valid() const
	{
		return bounded(a) && bounded(b) && bounded(c) && bounded(d) && bounded(e) && bounded(f);
	}

	Point apply(Point point) const
	{
		return Point(a * point.x + c * point.y + e, b * point.x + d * point.y + f);
	}

	Matrix multiply(Matrix rhs) const
	{
		return Matrix(a * rhs.a + c * rhs.b, b * rhs.a + d * rhs.b,
				a * rhs.c + c * rhs.d, b * rhs.c + d * rhs.d,
				a * rhs.e + c * rhs.f + e, b * rhs.e + d * rhs.f + f);
	}

	bool inverse(out Matrix result) const
	{
		const det = a * d - b * c;
		if (!valid || det == 0)
			return false;
		result = Matrix(d / det, -b / det, -c / det, a / det, (c * f - d * e) / det,
				(b * e - a * f) / det);
		return result.valid();
	}

	static Matrix translation(double x, double y)
	{
		return Matrix(1, 0, 0, 1, x, y);
	}

	static Matrix scaling(double x, double y)
	{
		return Matrix(x, 0, 0, y, 0, 0);
	}
}

nothrow @nogc Matrix rotation(double angle)
{
	const a = cos(angle), b = sin(angle);
	return Matrix(a, b, -b, a, 0, 0);
}
