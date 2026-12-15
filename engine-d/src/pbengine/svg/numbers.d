// SVG number grammar and affine transformations. No locale/heap dependencies.
module pbengine.svg.numbers;
import pbengine.dom : asciiEqual;
import pbengine.vector : Point, Matrix;
import core.stdc.math : pow, cos, sin, tan, sqrt, fabs, isfinite;

package enum maxCoordinate = 1_000_000.0;
package enum pi = 3.14159265358979323846;
nothrow @nogc:
package bool whitespace(char c)
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f';
}

package const(char)[] trimmed(const(char)[] x)
{
	while (x.length && whitespace(x[0]))
		x = x[1 .. $];
	while (x.length && whitespace(x[$ - 1]))
		x = x[0 .. $ - 1];
	return x;
}

private bool digit(char c)
{
	return c >= '0' && c <= '9';
}

package struct Cursor {
	const(char)[] input;
	size_t pos;
nothrow @nogc:
	@property bool empty() const
	{
		return pos >= input.length;
	}

	@property char peek() const
	{
		return empty ? '\0' : input[pos];
	}

	void spaces()
	{
		while (!empty && whitespace(peek))
			++pos;
	}

	void separator()
	{
		spaces();
		if (peek == ',') {
			++pos;
			spaces();
		}
	}

	bool take(char ch)
	{
		if (peek != ch)
			return false;
		++pos;
		return true;
	}

	bool hasNumber()
	{
		auto c = peek;
		return digit(c) || c == '.' || c == '+' || c == '-';
	}

	bool number(out double v)
	{
		separator();
		bool neg = take('-');
		if (!neg)
			take('+');
		double mantissa = 0, divisor = 1;
		uint count = 0;
		while (digit(peek)) {
			mantissa = mantissa * 10 + (peek - '0');
			++pos;
			++count;
			if (!isfinite(mantissa))
				return false;
		}
		if (take('.')) {
			while (digit(peek)) {
				divisor *= 0.1;
				mantissa += (peek - '0') * divisor;
				++pos;
				++count;
			}
		}
		if (!count)
			return false;
		if (peek == 'e' || peek == 'E') {
			auto exponentStart = pos++;
			bool minus = take('-');
			if (!minus)
				take('+');
			// A CSS unit such as em is not an exponent.
			if (!digit(peek)) {
				pos = exponentStart;
			} else {
				uint exponent = 0;
				while (digit(peek)) {
					if (exponent > 400)
						return false;
					exponent = 10 * exponent + cast(uint)(peek - '0');
					++pos;
				}
				if (exponent > 400)
					return false;
				mantissa *= pow(10.0, minus ? -cast(double) exponent : cast(double) exponent);
			}
		}
		v = neg ? -mantissa : mantissa;
		return isfinite(v) && fabs(v) <= maxCoordinate;
	}

	bool flag(out bool value)
	{
		separator();
		if (peek != '0' && peek != '1')
			return false;
		value = peek == '1';
		++pos;
		return true;
	}

	bool point(out Point value)
	{
		return number(value.x) && number(value.y);
	}
}

package bool scalar(const(char)[] value, out double result, bool px = true)
{
	Cursor c = Cursor(trimmed(value));
	if (!c.number(result))
		return false;
	auto units = trimmed(c.input[c.pos .. $]);
	return units.length == 0 || (px && asciiEqual(units, "px"));
}
// A single SVG/CSS length. Relative units require the caller to supply a
// valid current font size / percentage reference. Unitless values are user
// units; physical units use CSS's fixed 96 dpi pixel conversion.
package bool lengthValue(const(char)[] source, double em, double percentageBasis, out double value)
{
	Cursor c = Cursor(trimmed(source));
	if (!c.number(value))
		return false;
	auto units = trimmed(c.input[c.pos .. $]);
	double multiplier = 1;
	if (units.length == 0 || asciiEqual(units, "px")) {
	} else if (asciiEqual(units, "em") && em > 0)
		multiplier = em;
	else if (units == "%" && percentageBasis >= 0)
		multiplier = percentageBasis / 100;
	else if (asciiEqual(units, "in"))
		multiplier = 96;
	else if (asciiEqual(units, "cm"))
		multiplier = 96 / 2.54;
	else if (asciiEqual(units, "mm"))
		multiplier = 96 / 25.4;
	else if (asciiEqual(units, "q"))
		multiplier = 96 / 101.6;
	else if (asciiEqual(units, "pt"))
		multiplier = 96 / 72.0;
	else if (asciiEqual(units, "pc"))
		multiplier = 16;
	else
		return false;
	value *= multiplier;
	return isfinite(value) && fabs(value) <= maxCoordinate;
}

