/// GFM pipe tables. Table structure is discovered before inline parsing;
/// an escaped pipe is retained for the inline parser (including in code).
module reader.markdown.native.block_tables;

import reader.markdown.events : Align, Block, BlockData;
import reader.markdown.native.sink : Sink;
import reader.markdown.native.block_lines;
import reader.markdown.native.block_syntax : quotePrefix, thematicBreak, ListMarker, listMarker;
import reader.markdown.native.references : ReferenceStore;
import reader.markdown.native.inline : parseInline, tablePipeOffsets;
import reader.markdown.native.inline_storage : InlineArray, Work;
import reader.markdown.diagnostics : error;

package(reader.markdown.native):
nothrow:

enum TableMatch : ubyte {
	no,
	yes,
	limit
}

private bool alignment(const(char)[] part, out Align result) pure @safe
{
	part = trimLine(part);
	if (!part.length)
		return false;
	const left = part[0] == ':';
	const right = part[$ - 1] == ':';
	size_t begin = left ? 1 : 0, end = part.length - (right ? 1 : 0);
	if (begin >= end)
		return false;
	foreach (c; part[begin .. end])
		if (c != '-')
			return false;
	result = left ? (right ? Align.center : Align.left) : (right ? Align.right : Align.unspecified);
	return true;
}

/// MD4C's existing table dialect allows a missing/excess header cell,
/// but the delimiter row itself must have one dash group per column.
/// The pipe is mandatory (without a pipe, dashes are a setext underline).
private const(char)[] delimiterContents(Line line) pure @safe
{
	if (line.paragraphOnly)
		return null;
	auto text = trimLine(line.flushIndent.bytes);
	bool pipe;
	foreach (c; text)
		if (c == '|') {
			pipe = true;
			break;
		}
	if (!pipe)
		return null;
	if (text.length && text[0] == '|')
		text = text[1 .. $];
	if (text.length && text[$ - 1] == '|')
		text = text[0 .. $ - 1];
	return text;
}

uint tableColumnCount(Line line) pure @safe
{
	auto text = delimiterContents(line);
	if (!text.length)
		return 0;
	uint count;
	size_t start;
	Align value;
	for (size_t i = 0; i <= text.length; ++i)
		if (i == text.length || text[i] == '|') {
			if (!alignment(text[start .. i], value))
				return 0;
			++count;
			start = i + 1;
		}
	return count;
}

TableMatch tableDelimiter(Line line, ref WorkspaceArray!Align columns)
{
	const count = tableColumnCount(line);
	if (!count)
		return TableMatch.no;
	if (count > 16_384 || !columns.reserve(count))
		return TableMatch.limit;
	auto text = delimiterContents(line);
	size_t start;
	Align value;
	for (size_t i = 0; i <= text.length; ++i)
		if (i == text.length || text[i] == '|') {
			const valid = alignment(text[start .. i], value);
			assert(valid);
			if (!columns.push(value))
				return TableMatch.limit;
			start = i + 1;
		}
	return TableMatch.yes;
}

private struct Cells {
nothrow:
	private const(char)[] text;
	private InlineArray!uint* cuts;
	private size_t nextCut, cursor;
	private const(char)[] current;
	private bool hasCell;

	this(const(char)[] text, ref InlineArray!uint cuts)
	{
		this.text = text;
		this.cuts = &cuts;
		popFront();
	}

	@property bool empty() const
	{
		return !hasCell;
	}

	@property const(char)[] front() const
	{
		return current;
	}

	void popFront()
	{
		hasCell = false;
		current = null;
		while (cursor < text.length) {
			const end = nextCut < cuts.length ? (*cuts)[nextCut++] : text.length;
			if (end > cursor) {
				current = trimLine(text[cursor .. end]);
				hasCell = true;
			}
			cursor = end < text.length ? end + 1 : end;
			// Adjacent unescaped pipes have no text atom in the existing
			// reader dialect; explicit whitespace gives an empty cell.
			if (hasCell)
				return;
		}
	}
}

/// Table bodies terminate on blank/indented-code/container/thematic-break
/// lines. The reference dialect treats headings/fences in an unbroken
/// table body as row text, not as new blocks.
bool tableBodyLine(Line line) pure @safe
{
	if (line.blank || line.indentation >= 4 || thematicBreak(line))
		return false;
	Line quote;
	ListMarker list;
	return !quotePrefix(line, quote) && !listMarker(line, list);
}

private bool row(Line line, const(Align)[] alignments, bool header, Sink sink, ReferenceStore refs)
{
	if (!sink.openBlock(Block.tr))
		return false;
	auto text = trimLine(line.flushIndent.bytes);
	Work work;
	work.steps = text.length * 96 + 4096;
	InlineArray!uint cuts;
	scope (exit)
		cuts.dispose(work);
	if (!tablePipeOffsets(text, refs, cuts, work))
		return error("Native Markdown table inline complexity or memory limit exceeded");
	auto cells = Cells(text, cuts);
	const cell = header ? Block.th : Block.td;
	foreach (alignment_; alignments) {
		BlockData detail;
		detail.alignment = alignment_;
		if (!sink.openBlock(cell, detail))
			return false;
		if (!cells.empty) {
			if (!parseInline(cells.front, sink, refs))
				return false;
			cells.popFront();
		}
		if (!sink.closeBlock(cell))
			return false;
	}
	return sink.closeBlock(Block.tr);
}

bool emitTable(const(Line)[] lines, const(Align)[] alignments, Sink sink, ReferenceStore refs)
{
	assert(lines.length >= 2);
	if (!sink.openBlock(Block.table) || !sink.openBlock(Block.thead)
			|| !row(lines[0], alignments, true, sink, refs) || !sink.closeBlock(Block.thead))
		return false;
	if (lines.length > 2) {
		if (!sink.openBlock(Block.tbody))
			return false;
		foreach (line; lines[2 .. $])
			if (!row(line, alignments, false, sink, refs))
				return false;
		if (!sink.closeBlock(Block.tbody))
			return false;
	}
	return sink.closeBlock(Block.table);
}
