/// Byte and ASCII case-insensitive comparisons used by HTML, CSS and SVG.
module pbengine.dom.ascii;

import std.algorithm.comparison : equal;

pure nothrow @nogc @safe char asciiLower(char c)
{
	return c >= 'A' && c <= 'Z' ? cast(char)(c + ('a' - 'A')) : c;
}

pure nothrow @nogc @safe bool byteEqual(const(char)[] a, const(char)[] b)
{
	return equal(cast(const(ubyte)[]) a, cast(const(ubyte)[]) b);
}

pure nothrow @nogc @safe bool asciiEqual(const(char)[] a, const(char)[] b)
{
	if (a.length != b.length)
		return false;
	foreach (i, c; a)
		if (asciiLower(c) != asciiLower(b[i]))
			return false;
	return true;
}

unittest {
	assert(asciiLower('Q') == 'q' && asciiEqual("ViewBox", "viewbox") && !byteEqual("a", "A"));
}
