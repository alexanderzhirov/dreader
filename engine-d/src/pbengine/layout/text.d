/// Pure text and fixed-point helpers shared by the layout passes.
module pbengine.layout.text;

import pbengine.dom : asciiEqual;

package(pbengine.layout):

/// Rounds 26.6 fixed point to the nearest pixel, symmetric around zero.
int pixelRound(long fixed) pure nothrow @safe @nogc
{
	return cast(int)(fixed >= 0 ? (fixed + 32) / 64 : -((-fixed + 32) / 64));
}

/// Smallest pixel not below a 26.6 fixed-point value.
int pixelCeil(long fixed) pure nothrow @safe @nogc
{
	return cast(int)(fixed >= 0 ? (fixed + 63) / 64 : fixed / 64);
}

bool bidiControl(dchar c) pure nothrow @safe @nogc
{
	return c == 0x061c || c == 0x200e || c == 0x200f || (c >= 0x202a && c <= 0x202e)
		|| (c >= 0x2066 && c <= 0x2069);
}

/// ASCII case-insensitive membership in a compile-time name list.
bool oneOf(Names...)(const(char)[] x) pure nothrow @safe
{
	static foreach (n; Names)
		if (asciiEqual(x, n))
			return true;
	return false;
}

/// CSS/HTML ASCII whitespace.
bool white(dchar c) pure nothrow @safe @nogc
{
	return c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\f';
}

const(char)[] trimmed(const(char)[] value) pure nothrow @safe @nogc
{
	while (value.length && white(value[0]))
		value = value[1 .. $];
	while (value.length && white(value[$ - 1]))
		value = value[0 .. $ - 1];
	return value;
}

/// Document input is validated UTF-8 by parseHtml. Keep an explicit decoder
/// for app-created text too: malformed bytes are errors, not silent glyphs.
bool nextScalar(const(char)[] text, ref size_t index, out dchar result) pure nothrow @safe @nogc
{
	if (index >= text.length)
		return false;
	const a = cast(ubyte) text[index];
	if (a < 128) {
		result = a;
		++index;
		return true;
	}
	uint n, cp, least;
	if (a >= 0xC2 && a <= 0xDF) {
		n = 2;
		cp = a & 31;
		least = 0x80;
	} else if (a >= 0xE0 && a <= 0xEF) {
		n = 3;
		cp = a & 15;
		least = 0x800;
	} else if (a >= 0xF0 && a <= 0xF4) {
		n = 4;
		cp = a & 7;
		least = 0x10000;
	} else
		return false;
	if (n > text.length - index)
		return false;
	foreach (j; 1 .. n) {
		const b = cast(ubyte) text[index + j];
		if ((b & 0xC0) != 0x80)
			return false;
		cp = (cp << 6) | (b & 63);
	}
	if (cp < least || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF))
		return false;
	result = cast(dchar) cp;
	index += n;
	return true;
}

unittest {
	assert(pixelRound(95) == 1 && pixelRound(96) == 2 && pixelRound(-96) == -2);
	assert(pixelCeil(1) == 1 && pixelCeil(-65) == -1);
	assert(trimmed(" \tpx\n") == "px" && oneOf!("a", "b")("B"));
	size_t i;
	dchar c;
	assert(nextScalar("Ё", i, c) && c == 'Ё' && i == 2);
	i = 0;
	assert(!nextScalar("\xC0\x80", i, c));
}
