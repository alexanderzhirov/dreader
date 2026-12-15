/// Reader-safe raw HTML subset for Markdown.
///
/// Arbitrary raw HTML stays disabled. Real study material relies on a few
/// semantic tags, so the reader recognizes exactly these:
///
/// | Tag       | Purpose                  | Attributes kept |
/// |-----------|--------------------------|-----------------|
/// | `details` | collapsible block        | `open`          |
/// | `summary` | its tappable label       | none            |
/// | `kbd`     | key names                | none            |
/// | `br`      | line break               | none            |
/// | `a`       | named anchor target      | `id`, `name`    |
/// | `sup`/`sub` | super/subscript        | none            |
///
/// HTML comments (`<!-- ... -->`) are recognized and not shown.
///
/// An accepted tag is re-serialized from its parsed parts: other attributes
/// are dropped and kept values are entity-decoded and escaped again. An `a`
/// without an anchor name (for example a raw `href` link) is not accepted.
/// Every other tag remains escaped text, exactly as without the allowlist.
/// Recognition follows the CommonMark raw HTML tag syntax.
module reader.markdown.html_allowlist;

import reader.markdown.buffer : TextBuffer;
import reader.markdown.text : escaped, decodeEntity, entityLength;

/// Raw HTML handling of one parse: always escaped (the MD4C `NOHTML`
/// differential reference) or the reader allowlist (production reading).
enum HtmlPolicy : ubyte {
	escape,
	readerAllowlist
}

package(reader.markdown):

enum ReaderTag : ubyte {
	none,
	details,
	summary,
	kbd,
	br,
	a,
	sup,
	sub
}

private static immutable string[ReaderTag.max + 1] tagNames = [
	"", "details", "summary", "kbd", "br", "a", "sup", "sub"
];

private bool letter(char c) pure nothrow @safe @nogc
{
	return (c | 0x20) >= 'a' && (c | 0x20) <= 'z';
}

private bool digit(char c) pure nothrow @safe @nogc
{
	return c >= '0' && c <= '9';
}

private bool space(char c) pure nothrow @safe @nogc
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r';
}

private bool sameName(const(char)[] a, string lower) pure nothrow @safe @nogc
{
	if (a.length != lower.length)
		return false;
	foreach (i, c; a)
		if ((letter(c) ? cast(char)(c | 0x20) : c) != lower[i])
			return false;
	return true;
}

private ReaderTag tagNamed(const(char)[] name) pure nothrow @safe @nogc
{
	foreach (tag; ReaderTag.details .. ReaderTag.max + 1)
		if (sameName(name, tagNames[tag]))
			return cast(ReaderTag) tag;
	return ReaderTag.none;
}

private struct Attribute {
	const(char)[] name, value;
	bool hasValue;
}

private struct ParsedTag {
	ReaderTag tag;
	bool closing, selfClosing;
	Attribute[8] attributes;
	uint count;
	size_t length;
}

/// One complete CommonMark open or closing tag at `s[0] == '<'`.
private bool parseTag(const(char)[] s, out ParsedTag tag) pure nothrow @safe @nogc
{
	if (s.length < 3 || s[0] != '<')
		return false;
	size_t i = 1;
	if (s[i] == '/') {
		tag.closing = true;
		++i;
	}
	const nameStart = i;
	if (i >= s.length || !letter(s[i]))
		return false;
	while (i < s.length && (letter(s[i]) || digit(s[i]) || s[i] == '-'))
		++i;
	tag.tag = tagNamed(s[nameStart .. i]);
	if (tag.closing) {
		while (i < s.length && space(s[i]))
			++i;
		if (i >= s.length || s[i] != '>')
			return false;
		tag.length = i + 1;
		return true;
	}
	for (;;) {
		const before = i;
		while (i < s.length && space(s[i]))
			++i;
		if (i >= s.length)
			return false;
		if (s[i] == '>') {
			tag.length = i + 1;
			return true;
		}
		if (s[i] == '/') {
			if (i + 1 >= s.length || s[i + 1] != '>')
				return false;
			tag.selfClosing = true;
			tag.length = i + 2;
			return true;
		}
		if (i == before)
			return false; // an attribute needs leading whitespace
		if (!(letter(s[i]) || s[i] == '_' || s[i] == ':'))
			return false;
		Attribute attribute;
		const nameBegin = i++;
		while (i < s.length && (letter(s[i]) || digit(s[i]) || s[i] == '_'
				|| s[i] == '.' || s[i] == ':' || s[i] == '-'))
			++i;
		attribute.name = s[nameBegin .. i];
		size_t j = i;
		while (j < s.length && space(s[j]))
			++j;
		if (j < s.length && s[j] == '=') {
			++j;
			while (j < s.length && space(s[j]))
				++j;
			if (j >= s.length)
				return false;
			if (s[j] == '"' || s[j] == '\'') {
				const quote = s[j];
				const valueBegin = ++j;
				while (j < s.length && s[j] != quote)
					++j;
				if (j >= s.length)
					return false;
				attribute.value = s[valueBegin .. j++];
			} else {
				const valueBegin = j;
				while (j < s.length && !space(s[j]) && s[j] != '"'
						&& s[j] != '\'' && s[j] != '=' && s[j] != '<' && s[j] != '>' && s[j] != '`')
					++j;
				if (j == valueBegin)
					return false;
				attribute.value = s[valueBegin .. j];
			}
			attribute.hasValue = true;
			i = j;
		}
		if (tag.count == tag.attributes.length)
			return false;
		tag.attributes[tag.count++] = attribute;
	}
}

