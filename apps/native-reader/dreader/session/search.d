// Bounded Unicode-substring search over actual ordinary section DOM text.
// Streaming KMP keeps matches across inline spans, but never joins separate
// block/cell/diagram boundaries. Simple Unicode lowercase (no transliteration).
module dreader.session.search;

import md = reader.markdown;
import pbengine.dom : Document, DocumentView, NodeId, NodeKind, asciiEqual;
import pbengine.html : HtmlDiagnostic;
import reader.markdown.unicode : decode, lower;
import dreader.session.text : parseSection, searchableElement, textBoundary, textWhitespace;
import core.exception : OutOfMemoryError;

enum size_t maxSearchHits = 4096, maxSearchScalars = 1024, maxSearchQueryBytes = 4096;
enum SearchError : ubyte {
	none,
	invalidQuery,
	limit,
	allocation,
	sectionParse,
	invalidText
}

struct SearchHit {
	ulong contentHash;
	size_t section;
	NodeId node;
	size_t byteOffset;
	NodeId endNode;
	size_t endByteOffset; // exclusive; may be in a different inline text node
}
/// Bounded GC result collection. Reuse allocated capacity across queries.
final class SearchResults {
	private SearchHit[] items;
	private size_t used, capacity;
	bool truncated;
	SearchError error;
	size_t errorSection;
nothrow:
	@property const(SearchHit)[] hits() const
	{
		return items[0 .. used];
	}

	@property size_t count() const
	{
		return used;
	}

	void clear()
	{
		used = capacity = 0;
		truncated = false;
		error = SearchError.none;
		errorSection = 0;
	}

	private bool prepare(size_t limit)
	{
		try {
			if (items.length < limit)
				items.length = limit;
		} catch (OutOfMemoryError) {
			return false;
		}
		capacity = limit;
		return true;
	}

	private bool append(SearchHit hit) @nogc
	{
		if (used == capacity) {
			truncated = true;
			return false;
		}
		items[used++] = hit;
		return true;
	}
}

private final class Pattern {
	uint[maxSearchScalars] scalars;
	size_t[maxSearchScalars] prefix;
	size_t length;
nothrow @nogc:
	bool prepare(const(char)[] input)
	{
		if (!input.length || input.length > maxSearchQueryBytes)
			return false;
		bool pendingSpace = false;
		while (input.length) {
			uint cp;
			if (!decode(input, cp) || !cp)
				return false;
			if (textWhitespace(cp)) {
				pendingSpace = length != 0;
				continue;
			}
			if (pendingSpace) {
				if (length == scalars.length)
					return false;
				scalars[length++] = 0x20;
				pendingSpace = false;
			}
			if (length == scalars.length)
				return false;
			scalars[length++] = lower(cp);
		}
		if (!length)
			return false;
		size_t k = 0;
		foreach (i; 1 .. length) {
			while (k && scalars[k] != scalars[i])
				k = prefix[k - 1];
			if (scalars[k] == scalars[i])
				++k;
			prefix[i] = k;
		}
		return true;
	}
}

private struct Origin {
	NodeId node;
	size_t start, end;
}

private final class Matcher {
	private Pattern pattern;
	private SearchResults output;

	this(Pattern pattern, SearchResults output, ulong contentHash) nothrow
	{
		this.pattern = pattern;
		this.output = output;
		this.contentHash = contentHash;
	}

	ulong contentHash;
	size_t section, sequence, matched;
	bool lastSpace = true;
	Origin[maxSearchScalars] origins;
nothrow @nogc:
	void boundary()
	{
		matched = sequence = 0;
		lastSpace = true;
	}

	void add(uint cp, Origin origin)
	{
		if (textWhitespace(cp)) {
			if (lastSpace)
				return;
			cp = 0x20;
			lastSpace = true;
		} else {
			lastSpace = false;
			cp = lower(cp);
		}
		const n = pattern.length;
		origins[sequence % n] = origin;
		++sequence;
		while (matched && pattern.scalars[matched] != cp)
			matched = pattern.prefix[matched - 1];
		if (pattern.scalars[matched] == cp)
			++matched;
		if (matched == n) {
			const first = origins[(sequence - n) % n];
			// Query is trimmed, so a match can't begin/end at our
			// synthetic line separator; require actual UTF-8 origins.
			if (first.node && origin.node)
				output.append(SearchHit(contentHash, section, first.node,
						first.start, origin.node, origin.end));
			matched = pattern.prefix[n - 1];
		}
	}

	bool visit(const Document doc, NodeId id, uint depth)
	{
		if (output.truncated)
			return true;
		if (depth > 256)
			return false;
		auto n = doc.node(id);
		if (n is null)
			return false;
		if (n.kind == NodeKind.text) {
			const text = doc.text(id);
			const(char)[] remaining = text;
			while (remaining.length && !output.truncated) {
				const start = text.length - remaining.length;
				uint cp;
				if (!decode(remaining, cp))
					return false;
				add(cp, Origin(id, start, text.length - remaining.length));
			}
			return true;
		}
		if (n.kind != NodeKind.element && n.kind != NodeKind.document)
			return true;
		if (n.kind == NodeKind.element && !searchableElement(doc, id)) {
			boundary();
			return true;
		}
		const tag = doc.name(id);
		if (asciiEqual(tag, "br")) {
			add(0x20, Origin.init);
			return true;
		}
		const block = textBoundary(tag);
		if (block)
			boundary();
		for (NodeId child = n.firstChild; child && !output.truncated; child = doc.node(child)
				.nextSibling)
			if (!visit(doc, child, depth + 1))
				return false;
		if (block)
			boundary();
		return true;
	}
}

bool searchDocument(const md.Document document, const(char)[] query, SearchResults output,
		size_t limit = 256, const Document reusedTree = null, size_t reusedSection = size_t.max) nothrow
{
	if (output is null)
		return false;
	output.clear();
	if (document is null) {
		output.error = SearchError.sectionParse;
		return false;
	}
	if (!limit || limit > maxSearchHits) {
		output.error = SearchError.limit;
		return false;
	}
	Pattern pattern;
	Matcher matcher;
	try {
		pattern = new Pattern;
		matcher = new Matcher(pattern, output, document.contentHash);
	} catch (OutOfMemoryError) {
		output.error = SearchError.allocation;
		return false;
	}
	if (!pattern.prepare(query)) {
		output.error = SearchError.invalidQuery;
		return false;
	}
	if (!output.prepare(limit)) {
		output.error = SearchError.allocation;
		return false;
	}
	foreach (section; 0 .. document.sectionCount) {
		if (output.truncated)
			break;
		matcher.section = section;
		matcher.boundary();
		// The current section is already the exact immutable DOM; avoid
		// parsing it again for each user search. All other sections remain
		// lazy and temporary, no offscreen tree/index cache.
		Document temporary;
		DocumentView tree;
		if (reusedTree !is null && section == reusedSection)
			tree = reusedTree;
		if (tree.get is null) {
			HtmlDiagnostic diagnostic;
			if (!parseSection(document, section, temporary, diagnostic)) {
				output.used = 0;
				output.error = SearchError.sectionParse;
				output.errorSection = section;
				return false;
			}
			tree = temporary;
		}
		if (!matcher.visit(tree.get, tree.get.root, 0)) {
			output.used = 0;
			output.error = SearchError.invalidText;
			output.errorSection = section;
			return false;
		}
	}
	return true;
}
