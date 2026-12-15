/// Local-only link and image destination validation.
module reader.markdown.resource_policy;

import reader.markdown.buffer : TextBuffer;
import reader.markdown.text : hex;
import unicode = reader.markdown.unicode;
import std.range : empty;

nothrow:

/// Allow only fragments and book-relative paths. Reject remote/absolute
/// URLs, schemes, ASCII controls, backslashes and parent traversal, including
/// percent-encoded separators, controls, and dot segments. The renderer adds
/// an independent filesystem sandbox for the document root.
package bool safeLocalUrl(const(char)[] url, bool fragments)
{
	if (url.empty || url[0] == '/' || url[0] == '\\')
		return false;
	TextBuffer normalized;
	scope (exit)
		normalized.dispose;
	size_t i;
	while (i < url.length) {
		char c = url[i++];
		if (c == '%') {
			if (i + 1 >= url.length)
				return false;
			const hi = hex(url[i]), lo = hex(url[i + 1]);
			i += 2;
			if (hi < 0 || lo < 0)
				return false;
			c = cast(char)(hi * 16 + lo);
			if (c == '/' || c == '\\' || c == '%' || c == ':')
				return false;
		}
		if (cast(ubyte) c < 0x20 || c == 0x7F || c == '\\')
			return false;
		normalized.put(c);
	}
	if (normalized.failed)
		return false;
	const decoded = normalized.bytes;
	if (decoded[0] == ' ' || decoded[$ - 1] == ' ' || !unicode.validUtf8(decoded))
		return false;
	if (decoded[0] == '#')
		return fragments && decoded.length > 1;
	foreach (c; decoded)
		if (c == ':')
			return false;
	if (decoded[0] == '/' || decoded[0] == '#')
		return false;
	size_t start;
	foreach (index, c; decoded) {
		if (c == '/' || c == '?' || c == '#') {
			if (decoded[start .. index] == "..")
				return false;
			if (c != '/')
				return true;
			start = index + 1;
		}
	}
	return decoded[start .. $] != "..";
}
