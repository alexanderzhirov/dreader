/// Pure recognizers for Markdown line-level syntax. No text or resource
/// interpretation happens here, only ASCII syntax at block boundaries.
module reader.markdown.native.block_syntax;

import reader.markdown.native.block_lines;
import reader.markdown.html_allowlist : allowedHtmlBlockStart;

package(reader.markdown.native):
@nogc nothrow:

struct Fence {
	char marker = 0;
	uint count, indent;
	const(char)[] language;
}

bool openingFence(Line line, out Fence fence) pure @safe
{
	if (line.paragraphOnly)
		return false;
	const indent = line.indentation;
	if (indent > 3)
		return false;
	auto s = line.strip(indent).bytes;
	if (s.length < 3 || (s[0] != '`' && s[0] != '~'))
		return false;
	const marker = s[0];
	size_t run = 1;
	while (run < s.length && s[run] == marker)
		++run;
	if (run < 3)
		return false;
	auto info = trimLine(s[run .. $]);
	if (marker == '`')
		foreach (c; info)
			if (c == '`')
				return false;
	size_t langEnd;
	while (langEnd < info.length && !indentChar(info[langEnd]))
		++langEnd;
	fence = Fence(marker, cast(uint) run, indent, info[0 .. langEnd]);
	return true;
}

bool closingFence(Line line, const ref Fence fence) pure @safe
{
	if (line.paragraphOnly)
		return false;
	const indent = line.indentation;
	if (indent > 3)
		return false;
	auto s = line.strip(indent).bytes;
	size_t n;
	while (n < s.length && s[n] == fence.marker)
		++n;
	return n >= fence.count && trimLine(s[n .. $]).length == 0;
}

bool quotePrefix(Line line, out Line inner) pure @safe
{
	if (line.paragraphOnly)
		return false;
	const indent = line.indentation;
	if (indent > 3)
		return false;
	auto mark = line.strip(indent);
	if (!mark.bytes.length || mark.bytes[0] != '>')
		return false;
	inner = mark.afterMarker(1).strip(1);
	return true;
}

bool thematicBreak(Line line) pure @safe
{
	if (line.paragraphOnly || line.indentation > 3)
		return false;
	auto s = line.flushIndent.bytes;
	if (!s.length || (s[0] != '-' && s[0] != '*' && s[0] != '_'))
		return false;
	uint count;
	const mark = s[0];
	foreach (c; s) {
		if (c == mark)
			++count;
		else if (!indentChar(c))
			return false;
	}
	return count >= 3;
}

uint setextLevel(Line line) pure @safe
{
	if (line.paragraphOnly || line.indentation > 3)
		return 0;
	auto s = trimRight(line.flushIndent.bytes);
	if (!s.length || (s[0] != '=' && s[0] != '-'))
		return 0;
	const mark = s[0];
	foreach (c; s)
		if (c != mark)
			return 0;
	return mark == '=' ? 1 : 2;
}

bool atxHeading(Line line, out uint level, out const(char)[] text) pure @safe
{
	if (line.paragraphOnly || line.indentation > 3)
		return false;
	auto s = line.flushIndent.bytes;
	size_t n;
	while (n < s.length && s[n] == '#')
		++n;
	if (n == 0 || n > 6 || (n < s.length && !indentChar(s[n])))
		return false;
	level = cast(uint) n;
	auto body = trimLine(s[n .. $]);
	size_t trailing = body.length;
	while (trailing && body[trailing - 1] == '#')
		--trailing;
	if (trailing < body.length && (trailing == 0 || indentChar(body[trailing - 1])))
		body = trimRight(body[0 .. trailing]);
	text = body;
	return true;
}

struct ListMarker {
	Line content;
	uint start;
	uint contentIndent;
	char symbol;
	bool ordered;
	bool empty;
}