package bool percent(const(char)[] value, out double result)
{
	value = trimmed(value);
	if (!value.length || value[$ - 1] != '%' || !scalar(value[0 .. $ - 1], result, false))
		return false;
	result /= 100;
	return true;
}

package bool validMatrix(const ref Matrix m)
{
	return isfinite(m.a) && isfinite(m.b) && isfinite(m.c) && isfinite(m.d)
		&& isfinite(m.e) && isfinite(m.f) && fabs(m.a) <= maxCoordinate
		&& fabs(m.b) <= maxCoordinate && fabs(m.c) <= maxCoordinate
		&& fabs(m.d) <= maxCoordinate && fabs(m.e) <= maxCoordinate && fabs(m.f) <= maxCoordinate;
}

package Matrix translate(double x, double y)
{
	return Matrix(1, 0, 0, 1, x, y);
}

package Matrix scale(double x, double y)
{
	return Matrix(x, 0, 0, y, 0, 0);
}

package Matrix rotate(double radians)
{
	auto s = sin(radians), c = cos(radians);
	return Matrix(c, s, -s, c, 0, 0);
}

package double scaleOf(const ref Matrix m)
{
	return sqrt((m.a * m.a + m.b * m.b + m.c * m.c + m.d * m.d) / 2);
}

bool parseSvgTransform(const(char)[] source, out Matrix result)
{
	result = Matrix.init;
	Cursor cursor = Cursor(source);
	uint count;
	cursor.spaces();
	while (!cursor.empty) {
		if (++count > 128)
			return false;
		auto start = cursor.pos;
		while ((cursor.peek >= 'a' && cursor.peek <= 'z') || (cursor.peek >= 'A'
				&& cursor.peek <= 'Z'))
			++cursor.pos;
		auto name = source[start .. cursor.pos];
		cursor.spaces();
		if (name.length == 0 || !cursor.take('('))
			return false;
		double[6] args;
		size_t n;
		cursor.spaces();
		while (cursor.peek != ')') {
			if (n == args.length || !cursor.number(args[n++]))
				return false;
			cursor.spaces();
			if (cursor.empty)
				return false;
		}
		++cursor.pos;
		Matrix next;
		if (name == "matrix" && n == 6)
			next = Matrix(args[0], args[1], args[2], args[3], args[4], args[5]);
		else if (name == "translate" && (n == 1 || n == 2))
			next = translate(args[0], n == 2 ? args[1] : 0);
		else if (name == "scale" && (n == 1 || n == 2))
			next = scale(args[0], n == 2 ? args[1] : args[0]);
		else if (name == "rotate" && (n == 1 || n == 3)) {
			next = rotate(args[0] * pi / 180);
			if (n == 3)
				next = translate(args[1], args[2]).multiply(next)
					.multiply(translate(-args[1], -args[2]));
		} else if (name == "skewX" && n == 1)
			next = Matrix(1, 0, tan(args[0] * pi / 180), 1, 0, 0);
		else if (name == "skewY" && n == 1)
			next = Matrix(1, tan(args[0] * pi / 180), 0, 1, 0, 0);
		else
			return false;
		result = result.multiply(next);
		if (!validMatrix(result))
			return false;
		cursor.separator();
	}
	return true;
}
