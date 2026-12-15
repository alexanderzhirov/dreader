/// Character references: an explicit subset of named entities, numeric
/// references with the HTML C1 replacement table, and UTF-8 encoding.
module pbengine.html.entities;

import pbengine.dom : asciiLower, byteEqual;
import pbengine.html.chars : letter, number, validScalar;
import pbengine.html.diagnostics : HtmlDiagnostic;

package(pbengine.html):

struct Entity {
	string name;
	uint scalar;
}
// Useful, explicit subset of semicolon-terminated named references. Unknown
// names are preserved literally and counted; not the full HTML5 name table.
immutable Entity[] namedEntities = [
	Entity("amp", 38), Entity("AMP", 38), Entity("lt", 60), Entity("LT", 60),
	Entity("gt", 62), Entity("GT", 62), Entity("quot", 34), Entity("QUOT", 34),
	Entity("apos", 39), Entity("nbsp", 0xA0), Entity("copy", 0xA9),
	Entity("COPY", 0xA9), Entity("reg", 0xAE), Entity("REG", 0xAE),
	Entity("trade", 0x2122), Entity("hellip", 0x2026), Entity("ndash",
			0x2013), Entity("mdash", 0x2014), Entity("lsquo", 0x2018),
	Entity("rsquo", 0x2019), Entity("ldquo", 0x201C), Entity("rdquo",
			0x201D), Entity("laquo", 0xAB), Entity("raquo", 0xBB),
	Entity("times", 0xD7), Entity("divide", 0xF7), Entity("plusmn", 0xB1),
	Entity("minus", 0x2212), Entity("middot", 0xB7), Entity("bull", 0x2022),
	Entity("deg", 0xB0), Entity("micro", 0xB5), Entity("euro", 0x20AC),
	Entity("pound", 0xA3), Entity("cent", 0xA2), Entity("yen", 0xA5),
	Entity("sect", 0xA7), Entity("ensp", 0x2002), Entity("emsp", 0x2003),
	Entity("thinsp", 0x2009), Entity("larr", 0x2190), Entity("rarr", 0x2192),
	Entity("uarr", 0x2191), Entity("darr", 0x2193), Entity("harr", 0x2194),
	Entity("ne", 0x2260), Entity("le", 0x2264), Entity("ge", 0x2265),
	Entity("infin", 0x221E), Entity("radic", 0x221A)
];

// HTML numeric reference replacement table for historically misinterpreted
// C1 bytes (undefined entries retain their control scalar).
immutable uint[32] c1 = [
	0x20AC, 0x81, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6,
	0x2030, 0x0160, 0x2039, 0x0152, 0x8D, 0x017D, 0x8F, 0x90, 0x2018, 0x2019,
	0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A,
	0x0153, 0x9D, 0x017E, 0x0178
];

/// Decodes the complete, semicolon-terminated reference at `value[i]=='&'`.
/// Advances `i` past it on success; unknown names stay literal (counted).
bool parseEntity(const(char)[] value, ref size_t i, out uint scalar, ref HtmlDiagnostic diag) pure nothrow @safe
{
	// At '&'. Only consume complete semicolon-terminated references.
	// Limit named scans; arbitrarily long numeric refs use a bounded
	// accumulator and a linear scan.
	size_t j = i + 1;
	if (j >= value.length)
		return false;
	if (value[j] == '#') {
		++j;
		uint base = 10, codepoint = 0;
		if (j < value.length && asciiLower(value[j]) == 'x') {
			base = 16;
			++j;
		}
		size_t count = 0;
		bool overflow = false;
		while (j < value.length) {
			const c = asciiLower(value[j]);
			uint digit;
			if (number(c))
				digit = cast(uint)(c - '0');
			else if (base == 16 && c >= 'a' && c <= 'f')
				digit = cast(uint)(c - 'a' + 10);
			else
				break;
			// Bound to Unicode max, not machine arithmetic overflow.
			if (codepoint > (0x10FFFFu - digit) / base)
				overflow = true;
			else if (!overflow)
				codepoint = codepoint * base + digit;
			++j;
			++count;
		}
		if (j >= value.length || value[j] != ';' || count == 0)
			return false;
		if (overflow || !validScalar(codepoint)) {
			++diag.invalidNumericEntities;
			codepoint = 0xFFFD;
		} else if (codepoint >= 0x80 && codepoint <= 0x9F) {
			++diag.invalidNumericEntities;
			codepoint = c1[codepoint - 0x80];
		}
		scalar = codepoint;
		i = j + 1;
		return true;
	}
	if (!letter(value[j]))
		return false;
	while (j < value.length && j - i <= 64 && (letter(value[j]) || number(value[j])))
		++j;
	if (j >= value.length || value[j] != ';')
		return false;
	const name = value[i + 1 .. j];
	foreach (entry; namedEntities)
		if (byteEqual(name, entry.name)) {
			scalar = entry.scalar;
			i = j + 1;
			return true;
		}
	++diag.unknownEntities;
	return false;
}

/// Appends the UTF-8 encoding of a valid scalar at `buffer[used]`.
void writeScalar(uint cp, char[] buffer, ref size_t used) pure nothrow @safe @nogc
{
	if (cp < 0x80) {
		buffer[used++] = cast(char) cp;
	} else if (cp < 0x800) {
		buffer[used++] = cast(char)(0xC0 | (cp >> 6));
		buffer[used++] = cast(char)(0x80 | (cp & 63));
	} else if (cp < 0x10000) {
		buffer[used++] = cast(char)(0xE0 | (cp >> 12));
		buffer[used++] = cast(char)(0x80 | ((cp >> 6) & 63));
		buffer[used++] = cast(char)(0x80 | (cp & 63));
	} else {
		buffer[used++] = cast(char)(0xF0 | (cp >> 18));
		buffer[used++] = cast(char)(0x80 | ((cp >> 12) & 63));
		buffer[used++] = cast(char)(0x80 | ((cp >> 6) & 63));
		buffer[used++] = cast(char)(0x80 | (cp & 63));
	}
}

unittest {
	HtmlDiagnostic d;
	uint s;
	size_t i;
	assert(parseEntity("&amp;", i, s, d) && s == '&' && i == 5);
	i = 0;
	assert(parseEntity("&#x80;", i, s, d) && s == 0x20AC && d.invalidNumericEntities == 1);
	i = 0;
	assert(!parseEntity("&nosuch;", i, s, d) && d.unknownEntities == 1);
	char[4] b;
	size_t used;
	writeScalar(0x2014, b[], used);
	assert(b[0 .. used] == "—");
}
