/// Computed style of the native flow: user-agent defaults per element and
/// the supported subset of author declarations. Pure value logic; cascading
/// and diagnostics are driven by the document flow.
module pbengine.layout.style;

import pbengine.dom : asciiEqual, asciiLower, byteEqual;
import pbengine.layout.text : oneOf, trimmed;
import std.algorithm.comparison : min, max;

package(pbengine.layout):

enum Display : ubyte {
	inlineFlow,
	blockFlow,
	none
}

enum Spaces : ubyte {
	normal,
	pre,
	preWrap
}

enum Alignment : ubyte {
	left,
	center,
	right
}

/// How an author declaration affected a style.
enum Declaration : ubyte {
	applied,
	badValue,
	unknownProperty
}

/// Elements that establish a block box in the native user-agent sheet.
alias blockElements = oneOf!("html", "body", "main", "article", "section", "div",
		"header", "footer", "aside", "p", "pre", "blockquote", "ul", "ol",
		"li", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "table", "thead",
		"tbody", "tfoot", "tr", "th", "td", "details", "summary");

struct Style {
	uint size;
	ubyte shade;
	bool mono;
	/// Strong emphasis and headings: painted as a synthetic bold (the
	/// regular face with a second, slightly offset pass); advances and
	/// line breaks unchanged.
	bool bold;
	/// A link with a destination (a[href]): underlined below the baseline;
	/// set by the document flow, which sees the attribute. Advances unchanged.
	bool underline;
	/// Emphasis: a synthetic oblique (rows sheared right above the
	/// baseline), and strikethrough: a line through the x-height middle.
	/// Like bold, both keep the regular advances.
	bool italic, strike;
	/// Baseline shift in pixels (positive raises): superscript/subscript.
	int raise;
	Display display;
	Spaces spaces;
	Alignment alignment;
	uint marginTop, marginRight, marginBottom, marginLeft;

	@property bool hasMargins() const pure nothrow @safe @nogc
	{
		return marginTop || marginRight || marginBottom || marginLeft;
	}

	void clearMargins() pure nothrow @safe @nogc
	{
		marginTop = marginRight = marginBottom = marginLeft = 0;
	}

	/// User-agent defaults for `tag`, inherited from `parent`.
	static Style forElement(const(char)[] tag, Style parent, uint baseFontSize) pure nothrow @safe
	{
		Style s = parent;
		s.display = Display.inlineFlow;
		s.clearMargins();
		if (blockElements(tag))
			s.display = Display.blockFlow;
		if (asciiEqual(tag, "p")) {
			s.marginTop = s.size / 4;
			s.marginBottom = s.size / 2;
		}
		if (asciiEqual(tag, "table")) {
			s.marginTop = s.size / 3;
			s.marginBottom = s.size / 3;
		}
		if (tag.length == 2 && asciiLower(tag[0]) == 'h' && tag[1] >= '1' && tag[1] <= '6') {
			static immutable uint[6] percent = [180, 150, 130, 115, 107, 100];
			s.size = min(512u, max(1u, baseFontSize * percent[tag[1] - '1'] / 100));
			s.marginTop = s.size / 3;
			s.marginBottom = s.size / 3;
			s.bold = true;
		}
		if (asciiEqual(tag, "pre")) {
			s.mono = true;
			s.spaces = Spaces.preWrap;
			s.marginTop = s.size / 4;
			s.marginBottom = s.size / 4;
		}
		if (oneOf!("code", "kbd", "samp")(tag))
			s.mono = true;
		if (oneOf!("strong", "b", "th")(tag))
			s.bold = true;
		if (oneOf!("em", "i", "cite", "var")(tag))
			s.italic = true;
		if (oneOf!("del", "s", "strike")(tag))
			s.strike = true;
		if (asciiEqual(tag, "sup") || asciiEqual(tag, "sub")) {
			// A smaller face on a shifted baseline, relative to the parent.
			s.size = max(1u, parent.size * 3 / 4);
			s.raise = parent.raise + (asciiEqual(tag, "sup")
					? cast(int)(parent.size * 7 / 20) : -cast(int)(parent.size / 6));
		}
		if (oneOf!("ul", "ol", "blockquote")(tag))
			s.marginLeft = s.size;
		// Separate quotations (and their rules) like paragraphs.
		if (asciiEqual(tag, "blockquote")) {
			s.marginTop = s.size / 4;
			s.marginBottom = s.size / 2;
		}
		if (oneOf!("ul", "ol")(tag)) {
			s.marginTop = s.size / 4;
			s.marginBottom = s.size / 4;
		}
		if (asciiEqual(tag, "li"))
			s.marginBottom = s.size / 5;
		if (asciiEqual(tag, "details")) {
			s.marginTop = s.size / 4;
			s.marginBottom = s.size / 2;
		}
		if (asciiEqual(tag, "hr")) {
			s.marginTop = s.size / 3;
			s.marginBottom = s.size / 3;
		}
		if (asciiEqual(tag, "small"))
			s.size = max(1u, s.size * 4 / 5);
		return s;
	}