bool listMarker(Line line, out ListMarker result) pure @safe
{
	if (line.paragraphOnly)
		return false;
	const indent = line.indentation;
	if (indent > 3)
		return false;
	auto mark = line.strip(indent);
	auto s = mark.bytes;
	if (!s.length)
		return false;
	uint width, start;
	bool ordered;
	char symbol;
	if (s[0] == '-' || s[0] == '+' || s[0] == '*') {
		width = 1;
		symbol = s[0];
	} else {
		while (width < s.length && width < 10 && s[width] >= '0' && s[width] <= '9') {
			if (width >= 9)
				return false;
			start = start * 10 + cast(uint)(s[width] - '0');
			++width;
		}
		if (!width || width >= s.length || (s[width] != '.' && s[width] != ')'))
			return false;
		symbol = s[width++];
		ordered = true;
	}
	if (width < s.length && !indentChar(s[width]))
		return false;
	auto content = mark.afterMarker(width);
	const empty = content.blank;
	const gap = content.indentation;
	// A blank marker or indentation of five-plus columns uses the
	// one-space padding rule; the remaining spaces form indented code.
	const padding = empty || gap > 4 ? 1 : gap;
	content = content.strip(padding);
	result = ListMarker(content, start, indent + width + padding, symbol, ordered, empty);
	return true;
}

bool sameList(const ref ListMarker a, const ref ListMarker b) pure @safe
{
	return a.ordered == b.ordered && a.symbol == b.symbol;
}

bool taskMarker(ref Line line, out char mark) pure @safe
{
	if (line.indentation > 3 || line.paragraphOnly)
		return false;
	auto inner = line.flushIndent;
	const s = inner.bytes;
	if (s.length < 3 || s[0] != '[' || s[2] != ']' || (s[1] != 'x' && s[1] != 'X'
			&& s[1] != ' ') || (s.length > 3 && !indentChar(s[3])))
		return false;
	mark = s[1];
	line = inner.afterMarker(3).flushIndent;
	line.paragraphOnly = true;
	line.forceText = true;
	return true;
}

/// An allowlisted raw HTML block (`details`/`summary`, CommonMark type 6)
/// starts here; only with the reader allowlist policy enabled.
bool htmlBlock(Line line, bool html) pure @safe
{
	return html && !line.paragraphOnly && line.indentation <= 3
		&& allowedHtmlBlockStart(line.flushIndent.bytes);
}

/// An HTML comment block (CommonMark type 2: `<!--` up to the line that
/// contains `-->`) starts here; hidden by the reader dialect.
bool commentBlock(Line line, bool html) pure @safe
{
	if (!html || line.paragraphOnly || line.indentation > 3)
		return false;
	auto s = line.flushIndent.bytes;
	return s.length >= 4 && s[0 .. 4] == "<!--";
}

/// New blocks that can interrupt an actual paragraph. Lazy lines first
/// need a stricter check at the missing container prefix. A type 6 HTML
/// block interrupts a paragraph when the allowlist is active (`html`).
bool paragraphInterrupt(Line line, bool missingContainer = false, bool html = false) pure @safe
{
	if (line.paragraphOnly)
		return false;
	if (line.blank)
		return true;
	if (line.indentation >= 4)
		return false;
	Line quoted;
	Fence fence;
	uint level;
	const(char)[] text;
	ListMarker list;
	if (quotePrefix(line, quoted) || thematicBreak(line) || atxHeading(line,
			level, text) || openingFence(line, fence) || htmlBlock(line, html)
			|| commentBlock(line, html))
		return true;
	if (listMarker(line, list))
		return missingContainer || (!list.empty && (!list.ordered || list.start == 1));
	return false;
}

/// GitHub alert marker: the first line of a quote is exactly `[!NOTE]`,
/// `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]` or `[!CAUTION]` (any case).
/// Returns the `AlertKind` value, 0 for an ordinary line.
ubyte alertMarker(Line line) pure @safe
{
	if (line.paragraphOnly || line.indentation > 3)
		return 0;
	auto s = trimLine(line.flushIndent.bytes);
	if (s.length < 5 || s[0] != '[' || s[1] != '!' || s[$ - 1] != ']')
		return 0;
	auto name = s[2 .. $ - 1];
	static immutable string[5] names = [
		"note", "tip", "important", "warning", "caution"
	];
	foreach (i, candidate; names) {
		if (name.length != candidate.length)
			continue;
		bool same = true;
		foreach (j, c; name)
			if ((c >= 'A' && c <= 'Z' ? cast(char)(c + 32) : c) != candidate[j]) {
				same = false;
				break;
			}
		if (same)
			return cast(ubyte)(i + 1);
	}
	return 0;
}
