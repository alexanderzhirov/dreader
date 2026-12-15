// Canonical cache fragment for already-verified HighlightedCode. Both the
// worker and the foreground use the same strict native source validator;
// this module has no QuickJS, pack, or filesystem dependencies.
module pbengine.highlight.cached;

import pbengine.highlight.model : HighlightedCode, HighlightDisposition,
	maxHighlightCodeBytes, maxHighlightMarkupBytes;
import pbengine.highlight.fragment : parseHighlighted;
import pbengine.dom : Document, NodeId, NodeKind, DomNamespace, asciiEqual;
import core.stdc.stdlib : realloc, free;
import core.stdc.string : memcpy;
import std.algorithm.comparison : min, max;

struct HighlightMarkup {
	private char* bytes;
	private size_t length;
	@disable this(this);
	~this() nothrow
	{
		clear();
	}

nothrow:
	const(char)[] text() const
	{
		return bytes is null ? null : bytes[0 .. length];
	}

	void clear()
	{
		free(bytes);
		bytes = null;
		length = 0;
	}
}

private struct Writer {
	char* bytes;
	size_t used, capacity;
	~this() nothrow
	{
		free(bytes);
	}

nothrow:
	bool append(const(char)[] value)
	{
		// One payload byte is reserved for the native media cache envelope.
		enum limit = maxHighlightMarkupBytes - 1;
		if (value.length > limit - used)
			return false;
		const need = used + value.length + 1;
		if (need > capacity) {
			const next = min(limit + 1, max(need, max(cast(size_t) 128, capacity + capacity / 2)));
			auto p = cast(char*) realloc(bytes, next);
			if (p is null)
				return false;
			bytes = p;
			capacity = next;
		}
		if (value.length)
			memcpy(bytes + used, value.ptr, value.length);
		used += value.length;
		bytes[used] = 0;
		return true;
	}

	bool escaped(const(char)[] text)
	{
		size_t start = 0;
		foreach (i, c; text) {
			const(char)[] entity;
			switch (c) {
			case '&':
				entity = "&amp;";
				break;
			case '<':
				entity = "&lt;";
				break;
			case '>':
				entity = "&gt;";
				break;
			case '"':
				entity = "&quot;";
				break;
			default:
				continue;
			}
			if (!append(text[start .. i]) || !append(entity))
				return false;
			start = i + 1;
		}
		return append(text[start .. $]);
	}
}

private bool validClass(const(char)[] classes) pure nothrow @safe
{
	if (!classes.length || classes.length > 256)
		return false;
	bool token;
	foreach (c; classes) {
		if (c == ' ' || c == '\t' || c == '\n' || c == '\r')
			continue;
		if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0'
				&& c <= '9') || c == '_' || c == '-' || c == '+' || c == '#' || c == '.'))
			return false;
		token = true;
	}
	return token;
}

private bool fragment(const Document doc, NodeId root, ref Writer out_, uint depth) nothrow
{
	if (depth > 128)
		return false;
	auto n = doc.node(root);
	if (n is null)
		return false;
	for (NodeId child = n.firstChild; child; child = doc.node(child).nextSibling) {
		auto entry = doc.node(child);
		if (entry is null)
			return false;
		if (entry.kind == NodeKind.text) {
			if (!out_.escaped(doc.text(child)))
				return false;
		} else if (entry.kind == NodeKind.element && entry.namespaceId == DomNamespace.html
				&& asciiEqual(doc.name(child), "span") && entry.attributeCount == 1) {
			auto classes = doc.attribute(child, "class");
			if (!validClass(classes) || !out_.append("<span class=\"")
					|| !out_.escaped(classes) || !out_.append("\">")
					|| !fragment(doc, child, out_, depth + 1) || !out_.append("</span>"))
				return false;
		} else
			return false;
	}
	return true;
}

bool encodeHighlightMarkup(const ref HighlightedCode code, ref HighlightMarkup output) nothrow
{
	if (!code.report.highlighted || !code.code || !code.report.sourceBytes
			|| code.report.sourceBytes > maxHighlightCodeBytes)
		return false;
	auto n = code.document.node(code.code);
	if (n is null || n.kind != NodeKind.element
			|| n.namespaceId != DomNamespace.html || !asciiEqual(code.document.name(code.code),
				"code") || n.attributeCount != 1
			|| code.document.attribute(code.code, "class") != "hljs")
		return false;
	Writer writer;
	if (!fragment(code.document, code.code, writer, 0) || !writer.used)
		return false;
	output.clear();
	output.bytes = writer.bytes;
	output.length = writer.used;
	writer.bytes = null;
	return true;
}

bool decodeHighlightMarkup(const(char)[] markup, const(char)[] exactSource,
		ref HighlightedCode output) nothrow
{
	if (!markup.length || markup.length >= maxHighlightMarkupBytes
			|| !exactSource.length || exactSource.length > maxHighlightCodeBytes)
		return false;
	HighlightedCode candidate;
	if (!parseHighlighted(markup, exactSource, candidate))
		return false;
	candidate.report.disposition = HighlightDisposition.highlighted;
	candidate.report.sourceBytes = exactSource.length;
	output.takeFrom(candidate);
	return true;
}
