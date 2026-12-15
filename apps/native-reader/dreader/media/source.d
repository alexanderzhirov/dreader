// Exact UTF-8 source extraction for local Markdown media markers.
// This module never reads cache files or executes a renderer.
module dreader.media.source;

import pbengine.dom : Document, NodeId, NodeKind, DomNamespace, asciiEqual, byteEqual;
import reader.native_media : MediaKind, MediaSpec;
import core.exception : OutOfMemoryError;

private enum size_t maxSourceBytes = 256 * 1024;
private enum size_t maxLanguageBytes = 95;

bool mediaKind(const Document doc, NodeId id, out MediaKind kind) nothrow @nogc
{
	if (doc is null)
		return false;
	auto node = doc.node(id);
	if (node is null || node.kind != NodeKind.element || node.namespaceId != DomNamespace.html)
		return false;
	const(char)[] ignored;
	if (asciiEqual(doc.name(id), "code") && doc.getAttribute(id, "data-pb740-math-inline", ignored)) {
		kind = MediaKind.inlineMath;
		return true;
	}
	if (!asciiEqual(doc.name(id), "pre"))
		return false;
	const chart = doc.getAttribute(id, "data-pb740-chart", ignored);
	const math = doc.getAttribute(id, "data-pb740-math", ignored);
	const highlight = doc.getAttribute(id, "data-pb740-highlight", ignored);
	const drawio = doc.getAttribute(id, "data-pb740-drawio", ignored);
	if (cast(uint) chart + cast(uint) math + cast(uint) highlight + cast(uint) drawio != 1)
		return false;
	kind = chart ? MediaKind.chart : math ? MediaKind.math : drawio
		? MediaKind.drawio : MediaKind.highlight;
	return true;
}

size_t countMediaBlocks(const Document doc, MediaKind kind) nothrow @nogc
{
	if (doc is null)
		return 0;
	size_t count;
	for (NodeId id = doc.root; id; id = doc.nextInTree(id)) {
		MediaKind found;
		if (mediaKind(doc, id, found) && found == kind)
			++count;
	}
	return count;
}

struct MediaSource {
	private const(char)[] bytes;
	private const(char)[] languageBytes;
	private NodeId root;
	private bool display;

nothrow @nogc:
	@property const(char)[] text() const
	{
		return bytes;
	}

	@property const(char)[] language() const
	{
		return languageBytes;
	}

	@property NodeId textRoot() const
	{
		return root;
	}

	@property bool displayMath() const
	{
		return display;
	}

	void clear()
	{
		bytes = null;
		languageBytes = null;
		root = 0;
		display = false;
	}
}

private bool classSpace(char c) pure nothrow @nogc @safe
{
	return c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\f';
}

private bool validLanguage(const(char)[] value) pure nothrow @nogc @safe
{
	if (!value.length || value.length > maxLanguageBytes)
		return false;
	foreach (c; value)
		if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0'
				&& c <= '9') || c == '_' || c == '-' || c == '+' || c == '#' || c == '.'))
			return false;
	return true;
}

private bool codeLanguage(const Document doc, NodeId id, out const(char)[] language) nothrow @nogc
{
	auto classes = doc.attribute(id, "class");
	while (classes.length) {
		while (classes.length && classSpace(classes[0]))
			classes = classes[1 .. $];
		size_t n;
		while (n < classes.length && !classSpace(classes[n]))
			++n;
		const token = classes[0 .. n];
		if (token.length > 9 && byteEqual(token[0 .. 9], "language-")) {
			if (language.length)
				return false;
			language = token[9 .. $];
		}
		classes = classes[n .. $];
	}
	return validLanguage(language);
}

// Chart/math pre has plain text children. Highlight pre has exactly one code
// child with an explicit language class and plain text children. Reject
// unexpected markup rather than keying a transformed source.
bool extractMediaSource(const Document doc, NodeId id, ref MediaSource outSource) nothrow
{
	MediaKind kind;
	if (!mediaKind(doc, id, kind))
		return false;
	auto textRoot = id;
	const(char)[] language;
	if (kind == MediaKind.highlight) {
		const parent = doc.node(id);
		textRoot = parent.firstChild;
		auto code = doc.node(textRoot);
		if (code is null || parent.lastChild != textRoot || code.kind != NodeKind.element
				|| code.namespaceId != DomNamespace.html || !asciiEqual(doc.name(textRoot),
					"code") || !codeLanguage(doc, textRoot, language))
			return false;
	}
	size_t total;
	for (NodeId child = doc.node(textRoot).firstChild; child; child = doc.node(child).nextSibling) {
		if (doc.node(child).kind != NodeKind.text)
			return false;
		const len = doc.text(child).length;
		if (len > maxSourceBytes - total)
			return false;
		total += len;
	}
	if ((kind == MediaKind.math || kind == MediaKind.inlineMath) && total > 64 * 1024)
		return false;
	const(char)[] bytes;
	auto root = doc.node(textRoot);
	if (root.firstChild && root.firstChild == root.lastChild) {
		// GC owns the underlying DOM storage. No duplication on each paint;
		// subsequent DOM growth cannot invalidate this retained slice.
		bytes = doc.text(root.firstChild);
	} else if (total) {
		char[] joined;
		try {
			joined = new char[total];
		} catch (OutOfMemoryError) {
			return false;
		}
		size_t offset;
		for (NodeId child = root.firstChild; child; child = doc.node(child).nextSibling) {
			const text = doc.text(child);
			joined[offset .. offset + text.length] = text;
			offset += text.length;
		}
		bytes = joined;
	}
	outSource.clear();
	outSource.bytes = bytes;
	outSource.root = textRoot;
	outSource.languageBytes = language;
	if (kind == MediaKind.inlineMath) {
		const(char)[] ignored;
		outSource.display = doc.getAttribute(id, "data-pb740-math-display", ignored);
	}
	return true;
}
