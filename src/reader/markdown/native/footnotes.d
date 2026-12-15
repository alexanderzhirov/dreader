/// GitHub footnotes in the reader dialect.
///
/// `[^label]: text` at a block start defines a footnote (its first
/// paragraph: the rest of the line and following lazy lines). `[^label]`
/// in text references a defined footnote; numbers follow the order of first
/// references. Definitions are not rendered where they stand: referenced
/// ones are listed after the document, each with a link back to its first
/// reference. Labels match like link labels (Unicode case folding,
/// collapsed whitespace). Undefined `[^label]` stays literal text.
module reader.markdown.native.footnotes;

import reader.markdown.native.reference_labels : normalizeLabel, maxFoldedLabelBytes;
import reader.markdown.native.block_lines : Line, trimLine;

package(reader.markdown):
nothrow:

enum size_t maxFootnotes = 4096;

final class FootnoteStore {
nothrow:
	private const(char)[][string] bodies; // folded label -> definition text
	private uint[string] numbers; // folded label -> assigned number
	private string[] ordered; // folded labels in number order

	private static bool fold(const(char)[] label, out string key)
	{
		char[maxFoldedLabelBytes] storage;
		size_t written;
		if (!label.length || !normalizeLabel(label, storage, written) || !written)
			return false;
		try
			key = storage[0 .. written].idup;
		catch (Exception)
			return false;
		return true;
	}

	/// First definition wins. `text` must outlive the parse (source slice
	/// or owned copy).
	void define(const(char)[] label, const(char)[] text)
	{
		string key;
		if (!fold(label, key) || key in bodies || bodies.length >= maxFootnotes)
			return;
		try
			bodies[key] = text;
		catch (Exception) {
		}
	}

	bool defined(const(char)[] label)
	{
		string key;
		return fold(label, key) && (key in bodies) !is null;
	}

	/// Number of a defined footnote, assigned at its first reference.
	uint reference(const(char)[] label, out bool first)
	{
		string key;
		if (!fold(label, key) || (key in bodies) is null)
			return 0;
		if (auto known = key in numbers)
			return *known;
		if (ordered.length >= maxFootnotes)
			return 0;
		first = true;
		try {
			ordered ~= key;
			numbers[key] = cast(uint) ordered.length;
		} catch (Exception)
			return 0;
		return cast(uint) ordered.length;
	}

	@property size_t referenced() const
	{
		return ordered.length;
	}

	const(char)[] body(size_t index)
	{
		return bodies[ordered[index]];
	}
}

/// `[^label]:` at the start of `line` (indentation at most 3). On success
/// `label` and the rest of the line (`text`, trimmed) are slices of it.
bool footnoteDefinition(Line line, out const(char)[] label, out const(char)[] text) pure @safe
{
	if (line.paragraphOnly || line.indentation > 3)
		return false;
	auto s = line.flushIndent.bytes;
	if (s.length < 5 || s[0] != '[' || s[1] != '^')
		return false;
	size_t i = 2;
	while (i < s.length && s[i] != ']') {
		if (s[i] == '[' || s[i] == ' ' || s[i] == '\t' || i - 2 >= 999)
			return false;
		++i;
	}
	if (i == 2 || i + 1 >= s.length || s[i + 1] != ':')
		return false;
	label = s[2 .. i];
	text = trimLine(s[i + 2 .. $]);
	return true;
}

/// Inline `[^label]` at `s[0]`: the label slice and total length, or 0.
size_t footnoteReference(const(char)[] s, out const(char)[] label) pure @safe
{
	if (s.length < 4 || s[0] != '[' || s[1] != '^')
		return 0;
	size_t i = 2;
	while (i < s.length && s[i] != ']') {
		if (s[i] == '[' || s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || i - 2 >= 999)
			return 0;
		++i;
	}
	if (i == 2 || i >= s.length)
		return 0;
	label = s[2 .. i];
	return i + 1;
}