private bool anchorName(const ref Attribute attribute) pure nothrow @safe @nogc
{
	return attribute.hasValue && attribute.value.length
		&& (sameName(attribute.name, "id") || sameName(attribute.name, "name"));
}

private bool acceptable(const ref ParsedTag tag) pure nothrow @safe @nogc
{
	final switch (tag.tag) {
	case ReaderTag.none:
		return false;
	case ReaderTag.br:
		return !tag.closing;
	case ReaderTag.details, ReaderTag.summary, ReaderTag.kbd, ReaderTag.sup,
			ReaderTag.sub:
			return !tag.selfClosing;
	case ReaderTag.a:
		if (tag.closing)
			return true;
		if (tag.selfClosing)
			return false;
		foreach (const ref attribute; tag.attributes[0 .. tag.count])
			if (anchorName(attribute))
				return true;
		return false;
	}
}

/// Entity-decoded, escaped text (an attribute value or literal HTML text).
private void decodedText(ref TextBuffer out_, const(char)[] s) nothrow
{
	size_t start;
	for (size_t i = 0; i < s.length;) {
		const n = s[i] == '&' ? entityLength(s[i .. $]) : 0;
		if (!n) {
			++i;
			continue;
		}
		escaped(out_, s[start .. i]);
		TextBuffer decoded;
		scope (exit)
			decoded.dispose();
		decodeEntity(s[i .. i + n], decoded);
		if (decoded.failed) {
			out_.failed = true;
			return;
		}
		escaped(out_, decoded.bytes);
		i += n;
		start = i;
	}
	escaped(out_, s[start .. $]);
}

private alias AnchorSink = void delegate(const(char)[] name) nothrow;

/// Entity-decoded value without escaping (an anchor name as the DOM sees it).
private void decodedValue(ref TextBuffer out_, const(char)[] s) nothrow
{
	size_t start;
	for (size_t i = 0; i < s.length;) {
		const n = s[i] == '&' ? entityLength(s[i .. $]) : 0;
		if (!n) {
			++i;
			continue;
		}
		out_.put(s[start .. i]);
		decodeEntity(s[i .. i + n], out_);
		i += n;
		start = i;
	}
	out_.put(s[start .. $]);
}

private void serialize(ref TextBuffer out_, const ref ParsedTag tag, scope AnchorSink anchor) nothrow
{
	out_.put(tag.closing ? "</" : "<");
	out_.put(tagNames[tag.tag]);
	if (!tag.closing) {
		bool open, id, name;
		foreach (const ref attribute; tag.attributes[0 .. tag.count]) {
			if (tag.tag == ReaderTag.details && !open && sameName(attribute.name, "open")) {
				out_.put(" open");
				open = true;
			} else if (tag.tag == ReaderTag.a && anchorName(attribute)) {
				const isId = sameName(attribute.name, "id");
				if (isId ? id : name)
					continue; // the first value wins, as in HTML
				if (isId)
					id = true;
				else
					name = true;
				out_.put(isId ? " id=\"" : " name=\"");
				decodedText(out_, attribute.value);
				out_.put('"');
				if (anchor !is null) {
					TextBuffer anchorName;
					scope (exit)
						anchorName.dispose();
					decodedValue(anchorName, attribute.value);
					if (!anchorName.failed)
						anchor(anchorName.bytes);
				}
			}
		}
	}
	out_.put('>');
}

/// Length of a complete HTML comment `<!-- ... -->` at `s[0]`, or 0.
size_t htmlCommentLength(const(char)[] s) pure nothrow @safe @nogc
{
	if (s.length < 7 || s[0 .. 4] != "<!--")
		return 0;
	foreach (i; 4 .. s.length - 2)
		if (s[i] == '-' && s[i + 1] == '-' && s[i + 2] == '>')
			return i + 3;
	return 0;
}

/// Length of an allowlisted tag at `s[0]`, or 0 for anything else.
size_t allowedTagLength(const(char)[] s) pure nothrow @safe @nogc
{
	ParsedTag tag;
	return parseTag(s, tag) && acceptable(tag) ? tag.length : 0;
}

