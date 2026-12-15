/// Independent line-oriented block parser. Discovery of each container is
/// separate from emission: a list gathers bounded borrowed line views, then
/// computes its own tight/loose status before entering the shared model.
module reader.markdown.native.blocks;

import reader.markdown.events : Block, Text, Align, BlockData;
import reader.markdown.native.sink : Sink;
import reader.markdown.native.references : ReferenceStore, ReferenceDefinition, parseDefinition;
import reader.markdown.native.inline : parseInline;
import reader.markdown.native.block_lines;
import reader.markdown.native.block_syntax;
import reader.markdown.native.block_tables;
import reader.markdown.native.block_laziness : LazyTail;
import reader.markdown.native.footnotes : footnoteDefinition;
import reader.markdown.buffer : TextBuffer;
import reader.markdown.diagnostics : error;
import std.algorithm.comparison : max, min;

package(reader.markdown):
nothrow:

private enum Pass : ubyte {
	collect, // discover references in the entire block structure
	emit, // serialize through the shared model
	probe // inspect direct child boundaries to determine list looseness
}

private struct Item {
	size_t begin, end;
	BlockData detail;
}

private enum size_t maxBlockWork = 128 * 1024 * 1024;

bool parseBlocks(const(char)[] input, Sink sink, ReferenceStore refs, bool collect)
{
	auto parser = new Parser(sink, refs, input);
	parser.workspace.remainingWork = max(cast(size_t) 1_000_000,
			min(maxBlockWork, input.length * 32 + 1024));
	LineBuffer lines;
	lines.init(parser.workspace);
	if (!splitLines(input, lines))
		return error("Native Markdown line workspace exceeds memory limit");
	bool ignored;
	return parser.range(lines.items, 0, false, collect ? Pass.collect : Pass.emit, ignored);
}

private final class Parser {
nothrow:
	Sink sink;
	ReferenceStore refs;
	LineWorkspace workspace;
	private const(char)[] source;
	private bool html; // raw HTML allowlist policy of this parse

	this(Sink sink, ReferenceStore refs, const(char)[] source)
	{
		this.sink = sink;
		this.refs = refs;
		this.source = source;
		html = sink.context.htmlAllowlist;
	}

	// Only top-level ATX/setext headings can start new sections. Their
	// physical line views still borrow the original unmodified source.
	private size_t headingOffset(Line line, uint depth, uint level) const
	{
		if (depth || !level || level > 2)
			return size_t.max;
		// The parser strips the UTF-8 BOM, but Document.sourceBytes retains it.
		return sink.context.doc.sourceBytes - source.length + cast(size_t)(
				line.bytes.ptr - source.ptr);
	}

	private bool visit(size_t count = 1)
	{
		if (workspace.visit(count))
			return true;
		return error("Native Markdown block parsing exceeds work limit");
	}

	private bool push(ref LineBuffer buffer, Line line)
	{
		if (buffer.push(line))
			return true;
		return error("Native Markdown line workspace exceeds memory limit");
	}

	/// Append indentation exactly as the reference block dialect specifies:
	/// convert initial tabs to spaces after removing container/fence padding;
	/// preserve all bytes from the first non-indentation character onward.
	private bool codeLine(Line line, uint removed)
	{
		line = line.strip(removed);
		const indent = line.indentation;
		enum spaces = "                                                                ";
		uint pending = indent;
		while (pending) {
			const n = min(pending, cast(uint) spaces.length);
			if (!sink.text(Text.code, spaces[0 .. n]))
				return false;
			pending -= n;
		}
		auto body = line.strip(indent).bytes;
		return (!body.length || sink.text(Text.code, body)) && sink.text(Text.code, "\n");
	}

	private bool fenced(const(Line)[] lines, ref size_t index, const ref Fence fence, Pass pass)
	{
		if (pass == Pass.emit && !sink.openCode(fence.language, fence.marker))
			return false;
		++index;
		while (index < lines.length) {
			if (!visit())
				return false;
			const line = lines[index];
			if (!line.keptInFence && closingFence(line, fence)) {
				++index;
				break;
			}
			// A kept line already lost its indentation: keep what is left.
			if (pass == Pass.emit && !codeLine(line, line.keptInFence ? 0 : fence.indent))
				return false;
			++index;
		}
		return pass != Pass.emit || sink.closeBlock(Block.code);
	}

