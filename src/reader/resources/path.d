// Decode a single local URL path once. Reject scheme/absolute/traversal,
// escaped separators and double encoding before any filesystem operation.
module reader.resources.path;

enum size_t maxLocalPathBytes = 4095;
package enum size_t maxPathComponentBytes = 255;

private int hex(char c) pure nothrow @nogc @safe
{
	if (c >= '0' && c <= '9')
		return c - '0';
	if (c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if (c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return -1;
}

private bool utf8(const(char)[] text) pure nothrow @nogc @safe
{
	size_t at;
	while (at < text.length) {
		const a = cast(ubyte) text[at++];
		if (a < 128)
			continue;
		uint n, cp, min;
		if (a >= 0xc2 && a <= 0xdf) {
			n = 1;
			cp = a & 31;
			min = 0x80;
		} else if (a >= 0xe0 && a <= 0xef) {
			n = 2;
			cp = a & 15;
			min = 0x800;
		} else if (a >= 0xf0 && a <= 0xf4) {
			n = 3;
			cp = a & 7;
			min = 0x10000;
		} else
			return false;
		if (n > text.length - at)
			return false;
		foreach (_; 0 .. n) {
			const b = cast(ubyte) text[at++];
			if ((b & 0xc0) != 0x80)
				return false;
			cp = (cp << 6) | (b & 63);
		}
		if (cp < min || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff))
			return false;
	}
	return true;
}

private bool dotdot(const(char)[] part) pure nothrow @nogc @safe
{
	return part.length == 2 && part[0] == '.' && part[1] == '.';
}

/// Decodes book-relative URL into caller storage without a second percent
/// pass. Encoded literal #/? are allowed in filenames; bare query/fragment
/// syntax is not a resource path. Never permit decoded slash/backslash.
bool decodeLocalPath(const(char)[] url, char[] output, out size_t length) pure nothrow @nogc @safe
{
	if (!url.length || url[0] == '/' || url.length > maxLocalPathBytes * 3 || !output.length)
		return false;
	for (size_t i = 0; i < url.length;) {
		char c = url[i++];
		if (c == '%') {
			if (url.length - i < 2)
				return false;
			const a = hex(url[i]), b = hex(url[i + 1]);
			i += 2;
			if (a < 0 || b < 0)
				return false;
			c = cast(char)(a * 16 + b);
			if (c == '/' || c == '\\' || c == '%' || c == ':')
				return false;
		} else if (c == '?' || c == '#')
			return false;
		if (cast(ubyte) c < 0x20 || c == 0x7f || c == '\\' || c == ':'
				|| length >= maxLocalPathBytes || length >= output.length - 1)
			return false;
		output[length++] = c;
	}
	auto path = output[0 .. length];
	if (!length || path[0] == '/' || path[0] == ' ' || path[$ - 1] == ' '
			|| path[$ - 1] == '/' || !utf8(path))
		return false;
	size_t start;
	foreach (i; 0 .. length + 1) {
		if (i != length && path[i] != '/')
			continue;
		const part = path[start .. i];
		if (dotdot(part) || part.length > maxPathComponentBytes)
			return false;
		if (i == length && (!part.length || (part.length == 1 && part[0] == '.')))
			return false;
		start = i + 1;
	}
	output[length] = 0;
	return true;
}