/// CommonMark HTML block start (type 6), restricted to the allowlisted
/// block tags: `<details`, `</details`, `<summary` or `</summary` followed
/// by whitespace, the end of the line, `>` or `/>`. `line` starts at the
/// first non-indentation byte.
bool allowedHtmlBlockStart(const(char)[] line) pure nothrow @safe @nogc
{
	if (line.length < 2 || line[0] != '<')
		return false;
	size_t i = line[1] == '/' ? 2 : 1;
	const nameBegin = i;
	while (i < line.length && letter(line[i]))
		++i;
	const tag = tagNamed(line[nameBegin .. i]);
	if (tag != ReaderTag.details && tag != ReaderTag.summary)
		return false;
	return i == line.length || space(line[i]) || line[i] == '>' || (line[i] == '/'
			&& i + 1 < line.length && line[i + 1] == '>');
}

/// Writes raw HTML text: allowlisted tags re-serialized, everything else
/// (text, other tags, comments) entity-decoded and escaped. `anchor`
/// receives the decoded value of every named anchor (`a` id or name).
void writeAllowedHtml(ref TextBuffer out_, const(char)[] raw, scope AnchorSink anchor = null) nothrow
{
	size_t text, i;
	while (i < raw.length) {
		if (raw[i] == '<') {
			// Comments are not shown (like a browser and GitHub).
			const hidden = htmlCommentLength(raw[i .. $]);
			if (hidden) {
				decodedText(out_, raw[text .. i]);
				i += hidden;
				text = i;
				continue;
			}
			ParsedTag tag;
			if (parseTag(raw[i .. $], tag) && acceptable(tag)) {
				decodedText(out_, raw[text .. i]);
				serialize(out_, tag, anchor);
				i += tag.length;
				text = i;
				continue;
			}
		}
		++i;
	}
	decodedText(out_, raw[text .. $]);
}

unittest {
	string render(const(char)[] raw)
	{
		TextBuffer out_;
		scope (exit)
			out_.dispose();
		writeAllowedHtml(out_, raw);
		assert(!out_.failed);
		return out_.bytes.idup;
	}

	assert(render("<details>\n<summary>Ответ</summary>\n")
			== "<details>\n<summary>Ответ</summary>\n");
	assert(render("<DETAILS open class=x onclick=\"y()\">") == "<details open>");
	assert(render("</details >") == "</details>");
	assert(render("<kbd>Ctrl+X</kbd>") == "<kbd>Ctrl+X</kbd>");
	assert(render("<br/>") == "<br>" && render("<br />") == "<br>");
	assert(render("<a id=\"intro\"></a>") == "<a id=\"intro\"></a>");
	assert(render("<a name='x' id=\"a&amp;b\" href=\"https://h\"></a>")
			== "<a name=\"x\" id=\"a&amp;b\"></a>");
	// Not allowlisted, or not an anchor: escaped as before.
	assert(render("<a href=\"https://h\">x</a>") == "&lt;a href=&quot;https://h&quot;&gt;x</a>");
	assert(render("<script>x & y</script>") == "&lt;script&gt;x &amp; y&lt;/script&gt;");
	assert(render("<div>literal</div>") == "&lt;div&gt;literal&lt;/div&gt;");
	assert(render("<kbd/>") == "&lt;kbd/&gt;" && render("</br>") == "&lt;/br&gt;");
	assert(render("a<!-- note -->b") == "ab" && render("<!-- open") == "&lt;!-- open");
	assert(render("x<sup>2</sup> H<sub>2</sub>O") == "x<sup>2</sup> H<sub>2</sub>O");
	// Text inside a block is literal HTML text: entities decode once.
	assert(render("<summary>A &amp; B &lt;</summary>") == "<summary>A &amp; B &lt;</summary>");
	assert(render("<summary>1 < 2</summary>") == "<summary>1 &lt; 2</summary>");
	// Incomplete syntax is text.
	assert(render("<details") == "&lt;details" && render("<kbd x=>") == "&lt;kbd x=&gt;");

	string[] anchors;
	{
		TextBuffer out_;
		scope (exit)
			out_.dispose();
		writeAllowedHtml(out_, "<a id=\"l01\"></a> <a name=\"a&amp;b\"></a> <a href=\"x\"></a>",
				(const(char)[] name) nothrow{ anchors ~= name.idup; });
	}
	assert(anchors == ["l01", "a&b"]);

	assert(allowedTagLength("<kbd>E</kbd>") == 5 && allowedTagLength("</kbd> tail") == 6);
	assert(allowedTagLength("<a id=l01></a>") == 10 && !allowedTagLength("<a href=x>"));
	assert(!allowedTagLength("<span>") && !allowedTagLength("<br"));

	assert(allowedHtmlBlockStart("<details>") && allowedHtmlBlockStart("</details>"));
	assert(allowedHtmlBlockStart("<details open>")
			&& allowedHtmlBlockStart("<summary>Ответ</summary>"));
	assert(allowedHtmlBlockStart("<Details") && allowedHtmlBlockStart("<details/>"));
	assert(!allowedHtmlBlockStart("<detailsx>") && !allowedHtmlBlockStart("<div>"));
	assert(!allowedHtmlBlockStart("<kbd>X</kbd>") && !allowedHtmlBlockStart("text <details>"));
}
