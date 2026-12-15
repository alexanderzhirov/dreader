/// Character classes and element categories of the local HTML subset.
module pbengine.html.chars;

import pbengine.dom : asciiEqual, asciiLower;
import pbengine.html.diagnostics : HtmlDiagnostic, HtmlError, setError;

package(pbengine.html):

pure nothrow @safe bool space(char c)
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f';
}

pure nothrow @safe bool letter(char c)
{
	c = asciiLower(c);
	return c >= 'a' && c <= 'z';
}

pure nothrow @safe bool number(char c)
{
	return c >= '0' && c <= '9';
}

pure nothrow @safe bool nameChar(char c)
{
	return letter(c) || number(c) || c == '-' || c == '_' || c == ':' || c == '.';
}

pure nothrow @safe bool anyTag(Names...)(const(char)[] tag)
{
	static foreach (item; Names)
		if (asciiEqual(tag, item))
			return true;
	return false;
}

pure nothrow @safe bool isVoid(const(char)[] tag)
{
	return anyTag!("area", "base", "br", "col", "embed", "hr", "img", "input",
			"link", "meta", "param", "source", "track", "wbr")(tag);
}

pure nothrow @safe bool closesParagraph(const(char)[] tag)
{
	return anyTag!("address", "article", "aside", "blockquote", "details", "div", "dl",
			"fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3",
			"h4", "h5", "h6", "header", "hgroup", "hr", "main", "menu", "nav",
			"ol", "p", "pre", "section", "table", "ul", "li", "dt", "dd")(tag);
}

pure nothrow @safe bool validScalar(uint c)
{
	return c != 0 && c <= 0x10FFFF && !(c >= 0xD800 && c <= 0xDFFF);
}

/// Strict UTF-8 validation; NUL and malformed sequences are errors.
pure nothrow @safe bool validUtf8(const(char)[] source, ref HtmlDiagnostic d)
{
	for (size_t i = 0; i < source.length;) {
		const lead = cast(ubyte) source[i];
		if (lead == 0) {
			setError(d, HtmlError.nulByte, i, source);
			return false;
		}
		if (lead < 0x80) {
			++i;
			continue;
		}
		uint value, minimum, count;
		if (lead >= 0xC2 && lead <= 0xDF) {
			value = lead & 0x1F;
			minimum = 0x80;
			count = 2;
		} else if (lead >= 0xE0 && lead <= 0xEF) {
			value = lead & 0x0F;
			minimum = 0x800;
			count = 3;
		} else if (lead >= 0xF0 && lead <= 0xF4) {
			value = lead & 7;
			minimum = 0x10000;
			count = 4;
		} else {
			setError(d, HtmlError.invalidUtf8, i, source);
			return false;
		}
		if (count > source.length - i) {
			setError(d, HtmlError.invalidUtf8, i, source);
			return false;
		}
		foreach (j; 1 .. count) {
			const c = cast(ubyte) source[i + j];
			if ((c & 0xC0) != 0x80) {
				setError(d, HtmlError.invalidUtf8, i + j, source);
				return false;
			}
			value = (value << 6) | (c & 0x3F);
		}
		if (value < minimum || value > 0x10FFFF || (value >= 0xD800 && value <= 0xDFFF)) {
			setError(d, HtmlError.invalidUtf8, i, source);
			return false;
		}
		i += count;
	}
	return true;
}

unittest {
	HtmlDiagnostic d;
	assert(isVoid("BR") && closesParagraph("ul") && nameChar(':') && !letter('1'));
	assert(validUtf8("Ёж", d) && !validUtf8("a\xC0\x80", d) && d.error == HtmlError.invalidUtf8);
}