	private bool indented(const(Line)[] lines, ref size_t index, Pass pass)
	{
		const start = index;
		size_t j = index, last = index;
		while (j < lines.length && (lines[j].blank || (!lines[j].paragraphOnly
				&& lines[j].indentation >= 4))) {
			if (!visit())
				return false;
			if (!lines[j].blank)
				last = j + 1;
			++j;
		}
		// Interior blank code lines are preserved; trailing blank lines
		// belong to the containing block sequence, not the code.
		index = last;
		if (pass != Pass.emit)
			return true;
		if (!sink.openCode(null, 0))
			return false;
		foreach (line; lines[start .. last])
			if (!codeLine(line, 4))
				return false;
		return sink.closeBlock(Block.code);
	}

	/// An allowlisted raw HTML block runs to the next blank line (CommonMark
	/// type 6). Its lines are raw HTML text: the model re-serializes
	/// allowlisted tags and escapes everything else.
	private bool rawHtml(const(Line)[] lines, ref size_t index, Pass pass)
	{
		const start = index;
		while (index < lines.length && !lines[index].blank) {
			if (!visit())
				return false;
			++index;
		}
		if (pass != Pass.emit)
			return true;
		if (!sink.openBlock(Block.html))
			return false;
		foreach (line; lines[start .. index])
			if (!sink.text(Text.html, line.flushIndent.bytes) || !sink.text(Text.html, "\n"))
				return false;
		return sink.closeBlock(Block.html);
	}

	/// An HTML comment block runs to the line containing `-->` (or the end
	/// of its container) and produces no output.
	private void hiddenComment(const(Line)[] lines, ref size_t index)
	{
		while (index < lines.length) {
			const bytes = lines[index++].bytes;
			foreach (k; 0 .. bytes.length >= 3 ? bytes.length - 2 : 0)
				if (bytes[k] == '-' && bytes[k + 1] == '-' && bytes[k + 2] == '>')
					return;
		}
	}

	/// A GitHub footnote definition and its lazy continuation lines. The
	/// collecting pass stores it; it is listed after the document instead.
	private bool footnote(const(Line)[] lines, ref size_t index,
			const(char)[] label, const(char)[] first, Pass pass)
	{
		const start = index++;
		while (index < lines.length && !lines[index].blank
				&& !paragraphInterrupt(lines[index], false, html)) {
			const(char)[] l, t;
			if (footnoteDefinition(lines[index], l, t))
				break;
			if (!visit())
				return false;
			++index;
		}
		if (pass != Pass.collect)
			return true;
		if (index == start + 1) {
			refs.footnotes.define(label, first);
			return true;
		}
		TextBuffer joined;
		scope (exit)
			joined.dispose();
		joined.put(first);
		foreach (line; lines[start + 1 .. index]) {
			joined.put('\n');
			joined.put(trimLine(line.flushIndent.bytes));
		}
		if (joined.failed)
			return error("Native Markdown footnote exceeds memory limit");
		try
			refs.footnotes.define(label, joined.bytes.idup);
		catch (Exception)
			return error("Native Markdown footnote exceeds memory limit");
		return true;
	}

	private bool heading(uint level, const(char)[] body, Line physical, uint depth, Pass pass)
	{
		if (pass != Pass.emit)
			return true;
		BlockData detail;
		detail.level = level;
		detail.sourceOffset = headingOffset(physical, depth, level);
		return sink.openBlock(Block.heading, detail) && parseInline(body, sink,
				refs) && sink.closeBlock(Block.heading);
	}

	private bool inlineLines(const(Line)[] lines, Block block, bool tight,
			Pass pass, uint depth, uint level = 0)
	{
		if (pass != Pass.emit)
			return true;
		assert(lines.length != 0);
		BlockData detail;
		detail.level = level;
		detail.sourceOffset = headingOffset(lines[0], depth, level);
		const wrapped = block != Block.paragraph || !tight;
		if (wrapped && !sink.openBlock(block, detail))
			return false;

		bool ok;
		if (lines.length == 1) {
			ok = parseInline(trimRight(lines[0].flushIndent.bytes), sink, refs);
		} else {
			TextBuffer joined;
			scope (exit)
				joined.dispose();
			foreach (i, line; lines) {
				auto body = line.flushIndent.bytes;
				if (!visit(body.length + 1))
					return false;
				if (i + 1 == lines.length)
					body = trimRight(body);
				joined.put(body);
				if (i + 1 < lines.length)
					joined.put('\n');
			}
			ok = !joined.failed && parseInline(joined.bytes, sink, refs);
		}
		return ok && (!wrapped || sink.closeBlock(block));
	}

