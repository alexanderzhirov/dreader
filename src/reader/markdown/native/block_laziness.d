/// Lightweight tail recognizer used while discovering container boundaries.
/// It matches inner prefixes at their original indentation columns, since
/// a paragraph can continue lazily through several missing prefixes, but
/// fenced code, tables and other blocks cannot.
module reader.markdown.native.block_laziness;

import reader.markdown.native.block_lines;
import reader.markdown.native.block_syntax;
import reader.markdown.native.block_tables : tableColumnCount, tableBodyLine;

package(reader.markdown.native):
nothrow:

private enum PrefixKind : ubyte {
	quote,
	item
}

private struct Prefix {
	PrefixKind kind;
	uint indent; // for a list item, relative content indentation
}

struct LazyTail {
nothrow:
	private Prefix[maxBlockDepth] prefixes;
	private uint depth, paragraphLines;
	private Fence verbatim;
	private bool table;
	private bool htmlLines; // inside an allowlisted raw HTML block
	/// Raw HTML allowlist policy of this parse (see `htmlBlock`).
	bool html;

	@property bool paragraph() const
	{
		return paragraphLines != 0;
	}

	@property bool openFenceWithoutQuote() const
	{
		if (!verbatim.marker)
			return false;
		foreach (p; prefixes[0 .. depth])
			if (p.kind == PrefixKind.quote)
				return false;
		return true;
	}

	/// Whether `line`, `outer` columns of an enclosing item removed, keeps
	/// the indentation of every open inner list item. Only an item-only
	/// chain qualifies (see `openFenceWithoutQuote`).
	private bool itemContent(ref Line line, uint outer) const
	{
		if (line.indentation < outer)
			return false;
		line = line.strip(outer);
		foreach (p; prefixes[0 .. depth]) {
			if (p.kind != PrefixKind.item || line.indentation < p.indent)
				return false;
			line = line.strip(p.indent);
		}
		return true;
	}
	/// A nonblank `line` stays inside the open fence by indentation alone.
	bool fenceContent(Line line, uint outer) const
	{
		return itemContent(line, outer);
	}
	/// `line` closes the open fence at its own item level.
	bool closesFence(Line line, uint outer) const
	{
		return openFenceWithoutQuote && itemContent(line, outer) && closingFence(line, verbatim);
	}

	private void resetBlock()
	{
		paragraphLines = 0;
		verbatim = Fence.init;
		table = false;
		htmlLines = false;
	}

	private void continued()
	{
		if (paragraphLines != uint.max)
			++paragraphLines;
	}

	private bool push(Prefix p)
	{
		if (depth == maxBlockDepth)
			return false;
		prefixes[depth++] = p;
		return true;
	}

	bool add(Line line)
	{
		// Kept fence content never changes the open block structure.
		if (line.keptInFence)
			return true;
		if (line.paragraphOnly) {
			continued();
			return true;
		}

		Line leaf = line;
		uint matched;
		// Match the deepest known container prefixes before looking for
		// new block starts. Blank lines are allowed inside a list item,
		// but a missing quote marker is still a quote boundary.
		while (matched < depth) {
			const prefix = prefixes[matched];
			if (prefix.kind == PrefixKind.quote) {
				Line child;
				if (!quotePrefix(leaf, child))
					break;
				leaf = child;
			} else {
				if (!leaf.blank && leaf.indentation < prefix.indent)
					break;
				leaf = leaf.strip(prefix.indent);
			}
			++matched;
		}
		if (matched < depth) {
			if (paragraph && !leaf.blank && !paragraphInterrupt(leaf, true, html)) {
				continued();
				return true;
			}
			depth = matched;
			resetBlock();
		}

		if (verbatim.marker) {
			if (closingFence(leaf, verbatim))
				verbatim = Fence.init;
			return true;
		}
		if (table) {
			if (tableBodyLine(leaf))
				return true;
			table = false;
		}
		if (leaf.blank) {
			paragraphLines = 0;
			htmlLines = false;
			return true;
		}
		// An HTML block runs to the next blank line; it is not a paragraph.
		if (htmlLines)
			return true;
		if (paragraph) {
			if (setextLevel(leaf)) {
				paragraphLines = 0;
				return true;
			}
			if (paragraphLines == 1 && tableColumnCount(leaf)) {
				paragraphLines = 0;
				table = true;
				return true;
			}
			if (!paragraphInterrupt(leaf, false, html)) {
				continued();
				return true;
			}
			paragraphLines = 0;
		}

		// Introduce explicit new inner containers. Syntax inside a
		// verbatim block is never examined as a list/quote marker.
		while (!leaf.blank) {
			Line child;
			ListMarker list;
			if (quotePrefix(leaf, child)) {
				if (!push(Prefix(PrefixKind.quote, 0)))
					return false;
				leaf = child;
				continue;
			}
			if (!thematicBreak(leaf) && listMarker(leaf, list)) {
				if (!push(Prefix(PrefixKind.item, list.contentIndent)))
					return false;
				leaf = list.content;
				char task;
				if (taskMarker(leaf, task)) {
					paragraphLines = 1;
					return true;
				}
				continue;
			}
			break;
		}

		if (leaf.blank)
			return true;
		Fence next;
		uint level;
		const(char)[] heading;
		if (openingFence(leaf, next)) {
			verbatim = next;
			return true;
		}
		if (thematicBreak(leaf) || atxHeading(leaf, level, heading) || leaf.indentation >= 4)
			return true;
		if (htmlBlock(leaf, html)) {
			htmlLines = true;
			return true;
		}
		paragraphLines = 1;
		return true;
	}
}
