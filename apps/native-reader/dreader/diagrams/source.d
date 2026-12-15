// Exact source of Markdown-generated Mermaid blocks, independent of cache
// and worker. Don't normalize or trim: source bytes are part of the key.
module dreader.diagrams.source;

import pbengine.dom : Document, NodeId, NodeKind, invalidNode, asciiEqual;
import core.exception : OutOfMemoryError;

import reader.native_diagrams : maxDiagramSourceBytes;

enum size_t maxMermaidSourceBytes = maxDiagramSourceBytes;

struct MermaidSource {
	private const(char)[] data;
	const(char)[] text() const nothrow @nogc
	{
		return data;
	}

	void clear() nothrow @nogc
	{
		data = null;
	}
}

bool isMermaidBlock(const Document doc, NodeId id) nothrow @nogc
{
	if (doc is null)
		return false;
	auto node = doc.node(id);
	const(char)[] ignored;
	return node !is null && node.kind == NodeKind.element && asciiEqual(doc.name(id),
			"pre") && doc.getAttribute(id, "data-pb740-mermaid", ignored);
}

size_t countMermaidBlocks(const Document doc) nothrow @nogc
{
	if (doc is null)
		return 0;
	size_t count;
	for (auto id = doc.root; id != invalidNode; id = doc.nextInTree(id))
		if (isMermaidBlock(doc, id))
			++count;
	return count;
}

// The serializer escapes source in a plain <pre>; parseHtml decodes it
// back to text. Any unexpected nested markup is rejected rather than
// producing a key different from the visible document source.
bool extractMermaidSource(const Document doc, NodeId id, ref MermaidSource output) nothrow
{
	if (!isMermaidBlock(doc, id))
		return false;
	size_t total = 0;
	for (NodeId child = doc.node(id).firstChild; child != invalidNode; child = doc.node(child)
			.nextSibling) {
		auto n = doc.node(child);
		if (n.kind != NodeKind.text)
			return false;
		const length = doc.text(child).length;
		if (length > maxMermaidSourceBytes - total)
			return false;
		total += length;
	}
	const(char)[] bytes;
	auto root = doc.node(id);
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
	output.data = bytes;
	return true;
}
