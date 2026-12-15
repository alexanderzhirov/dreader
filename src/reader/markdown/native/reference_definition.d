/// Reference-definition grammar, separate from the owning label index.
/// Fields are borrowed slices of the source; the block parser copies them
/// into ReferenceStore during its collection pass.
module reader.markdown.native.reference_definition;

import reader.markdown.native.reference_labels : labelSpace, maxLabelCharacters;
import reader.markdown.native.sink : asciiPunctuation;
import reader.markdown.unicode : decode;
import core.exception : OutOfMemoryError;
import core.stdc.string : memcpy;

package(reader.markdown):
nothrow:

struct ReferenceDefinition {
	const(char)[] label, destination, title;
}

private bool horizontal(char c) pure @safe
{
	return c == ' ' || c == '\t';
}

private void skipHorizontal(const(char)[] text, ref size_t pos) pure @safe
{
	while (pos < text.length && horizontal(text[pos]))
		++pos;
}

private bool lineEnd(const(char)[] text, size_t pos) pure @safe
{
	return pos == text.length || text[pos] == '\n' || text[pos] == '\r';
}

private size_t afterBreak(const(char)[] text, size_t pos) pure @safe
{
	if (pos == text.length)
		return pos;
	if (text[pos++] == '\r' && pos < text.length && text[pos] == '\n')
		++pos;
	return pos;
}

private bool nextLine(const(char)[] text, ref size_t pos) pure @safe
{
	if (pos == text.length || !lineEnd(text, pos))
		return false;
	pos = afterBreak(text, pos);
	return true;
}

private bool blankAt(const(char)[] text, size_t pos) pure @safe
{
	skipHorizontal(text, pos);
	return lineEnd(text, pos);
}

private bool escapedAt(const(char)[] text, size_t pos) pure @safe
{
	return text[pos] == '\\' && pos + 1 < text.length && asciiPunctuation(text[pos + 1]);
}

private bool scanLabel(const(char)[] text, ref size_t pos, out const(char)[] label)
{
	if (pos >= text.length || text[pos++] != '[')
		return false;
	const start = pos;
	bool content;
	size_t characters;
	while (pos < text.length) {
		if (text[pos] == ']') {
			if (!content)
				return false;
			label = text[start .. pos++];
			return true;
		}
		if (text[pos] == '[')
			return false;
		if (escapedAt(text, pos)) {
			characters += 2;
			if (characters > maxLabelCharacters)
				return false;
			pos += 2;
			content = true;
			continue;
		}
		if (lineEnd(text, pos)) {
			pos = afterBreak(text, pos);
			if (blankAt(text, pos) || ++characters > maxLabelCharacters)
				return false;
			continue;
		}
		auto rest = text[pos .. $];
		uint cp;
		if (!decode(rest, cp) || ++characters > maxLabelCharacters)
			return false;
		content |= !labelSpace(cp);
		pos = text.length - rest.length;
	}
	return false;
}

private bool destination(const(char)[] text, ref size_t pos, out const(char)[] dst)
{
	if (pos == text.length || lineEnd(text, pos))
		return false;
	if (text[pos] == '<') {
		const start = ++pos;
		while (pos < text.length) {
			if (escapedAt(text, pos)) {
				pos += 2;
				continue;
			}
			if (lineEnd(text, pos) || text[pos] == '<')
				return false;
			if (text[pos] == '>') {
				dst = text[start .. pos++];
				return true;
			}
			++pos;
		}
		return false;
	}

	const start = pos;
	size_t depth;
	while (pos < text.length && cast(ubyte) text[pos] > 0x20 && text[pos] != 0x7F) {
		if (escapedAt(text, pos)) {
			pos += 2;
			continue;
		}
		if (text[pos] == '(')
			++depth;
		else if (text[pos] == ')') {
			if (!depth)
				return false;
			--depth;
		}
		++pos;
	}
	if (depth || pos == start)
		return false;
	dst = text[start .. pos];
	return true;
}

