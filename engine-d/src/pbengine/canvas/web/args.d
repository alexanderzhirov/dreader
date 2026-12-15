module pbengine.canvas.web.args;

import pbengine.vector : bounded;
import pbengine.dom : asciiEqual;
import pbengine.canvas : FontSlant;
import core.stdc.stdlib : strtod;
import core.stdc.string : memcpy;

package struct Args {
	size_t count;
	const(char*)* argv;
	const(size_t)* lengths;
nothrow @nogc:
	const(char)[] at(size_t i)
	{
		return i < count ? argv[i][0 .. lengths[i]] : null;
	}

	bool uintAt(size_t i, out uint value)
	{
		auto s = at(i);
		if (!s.length || s.length > 10)
			return false;
		foreach (c; s) {
			if (c < '0' || c > '9' || value > (uint.max - cast(uint)(c - '0')) / 10)
				return false;
			value = value * 10 + cast(uint)(c - '0');
		}
		return true;
	}

	bool realAt(size_t i, out double value)
	{
		return realValue(at(i), value);
	}

	bool numberList(size_t N)(ref double[N] values)
	{
		if (count != N + 2)
			return false;
		foreach (i, ref v; values)
			if (!realAt(i + 2, v))
				return false;
		return true;
	}
}
// Host numbers are emitted by JavaScript String(Number(...)); accept a
// bounded decimal/scientific grammar with no locale-dependent suffix.
package bool realValue(const(char)[] raw, out double value) nothrow @nogc
{
	if (!raw.length || raw.length > 63)
		return false;
	foreach (c; raw)
		if (!(c >= '0' && c <= '9') && c != '+' && c != '-' && c != '.' && c != 'e' && c != 'E')
			return false;
	char[64] terminated;
	memcpy(terminated.ptr, raw.ptr, raw.length);
	terminated[raw.length] = 0;
	char* end;
	value = strtod(terminated.ptr, &end);
	return end == terminated.ptr + raw.length && bounded(value);
}

private bool space(char c) pure nothrow @nogc @safe
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f';
}
// The local face is chosen from supplied regular/mono fonts. Non-normal
// weight/slant is rendered by native synthetic glyph styling.
bool fontValue(const(char)[] raw, out double size, out uint weight, out FontSlant slant,
		out bool mono) nothrow @nogc
{
	weight = 400;
	if (!raw.length || raw.length > 512)
		return false;
	size_t at = 0;
	bool haveWeight = false, haveSlant = false;
	while (at < raw.length) {
		while (at < raw.length && space(raw[at]))
			++at;
		const begin = at;
		while (at < raw.length && !space(raw[at]))
			++at;
		auto token = raw[begin .. at];
		if (token.length > 2 && asciiEqual(token[$ - 2 .. $], "px")) {
			if (!realValue(token[0 .. $ - 2], size) || !(size >= 1 && size <= 512))
				return false;
			while (at < raw.length && space(raw[at]))
				++at;
			auto families = raw[at .. $];
			if (!families.length)
				return false;
			foreach (i; 0 .. families.length) {
				const remain = families[i .. $];
				if ((remain.length >= 9 && asciiEqual(remain[0 .. 9],
						"monospace")) || (remain.length >= 14
						&& asciiEqual(remain[0 .. 14], "JetBrains Mono"))) {
					mono = true;
					break;
				}
			}
			return true;
		}
		if (asciiEqual(token, "normal"))
			continue;
		if (asciiEqual(token, "italic") || asciiEqual(token, "oblique")) {
			if (haveSlant)
				return false;
			haveSlant = true;
			slant = asciiEqual(token, "italic") ? FontSlant.italic : FontSlant.oblique;
			continue;
		}
		if (haveWeight)
			return false;
		haveWeight = true;
		if (asciiEqual(token, "bold")) {
			weight = 700;
			continue;
		}
		double value;
		if (!realValue(token, value) || !(value >= 1 && value <= 1000) || value != cast(uint) value)
			return false;
		weight = cast(uint) value;
	}
	return false;
}
