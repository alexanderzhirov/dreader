// Bounded locale-independent MathML length tokens and repeated token lists.
module pbengine.mathml.lengths;
import pbengine.dom : byteEqual;
import core.stdc.math : isfinite, fabs;

package:
pure nothrow @nogc @safe:
bool white(char c)
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f';
}

const(char)[] trimmed(const(char)[] s)
{
	while (s.length && white(s[0]))
		s = s[1 .. $];
	while (s.length && white(s[$ - 1]))
		s = s[0 .. $ - 1];
	return s;
}

bool lengthValue(const(char)[] raw, double em, double ex, out double value)
{
	auto s = trimmed(raw);
	value = 0;
	if (!s.length)
		return false;
	size_t i;
	bool neg;
	if (s[i] == '-' || s[i] == '+') {
		neg = s[i] == '-';
		++i;
	}
	bool have;
	while (i < s.length && s[i] >= '0' && s[i] <= '9') {
		value = value * 10 + (s[i++] - '0');
		have = true;
		if (value > 16384)
			return false;
	}
	if (i < s.length && s[i] == '.') {
		++i;
		double factor = 0.1;
		while (i < s.length && s[i] >= '0' && s[i] <= '9') {
			value += (s[i++] - '0') * factor;
			factor *= 0.1;
			have = true;
		}
	}
	if (!have)
		return false;
	auto unit = s[i .. $];
	if (unit == "em")
		value *= em;
	else if (unit == "ex") {
		if (ex <= 0)
			return false;
		value *= ex;
	} else if (unit == "px") {
	} else if (unit == "pt")
		value *= 96.0 / 72;
	else if (unit.length || value != 0)
		return false;
	if (neg)
		value = -value;
	return isfinite(value) && fabs(value) <= 16384;
}

struct Tokens {
pure nothrow @nogc @safe:
	const(char)[] remaining;
	const(char)[] previous;
	bool next(out const(char)[] value, bool repeatLast = true)
	{
		while (remaining.length && white(remaining[0]))
			remaining = remaining[1 .. $];
		if (!remaining.length) {
			value = repeatLast ? previous : null;
			return value.length != 0;
		}
		size_t n;
		while (n < remaining.length && !white(remaining[n]))
			++n;
		value = previous = remaining[0 .. n];
		remaining = remaining[n .. $];
		return true;
	}
}