private bool scanTitle(const(char)[] text, ref size_t pos, out const(char)[] title)
{
	if (pos == text.length)
		return false;
	const opener = text[pos];
	if (opener != '"' && opener != '\'' && opener != '(')
		return false;
	const char close = opener == '(' ? ')' : opener;
	const start = ++pos;
	while (pos < text.length) {
		if (escapedAt(text, pos)) {
			pos += 2;
			continue;
		}
		if (text[pos] == close) {
			title = text[start .. pos++];
			return true;
		}
		if (opener == '(' && text[pos] == '(')
			return false;
		if (lineEnd(text, pos)) {
			pos = afterBreak(text, pos);
			if (blankAt(text, pos))
				return false;
		} else
			++pos;
	}
	return false;
}

private bool titleAndEnd(const(char)[] text, ref size_t pos, out const(char)[] title)
{
	if (!scanTitle(text, pos, title))
		return false;
	skipHorizontal(text, pos);
	return lineEnd(text, pos);
}

/// Parse at the start of a block from contiguous LF-joined source.
/// The returned byte count includes the terminating newline, when present.
/// A malformed title on a *following* line does not invalidate an otherwise
/// complete definition; one on the destination's own line does.
bool parseDefinition(const(char)[] joined, out ReferenceDefinition definition,
		out size_t consumedBytes)
{
	size_t pos;
	while (pos < joined.length && joined[pos] == ' ' && pos < 4)
		++pos;
	if (pos == 4 || !scanLabel(joined, pos, definition.label)
			|| pos == joined.length || joined[pos++] != ':')
		return false;
	skipHorizontal(joined, pos);
	if (lineEnd(joined, pos)) {
		if (!nextLine(joined, pos))
			return false;
		skipHorizontal(joined, pos);
	}
	if (!destination(joined, pos, definition.destination))
		return false;
	const endDestination = pos;
	skipHorizontal(joined, pos);
	if (!lineEnd(joined, pos)) {
		if (pos == endDestination || !titleAndEnd(joined, pos, definition.title))
			return false;
		consumedBytes = afterBreak(joined, pos);
		return true;
	}

	const bareEnd = afterBreak(joined, pos);
	if (pos < joined.length) {
		pos = bareEnd;
		skipHorizontal(joined, pos);
		const(char)[] title;
		if (titleAndEnd(joined, pos, title)) {
			definition.title = title;
			consumedBytes = afterBreak(joined, pos);
			return true;
		}
	}
	consumedBytes = bareEnd;
	return true;
}

/// Convenience for the common single-line fields (possibly on different
/// lines). For multiline labels and titles use the contiguous overload,
/// since the borrowed fields must not span independently allocated slices.
bool parseDefinition(const(char)[] first, const(char)[] next, const(char)[] third,
		out ReferenceDefinition definition, out uint consumed)
{
	if (next.length == 0 && third.length == 0) {
		size_t bytes;
		if (!parseDefinition(first, definition, bytes))
			return false;
		consumed = 1;
		return true;
	}
	const(char)[][3] lines = [first, next, third];
	// Input is already bounded by the caller's document size.
	if (first.length > 8 * 1024 * 1024
			|| next.length > 8 * 1024 * 1024 - first.length
			|| third.length > 8 * 1024 * 1024 - first.length - next.length)
		return false;
	const total = first.length + next.length + third.length + 2;
	char[] storage;
	try
		storage = new char[total];
	catch (OutOfMemoryError) {
		return false;
	}
	size_t[3] offsets;
	size_t offset;
	foreach (i, line; lines) {
		offsets[i] = offset;
		if (line.length)
			storage[offset .. offset + line.length] = line;
		offset += line.length;
		if (i != 2)
			storage[offset++] = '\n';
	}
	ReferenceDefinition candidate;
	size_t bytes;
	if (!parseDefinition(storage[0 .. total], candidate, bytes))
		return false;

	bool map(const(char)[] field, out const(char)[] original)
	{
		if (!field.length)
			return true;
		const start = cast(size_t)(field.ptr - storage.ptr);
		foreach (i, line; lines) {
			if (start < offsets[i])
				continue;
			const relative = start - offsets[i];
			if (relative <= line.length && field.length <= line.length - relative) {
				original = line[relative .. relative + field.length];
				return true;
			}
		}
		return false;
	}

	if (!map(candidate.label, definition.label) || !map(candidate.destination,
			definition.destination) || !map(candidate.title, definition.title))
		return false;
	foreach (i, line; lines)
		if (bytes > offsets[i])
			consumed = cast(uint) i + 1;
	return consumed != 0;
}