	/// Applies one author declaration; `parent` resolves `inherit`.
	Declaration apply(const(char)[] property, const(char)[] rawValue, Style parent) pure nothrow @safe
	{
		const value = trimmed(rawValue);
		const inherited = asciiEqual(value, "inherit");
		uint n;
		ubyte tone;
		if (asciiEqual(property, "font-size")) {
			if (inherited)
				size = parent.size;
			else if (pixels(value, 512, n) && n > 0)
				size = n;
			else
				return Declaration.badValue;
		} else if (asciiEqual(property, "color")) {
			if (inherited)
				shade = parent.shade;
			else if (color(value, tone))
				shade = tone;
			else
				return Declaration.badValue;
		} else if (oneOf!("margin-top", "margin-right", "margin-bottom", "margin-left")(property)) {
			if (!pixels(value, 4096, n))
				return Declaration.badValue;
			if (asciiEqual(property, "margin-top"))
				marginTop = n;
			else if (asciiEqual(property, "margin-right"))
				marginRight = n;
			else if (asciiEqual(property, "margin-bottom"))
				marginBottom = n;
			else
				marginLeft = n;
		} else if (asciiEqual(property, "display")) {
			if (asciiEqual(value, "inline"))
				display = Display.inlineFlow;
			else if (asciiEqual(value, "block"))
				display = Display.blockFlow;
			else if (asciiEqual(value, "none"))
				display = Display.none;
			else
				return Declaration.badValue;
		} else if (asciiEqual(property, "white-space")) {
			if (inherited)
				spaces = parent.spaces;
			else if (asciiEqual(value, "normal"))
				spaces = Spaces.normal;
			else if (asciiEqual(value, "pre"))
				spaces = Spaces.pre;
			else if (asciiEqual(value, "pre-wrap"))
				spaces = Spaces.preWrap;
			else
				return Declaration.badValue;
		} else if (asciiEqual(property, "text-align")) {
			if (inherited)
				alignment = parent.alignment;
			else if (oneOf!("left", "start")(value))
				alignment = Alignment.left;
			else if (asciiEqual(value, "center"))
				alignment = Alignment.center;
			else if (oneOf!("right", "end")(value))
				alignment = Alignment.right;
			else
				return Declaration.badValue;
		} else if (asciiEqual(property, "font-family")) {
			if (inherited)
				mono = parent.mono;
			else if (oneOf!("monospace", "JetBrains Mono", "'JetBrains Mono'",
					"\"JetBrains Mono\"")(value))
				mono = true;
			else if (oneOf!("sans-serif", "Open Sans", "'Open Sans'", "\"Open Sans\"")(value))
				mono = false;
			else
				return Declaration.badValue;
		} else
			return Declaration.unknownProperty;
		return Declaration.applied;
	}
}

/// `0` or a bounded positive integer followed by `px`.
bool pixels(const(char)[] value, uint ceiling, out uint count) pure nothrow @safe
{
	value = trimmed(value);
	count = 0;
	if (byteEqual(value, "0"))
		return true;
	if (value.length < 3 || !asciiEqual(value[$ - 2 .. $], "px"))
		return false;
	foreach (c; value[0 .. $ - 2]) {
		if (c < '0' || c > '9' || count > ceiling / 10)
			return false;
		count = count * 10 + cast(uint)(c - '0');
		if (count > ceiling)
			return false;
	}
	return true;
}

private int hex(char c) pure nothrow @safe
{
	c = asciiLower(c);
	return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
}

/// ITU-R BT.601 luma of an sRGB triple, rounded.
ubyte gray(uint r, uint g, uint b) pure nothrow @safe @nogc
{
	return cast(ubyte)((299 * r + 587 * g + 114 * b + 500) / 1000);
}

/// Monochrome shade of a supported CSS color (#rgb, #rrggbb or a basic name).
bool color(const(char)[] input, out ubyte shade) pure nothrow @safe
{
	auto value = trimmed(input);
	shade = 0;
	if (value.length == 4 && value[0] == '#') {
		int r = hex(value[1]), g = hex(value[2]), b = hex(value[3]);
		if (r < 0 || g < 0 || b < 0)
			return false;
		shade = gray(cast(uint) r * 17, cast(uint) g * 17, cast(uint) b * 17);
		return true;
	}
	if (value.length == 7 && value[0] == '#') {
		uint[3] rgb;
		foreach (i; 0 .. 3) {
			int a = hex(value[1 + i * 2]), b = hex(value[2 + i * 2]);
			if (a < 0 || b < 0)
				return false;
			rgb[i] = cast(uint)(a * 16 + b);
		}
		shade = gray(rgb[0], rgb[1], rgb[2]);
		return true;
	}
	if (asciiEqual(value, "black"))
		return true;
	if (asciiEqual(value, "white")) {
		shade = 255;
		return true;
	}
	if (oneOf!("gray", "grey")(value)) {
		shade = 128;
		return true;
	}
	if (asciiEqual(value, "silver")) {
		shade = 192;
		return true;
	}
	if (asciiEqual(value, "red")) {
		shade = gray(255, 0, 0);
		return true;
	}
	if (asciiEqual(value, "green")) {
		shade = gray(0, 128, 0);
		return true;
	}
	if (asciiEqual(value, "blue")) {
		shade = gray(0, 0, 255);
		return true;
	}
	return false;
}

unittest {
	Style body_;
	body_.size = 20;
	const p = Style.forElement("P", body_, 26);
	assert(p.display == Display.blockFlow && p.marginTop == 5 && p.marginBottom == 10);
	const h1 = Style.forElement("h1", body_, 26);
	assert(h1.size == 46 && h1.marginTop == 15 && h1.bold);
	assert(!Style.forElement("p", body_, 26).bold);
	Style s = p;
	ubyte shade;
	assert(s.apply("color", " #fff ", p) == Declaration.applied && s.shade == 255);
	assert(s.apply("margin-top", "3em", p) == Declaration.badValue);
	assert(s.apply("float", "left", p) == Declaration.unknownProperty);
	assert(color("grey", shade) && shade == 128);
}