	/// Reference definitions are recognized at paragraph boundaries only.
	/// Build one contiguous candidate for a run of possible definitions;
	/// the fields are borrowed, and the collecting index copies them.
	private bool references(const(Line)[] lines, ref size_t index, Pass pass)
	{
		const line = lines[index];
		if (line.paragraphOnly || line.indentation > 3)
			return true;
		auto start = line.flushIndent.bytes;
		if (!start.length || start[0] != '[')
			return true;
		TextBuffer joined;
		scope (exit)
			joined.dispose();
		size_t end = index;
		while (end < lines.length) {
			auto content = lines[end].flushIndent.bytes;
			if (!visit(content.length + 1))
				return false;
			joined.put(content);
			joined.put('\n');
			if (joined.failed)
				return error("Native Markdown reference candidate exceeds memory limit");
			++end;
		}
		auto remaining = joined.bytes;
		while (remaining.length && index < end) {
			ReferenceDefinition definition;
			size_t consumed;
			if (!parseDefinition(remaining, definition, consumed))
				break;
			if (!consumed || consumed > remaining.length)
				return false;
			if (pass == Pass.collect && !refs.add(definition.label,
					definition.destination, definition.title))
				return error("Native Markdown reference index exceeds limits");
			size_t consumedLines;
			foreach (c; remaining[0 .. consumed])
				if (c == '\n')
					++consumedLines;
			if (!consumedLines || consumedLines > end - index)
				return false;
			index += consumedLines;
			remaining = remaining[consumed .. $];
		}
		return true;
	}

	private bool quote(const(Line)[] lines, ref size_t index, uint depth, Pass pass)
	{
		LineBuffer children;
		children.init(workspace);
		LazyTail tail;
		tail.html = html;
		while (index < lines.length) {
			if (!visit())
				return false;
			Line child;
			if (quotePrefix(lines[index], child)) {
				// An explicitly prefixed empty line belongs to the quote.
			} else {
				if (lines[index].blank || !tail.paragraph
						|| paragraphInterrupt(lines[index], true, html))
					break;
				child = lines[index];
				child.paragraphOnly = true;
			}
			if (!push(children, child))
				return false;
			if (!tail.add(child))
				return error("Native Markdown block nesting exceeds 64 levels");
			++index;
		}
		if (pass == Pass.probe)
			return true;
		// A GitHub alert's marker line becomes the quote's kind, not text.
		BlockData detail;
		auto content = children.items;
		if (html && content.length)
			detail.alert = alertMarker(content[0]);
		if (detail.alert)
			content = content[1 .. $];
		if (pass == Pass.emit && !sink.openBlock(Block.quote, detail))
			return false;
		bool ignored;
		if (!range(content, depth + 1, false, pass, ignored))
			return false;
		return pass != Pass.emit || sink.closeBlock(Block.quote);
	}

	/// Reader dialect: an open fence in a list item keeps lines that lost
	/// the item's indentation (typically pasted program output) when its
	/// closing fence follows at the item's own level. The search keeps the
	/// CommonMark result instead at another fence-shaped line, a list
	/// marker that lost the indentation (a following item would otherwise
	/// become code), a lazy line, or after `maxFenceLookahead` lines.
	/// `scanned` counts the inspected lines for the work limit.
	private static bool fenceResumes(const(Line)[] lines, size_t from,
			uint indent, const ref LazyTail tail, out size_t closing, out size_t scanned)
	{
		enum size_t maxFenceLookahead = 1024;
		foreach (j; from .. min(lines.length, from + maxFenceLookahead)) {
			++scanned;
			const line = lines[j];
			if (line.blank || line.keptInFence)
				continue;
			if (line.paragraphOnly)
				return false;
			if (tail.closesFence(line, indent)) {
				closing = j;
				return true;
			}
			Fence other;
			ListMarker marker;
			const flush = line.flushIndent;
			if (openingFence(flush, other))
				return false;
			if (!tail.fenceContent(line, indent) && !thematicBreak(flush)
					&& listMarker(flush, marker))
				return false;
		}
		return false;
	}

