// Validate actual highlight.js markup with the native HTML parser. Only
// spans with class attributes and inert text are accepted, and the decoded
// plaintext must equal the original source byte-for-byte.
module pbengine.highlight.fragment;
import core.exception : OutOfMemoryError;
import pbengine.dom : Document, NodeId, NodeKind, DomNamespace, asciiEqual, byteEqual;
import pbengine.html : HtmlDiagnostic, HtmlLimits, parseHtml;
import pbengine.highlight.model;
import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcpy;

package:
nothrow:
private bool nameChar(char c)
{
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
		|| c == '_' || c == '-' || c == '+' || c == '#' || c == '.';
}

bool validLanguage(const(char)[] value)
{
	if (!value.length || value.length >= 96)
		return false;
	foreach (c; value)
		if (!nameChar(c))
			return false;
	return true;
}

private bool classList(const(char)[] classes)
{
	if (!classes.length || classes.length > 256)
		return false;
	bool token;
	foreach (c; classes) {
		if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
			continue;
		}
		if (!nameChar(c))
			return false;
		token = true;
	}
	return token;
}

private bool exactElement(const Document doc, NodeId id, const(char)[] tag)
{
	auto n = doc.node(id);
	return n !is null && n.kind == NodeKind.element
		&& n.namespaceId == DomNamespace.html && asciiEqual(doc.name(id), tag);
}

private bool checkChildren(const Document doc, NodeId root, const(char)[] original,
		ref size_t offset, ref size_t spans, uint depth)
{
	if (depth > 128)
		return false;
	auto n = doc.node(root);
	if (n is null)
		return false;
	for (NodeId child = n.firstChild; child; child = doc.node(child).nextSibling) {
		const auto entry = doc.node(child);
		if (entry.kind == NodeKind.text) {
			auto text = doc.text(child);
			if (offset > original.length || text.length > original.length - offset
					|| !byteEqual(text, original[offset .. offset + text.length]))
				return false;
			offset += text.length;
		} else if (exactElement(doc, child, "span")) {
			if (entry.attributeCount != 1 || !classList(doc.attribute(child, "class")))
				return false;
			if (++spans > 32768 || !checkChildren(doc, child, original, offset, spans, depth + 1))
				return false;
		} else
			return false;
	}
	return true;
}

bool parseHighlighted(const(char)[] markup, const(char)[] source, ref HighlightedCode result)
{
	enum prefix = "<pre><code class=\"hljs\">";
	enum suffix = "</code></pre>";
	if (markup.length > maxHighlightMarkupBytes)
		return false;
	auto bytes = cast(char*) malloc(prefix.length + markup.length + suffix.length);
	if (bytes is null)
		return false;
	scope (exit)
		free(bytes);
	memcpy(bytes, prefix.ptr, prefix.length);
	memcpy(bytes + prefix.length, markup.ptr, markup.length);
	memcpy(bytes + prefix.length + markup.length, suffix.ptr, suffix.length);
	HtmlLimits limits;
	limits.maxDepth = 132;
	limits.maxInputBytes = maxHighlightMarkupBytes + prefix.length + suffix.length;
	HtmlDiagnostic diagnostic;
	if (!parseHtml(bytes[0 .. prefix.length + markup.length + suffix.length],
			result.document, diagnostic, limits) || diagnostic.warnings() != 0)
		return false;
	auto top = result.document.node(result.document.root);
	const pre = top.firstChild;
	if (!exactElement(result.document, pre, "pre") || top.lastChild != pre
			|| result.document.node(pre).attributeCount)
		return false;
	const code = result.document.node(pre).firstChild;
	if (!exactElement(result.document, code, "code")
			|| result.document.node(pre).lastChild != code || result.document.node(code)
				.attributeCount != 1 || result.document.attribute(code, "class") != "hljs")
		return false;
	size_t offset, spans;
	if (!checkChildren(result.document, code, source, offset, spans, 0) || offset != source.length)
		return false;
	result.code = code;
	result.report.spanCount = spans;
	return true;
}

bool makeRaw(const(char)[] source, HighlightDisposition disposition, ref HighlightedCode result)
{
	if (source.length > maxRawCodeBytes)
		return false;
	result.dispose();
	try
		result.document = new Document;
	catch (OutOfMemoryError) {
		return false;
	}
	if (!result.document.initialize())
		return false;
	NodeId pre, code, text;
	if (!result.document.appendNode(NodeKind.element, result.document.root,
			"pre", "", pre) || !result.document.appendNode(NodeKind.element, pre,
			"code", "", code) || !result.document.appendAttribute(code, "class", "hljs"))
		return false;
	if (source.length && !result.document.appendNode(NodeKind.text, code, "", source, text))
		return false;
	result.code = code;
	result.report.sourceBytes = source.length;
	result.report.disposition = disposition;
	return true;
}
