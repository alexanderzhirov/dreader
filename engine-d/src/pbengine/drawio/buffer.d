/// Bounded explicit string storage for Draw.io XML and compressed pages.
module pbengine.drawio.buffer;
import core.stdc.stdlib : realloc, free;
import core.stdc.string : memcpy;
import std.algorithm.comparison : min, max;

enum size_t maxDrawioBytes = 4 * 1024 * 1024;
package struct Bytes {
	private char* data;
	size_t used, capacity;
	@disable this(this);
	~this() nothrow @nogc
	{
		clear();
	}

nothrow @nogc:
	void clear()
	{
		free(data);
		data = null;
		used = capacity = 0;
	}

	const(char)[] text() const
	{
		return data is null ? null : data[0 .. used];
	}

	char[] writable()
	{
		return data is null ? null : data[0 .. capacity];
	}

	bool reserve(size_t n)
	{
		if (n > maxDrawioBytes)
			return false;
		if (n <= capacity)
			return true;
		const next = min(maxDrawioBytes, max(n, max(256u, capacity + capacity / 2)));
		auto p = cast(char*) realloc(data, next);
		if (p is null)
			return false;
		data = p;
		capacity = next;
		return true;
	}

	bool append(const(char)[] value)
	{
		if (value.length > maxDrawioBytes - used || !reserve(used + value.length))
			return false;
		if (value.length)
			memcpy(data + used, value.ptr, value.length);
		used += value.length;
		return true;
	}

	bool put(char c)
	{
		return append((&c)[0 .. 1]);
	}

	bool scalar(uint cp)
	{
		if (cp == 0 || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff))
			return false;
		char[4] buffer;
		size_t n;
		if (cp < 0x80) {
			buffer[0] = cast(char) cp;
			n = 1;
		} else if (cp < 0x800) {
			buffer[0] = cast(char)(0xc0 | (cp >> 6));
			buffer[1] = cast(char)(0x80 | (cp & 63));
			n = 2;
		} else if (cp < 0x10000) {
			buffer[0] = cast(char)(0xe0 | (cp >> 12));
			buffer[1] = cast(char)(0x80 | ((cp >> 6) & 63));
			buffer[2] = cast(char)(0x80 | (cp & 63));
			n = 3;
		} else {
			buffer[0] = cast(char)(0xf0 | (cp >> 18));
			buffer[1] = cast(char)(0x80 | ((cp >> 12) & 63));
			buffer[2] = cast(char)(0x80 | ((cp >> 6) & 63));
			buffer[3] = cast(char)(0x80 | (cp & 63));
			n = 4;
		}
		return append(buffer[0 .. n]);
	}
}

package pure nothrow @nogc @safe bool white(char c)
{
	return c == ' ' || c == '\t' || c == '\r' || c == '\n';
}

package pure nothrow @nogc @safe const(char)[] trim(const(char)[] s)
{
	while (s.length && white(s[0]))
		s = s[1 .. $];
	while (s.length && white(s[$ - 1]))
		s = s[0 .. $ - 1];
	return s;
}

package pure nothrow @nogc @safe int hex(char c)
{
	if (c >= '0' && c <= '9')
		return c - '0';
	if (c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if (c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return -1;
}

package pure nothrow @nogc @safe bool validUtf8(const(char)[] s)
{
	size_t i;
	while (i < s.length) {
		const a = cast(ubyte) s[i++];
		if (a < 0x80) {
			if (a == 0 || (a < 0x20 && !white(cast(char) a)))
				return false;
			continue;
		}
		uint n, cp, least;
		if (a >= 0xc2 && a <= 0xdf) {
			n = 1;
			cp = a & 31;
			least = 0x80;
		} else if (a >= 0xe0 && a <= 0xef) {
			n = 2;
			cp = a & 15;
			least = 0x800;
		} else if (a >= 0xf0 && a <= 0xf4) {
			n = 3;
			cp = a & 7;
			least = 0x10000;
		} else
			return false;
		if (n > s.length - i)
			return false;
		foreach (j; 0 .. n) {
			const b = cast(ubyte) s[i++];
			if ((b & 0xc0) != 0x80)
				return false;
			cp = (cp << 6) | (b & 63);
		}
		if (cp < least || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff)
				|| cp == 0xfffe || cp == 0xffff)
			return false;
	}
	return true;
}