	/// A list partitions items using the content indentation of each item,
	/// not the indentation of the marker alone. Its own kind and delimiter
	/// determine whether a following marker belongs to the same list.
	private bool list(const(Line)[] lines, ref size_t index, uint depth,
			const ref ListMarker first, Pass pass)
	{
		LineBuffer children;
		children.init(workspace);
		WorkspaceArray!Item items;
		items.init(workspace);
		bool loose;
		while (index < lines.length) {
			if (!visit())
				return false;
			ListMarker marker;
			if (thematicBreak(lines[index]) || !listMarker(lines[index],
					marker) || !sameList(first, marker))
				break;
			Item item;
			item.begin = children.length;
			auto content = marker.content;
			char mark;
			if (taskMarker(content, mark)) {
				item.detail.isTask = true;
				item.detail.taskMark = mark;
			}
			if (!push(children, content))
				return false;
			bool hasContent = !content.blank;
			LazyTail tail;
			tail.html = html;
			if (!tail.add(content))
				return error("Native Markdown block nesting exceeds 64 levels");
			++index;
			size_t keptUntil; // index of a found closing fence (reader dialect)

			while (index < lines.length) {
				if (!visit())
					return false;
				Line line = lines[index];
				if (line.blank) {
					size_t next = index + 1;
					while (next < lines.length && lines[next].blank) {
						if (!visit())
							return false;
						++next;
					}
					// An open fenced block in list containers owns blank
					// lines even when the next nonblank line loses its
					// indentation. For a fence inside a quote, the quote
					// prefix itself must remain explicit.
					if (tail.openFenceWithoutQuote) {
						foreach (blank; lines[index .. next]) {
							const child = blank.strip(marker.contentIndent);
							if (!push(children, child) || !tail.add(child))
								return false;
						}
						index = next;
						continue;
					}
					// Blank lines separating blocks inside an item only
					// belong to that item when content indentation resumes.
					// An initially empty item cannot acquire its first
					// paragraph/code block across a blank line.
					if (next < lines.length && hasContent && !lines[next].paragraphOnly
							&& lines[next].indentation >= marker.contentIndent) {
						foreach (blank; lines[index .. next])
							if (!push(children, blank.strip(marker.contentIndent)))
								return false;
						if (!tail.add(Line.init))
							return false;
						index = next;
						continue;
					}
					ListMarker after;
					if (next < lines.length && !thematicBreak(lines[next])
							&& listMarker(lines[next], after) && sameList(first, after)) {
						loose = true;
						index = next;
					}
					break;
				}
				bool kept = line.keptInFence;
				if (!kept && html && !line.paragraphOnly && tail.openFenceWithoutQuote
						&& !tail.fenceContent(line, marker.contentIndent)) {
					if (index >= keptUntil) {
						size_t closing, scanned;
						const found = fenceResumes(lines, index,
								marker.contentIndent, tail, closing, scanned);
						if (!visit(scanned))
							return false;
						if (found)
							keptUntil = closing;
					}
					kept = index < keptUntil;
				}
				if (kept) {
					// Remove the item's indentation only where it exists.
					if (line.indentation >= marker.contentIndent)
						line = line.strip(marker.contentIndent);
					line.keptInFence = true;
				} else if (!line.paragraphOnly && line.indentation >= marker.contentIndent) {
					line = line.strip(marker.contentIndent);
				} else {
					if (!tail.paragraph || paragraphInterrupt(line, true, html))
						break;
					line.paragraphOnly = true;
				}
				if (!push(children, line))
					return false;
				if (!tail.add(line))
					return error("Native Markdown block nesting exceeds 64 levels");
				hasContent = true;
				++index;
			}

			item.end = children.length;
			if (!items.push(item))
				return error("Native Markdown list workspace exceeds memory limit");
			// If the next line is a child-indented marker, the inner loop
			// already consumed it; only a sibling can begin another item.
		}
		if (pass == Pass.probe)
			return true;
		if (pass == Pass.emit && !loose) {
			foreach (const ref item; items.items) {
				bool internalBlank;
				if (!range(children.items[item.begin .. item.end], depth + 1,
						false, Pass.probe, internalBlank))
					return false;
				if (internalBlank) {
					loose = true;
					break;
				}
			}
		}

		const kind = first.ordered ? Block.ol : Block.ul;
		BlockData detail;
		detail.start = first.start;
		if (pass == Pass.emit && !sink.openBlock(kind, detail))
			return false;
		foreach (ref item; items.items) {
			if (pass == Pass.emit && !sink.openBlock(Block.li, item.detail))
				return false;
			bool ignored;
			if (!range(children.items[item.begin .. item.end], depth + 1, !loose, pass, ignored))
				return false;
			if (pass == Pass.emit && !sink.closeBlock(Block.li))
				return false;
		}
		return pass != Pass.emit || sink.closeBlock(kind);
	}

