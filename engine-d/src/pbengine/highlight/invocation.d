// Scalar validation of the original document UTF-8 before binding it
// as an immutable script text value.
module pbengine.highlight.invocation;

package pure nothrow @nogc @safe bool validUtf8(const(char)[] s)
{
	size_t i;
	while (i < s.length) {
		auto a = cast(ubyte) s[i++];
		if (a < 128)
			continue;
		uint n, cp, minimum;
		if (a >= 0xC2 && a <= 0xDF) {
			n = 1;
			cp = a & 31;
			minimum = 0x80;
		} else if (a >= 0xE0 && a <= 0xEF) {
			n = 2;
			cp = a & 15;
			minimum = 0x800;
		} else if (a >= 0xF0 && a <= 0xF4) {
			n = 3;
			cp = a & 7;
			minimum = 0x10000;
		} else
			return false;
		if (n > s.length - i)
			return false;
		foreach (c; s[i .. i + n]) {
			auto b = cast(ubyte) c;
			if ((b & 0xC0) != 0x80)
				return false;
			cp = (cp << 6) | (b & 63);
		}
		if (cp < minimum || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF))
			return false;
		i += n;
	}
	return true;
}
