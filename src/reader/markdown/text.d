/// UTF-8 heading slugs, HTML escaping and named/numeric entities.
module reader.markdown.text;

import reader.markdown.buffer : TextBuffer;
import reader.markdown.entities : namedEntity;
import unicode = reader.markdown.unicode;
import std.ascii : toLower;
import std.range : empty;

nothrow:

private void putCodepoint(ref TextBuffer buffer, uint cp)
{
	char[4] encoded;
	buffer.put(encoded[0 .. unicode.encode(cp, encoded)]);
}

/// GitHub-style anchor: trim whitespace, lower Unicode letters, retain
/// letters/numbers/marks/hyphen/underscore, whitespace becomes hyphen.
package(reader.markdown) void makeSlug(const(char)[] title, ref TextBuffer out_)
{
	uint cp;
	size_t pending;
	while (!title.empty && unicode.decode(title, cp)) {
		if (unicode.isSlugWhitespace(cp)) {
			if (!out_.empty)
				++pending;
		} else if (unicode.isSlugCharacter(cp)) {
			foreach (_; 0 .. pending)
				out_.put('-');
			pending = 0;
			// Special casing for U+0130 lowercasing (i + combining dot).
			if (cp == 0x130)
				out_.put("i\u0307");
			else
				putCodepoint(out_, unicode.lower(cp));
		}
	}
	if (out_.empty)
		out_.put("section");
}

package(reader.markdown) void escaped(ref TextBuffer out_, const(char)[] text)
{
	size_t start;
	foreach (index, const c; text) {
		const(char)[] replacement;
		switch (c) {
		case '&':
			replacement = "&amp;";
			break;
		case '<':
			replacement = "&lt;";
			break;
		case '>':
			replacement = "&gt;";
			break;
		case '"':
			replacement = "&quot;";
			break;
		case '\'':
			replacement = "&#39;";
			break;
		case '\0':
			replacement = "\uFFFD";
			break;
		default:
			continue;
		}
		out_.put(text[start .. index]);
		out_.put(replacement);
		start = index + 1;
	}
	out_.put(text[start .. $]);
}

package(reader.markdown) int hex(char c)
{
	if (c >= '0' && c <= '9')
		return c - '0';
	if (c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	if (c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	return -1;
}

/// Recognize only CommonMark entity syntax; resolution of names is separate.
package(reader.markdown) size_t entityLength(const(char)[] s) pure @safe
{
	if (s.length < 3 || s[0] != '&')
		return 0;
	size_t i = 1;
	if (s[i] == '#') {
		++i;
		bool hex;
		if (i < s.length && (s[i] == 'x' || s[i] == 'X')) {
			hex = true;
			++i;
		}
		const begin = i;
		while (i < s.length && i - begin < (hex ? 6 : 7) && ((s[i] >= '0'
				&& s[i] <= '9') || (hex && ((s[i] >= 'a' && s[i] <= 'f')
				|| (s[i] >= 'A' && s[i] <= 'F')))))
			++i;
		if (i == begin)
			return 0;
	} else {
		if (!((s[i] >= 'A' && s[i] <= 'Z') || (s[i] >= 'a' && s[i] <= 'z')))
			return 0;
		while (i < s.length && i <= 32 && ((s[i] >= 'A' && s[i] <= 'Z')
				|| (s[i] >= 'a' && s[i] <= 'z') || (s[i] >= '0' && s[i] <= '9')))
			++i;
	}
	return i < s.length && s[i] == ';' ? i + 1 : 0;
}

/// Decode recognized entities before escaping for HTML or checking URLs.
/// Unknown names remain text rather than being re-interpreted as markup.
package(reader.markdown) void decodeEntity(const(char)[] value, ref TextBuffer decoded)
{
	if (value.length >= 4 && value[0 .. 2] == "&#" && value[$ - 1] == ';') {
		size_t offset = 2;
		uint radix = 10, cp = 0;
		if (value[offset] == 'x' || value[offset] == 'X') {
			++offset;
			radix = 16;
		}
		foreach (c; value[offset .. $ - 1]) {
			const n = hex(c);
			if (n < 0 || n >= radix || cp > (0x10FFFF - cast(uint) n) / radix) {
				cp = 0xFFFD;
				break;
			}
			cp = cp * radix + cast(uint) n;
		}
		// Common HTML numeric-reference correction table for C1 controls.
		static immutable uint[32] c1 = [
			0x20AC, 0x81, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
			0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x8D, 0x017D, 0x8F, 0x90,
			0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC,
			0x2122, 0x0161, 0x203A, 0x0153, 0x9D, 0x017E, 0x0178
		];
		if (cp >= 0x80 && cp <= 0x9F)
			cp = c1[cp - 0x80];
		putCodepoint(decoded, cp);
		return;
	}
	uint first, second;
	if (namedEntity(value, first, second)) {
		putCodepoint(decoded, first);
		if (second)
			putCodepoint(decoded, second);
	} else
		decoded.put(value);
}

package(reader.markdown) bool literalAttribute(ref TextBuffer out_,
		const(char)[] name, const(char)[] decoded)
{
	if (decoded.empty)
		return true;
	out_.put(' ');
	out_.put(name);
	out_.put("=\"");
	escaped(out_, decoded);
	out_.put('"');
	return !out_.failed;
}

package(reader.markdown) bool asciiEqualsNoCase(const(char)[] a, const(char)[] b) @nogc
{
	if (a.length != b.length)
		return false;
	foreach (i, c; a)
		if (toLower(c) != toLower(b[i]))
			return false;
	return true;
}