	private bool range(const(Line)[] lines, uint depth, bool tight, Pass pass, out bool loose)
	{
		if (depth >= maxBlockDepth)
			return error("Native Markdown block nesting exceeds 64 levels");
		bool previousBlock, gap, forcedParagraph;
		size_t i;
		while (i < lines.length) {
			if (!visit())
				return false;
			Line line = lines[i];
			if (forcedParagraph) {
				line.paragraphOnly = true;
				line.forceText = true;
				forcedParagraph = false;
			}
			if (line.blank) {
				gap |= previousBlock;
				++i;
				continue;
			}

			if (gap && previousBlock)
				loose = true;
			previousBlock = true;
			gap = false;

			Line quoted;
			Fence fence;
			ListMarker marker;
			uint level;
			const(char)[] title;
			if (!line.paragraphOnly && line.indentation >= 4) {
				if (!indented(lines, i, pass))
					return false;
				continue;
			}
			if (quotePrefix(line, quoted)) {
				if (!quote(lines, i, depth, pass))
					return false;
				continue;
			}
			if (thematicBreak(line)) {
				if (pass == Pass.emit && (!sink.openBlock(Block.hr) || !sink.closeBlock(Block.hr)))
					return false;
				++i;
				continue;
			}
			if (atxHeading(line, level, title)) {
				if (!heading(level, title, line, depth, pass))
					return false;
				++i;
				continue;
			}
			if (openingFence(line, fence)) {
				if (!fenced(lines, i, fence, pass))
					return false;
				continue;
			}
			if (listMarker(line, marker)) {
				if (!list(lines, i, depth, marker, pass))
					return false;
				continue;
			}
			if (htmlBlock(line, html)) {
				if (!rawHtml(lines, i, pass))
					return false;
				continue;
			}
			if (commentBlock(line, html)) {
				hiddenComment(lines, i);
				continue;
			}
			const(char)[] noteLabel, noteText;
			if (html && refs.footnotes !is null && footnoteDefinition(line, noteLabel, noteText)) {
				if (!footnote(lines, i, noteLabel, noteText, pass))
					return false;
				continue;
			}

			if (i + 1 < lines.length && (!line.paragraphOnly || line.forceText)) {
				WorkspaceArray!Align alignments;
				alignments.init(workspace);
				const match = tableDelimiter(lines[i + 1], alignments);
				if (match == TableMatch.limit)
					return error("Native Markdown table exceeds column/workspace limits");
				if (match == TableMatch.yes) {
					size_t end = i + 2;
					while (end < lines.length && tableBodyLine(lines[end])) {
						if (!visit())
							return false;
						++end;
					}
					if (pass == Pass.emit && !emitTable(lines[i .. end],
							alignments.items, sink, refs))
						return false;
					i = end;
					continue;
				}
			}

			// Paragraphs greedily retain ordinary continuation lines.
			// A setext underline can end a multi-line heading before the
			// general thematic/list interruption rules are consulted.
			size_t end = i + 1;
			level = 0;
			while (end < lines.length && !lines[end].blank) {
				if (!visit())
					return false;
				level = setextLevel(lines[end]);
				if (level || paragraphInterrupt(lines[end], false, html))
					break;
				++end;
			}
			// Link definitions are stripped *after* discovering the
			// paragraph boundary. This preserves non-interrupting ordered
			// markers and indented continuation lines as ordinary prose,
			// and keeps a definition-looking table heading literal.
			size_t content = i;
			if (!line.paragraphOnly && !references(lines[0 .. end], content, pass))
				return false;
			if (content == end) {
				// An underline cannot turn an entirely removed definition
				// paragraph into a heading; it starts ordinary prose
				// instead, and may itself subsequently become a heading.
				forcedParagraph = level != 0;
				i = end;
				continue;
			}
			if (!inlineLines(lines[content .. end], level ? Block.heading
					: Block.paragraph, tight, pass, depth, level))
				return false;
			i = end + (level ? 1 : 0);
		}
		return true;
	}
}
