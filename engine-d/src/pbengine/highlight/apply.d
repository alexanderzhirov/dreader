// Reusable adapter for existing native Markdown <pre><code> blocks.
// It only accepts plain text content. Verified spans are staged detached;
// original text remains untouched on raw fallback or allocation failure.
module pbengine.highlight.apply;
import pbengine.dom : Document, NodeId, NodeKind, DomNamespace, asciiEqual;
import pbengine.highlight.model;
import pbengine.highlight.session : HighlightSession, HighlightMode;
import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcpy;

private bool white(char c) pure nothrow @safe
{
	return c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\f';
}

private HighlightMode modeFor(const Document doc, NodeId code,
		out const(char)[] language, bool automaticDefault) nothrow
{
	auto list = doc.attribute(code, "class");
	size_t at;
	HighlightMode result = automaticDefault ? HighlightMode.automatic : HighlightMode.plainText;
	while (at < list.length) {
		while (at < list.length && white(list[at]))
			++at;
		auto begin = at;
		while (at < list.length && !white(list[at]))
			++at;
		auto token = list[begin .. at];
		if (asciiEqual(token, "nohighlight") || asciiEqual(token, "no-highlight")
				|| asciiEqual(token, "language-plaintext") || asciiEqual(token, "language-text"))
			return HighlightMode.plainText;
		if (token.length > 9 && asciiEqual(token[0 .. 9], "language-") && language.length == 0) {
			language = token[9 .. $];
			result = HighlightMode.explicitLanguage;
		}
	}
	return result;
}

private bool isCodeBlock(const Document doc, NodeId id) nothrow
{
	auto node = doc.node(id);
	if (node is null || node.kind != NodeKind.element
			|| node.namespaceId != DomNamespace.html || !asciiEqual(doc.name(id), "code"))
		return false;
	auto parent = doc.node(node.parent);
	return parent !is null && parent.kind == NodeKind.element
		&& parent.namespaceId == DomNamespace.html && asciiEqual(doc.name(node.parent), "pre");
}

private bool cloneChildren(const Document source, NodeId parent,
		ref Document target, NodeId stage, uint depth) nothrow
{
	if (depth > 128)
		return false;
	auto node = source.node(parent);
	for (NodeId child = node.firstChild; child; child = source.node(child).nextSibling) {
		auto entry = source.node(child);
		NodeId copied;
		if (entry.kind == NodeKind.text) {
			if (!target.appendNode(NodeKind.text, stage, "", source.text(child), copied))
				return false;
		} else if (entry.kind == NodeKind.element && asciiEqual(source.name(child), "span")) {
			if (!target.appendNode(NodeKind.element, stage, "span", "", copied)
					|| !target.appendAttribute(copied, "class", source.attribute(child, "class"))
					|| !cloneChildren(source, child, target, copied, depth + 1))
				return false;
		} else
			return false;
	}
	return true;
}

bool applyHighlight(ref Document doc, NodeId code, HighlightSession session,
		out HighlightReport report, bool automaticDefault = true) nothrow
{
	if (!isCodeBlock(doc, code)) {
		report.disposition = HighlightDisposition.rawUnsupportedInput;
		return false;
	}
	auto node = doc.node(code);
	size_t size;
	for (NodeId child = node.firstChild; child; child = doc.node(child).nextSibling) {
		if (doc.node(child).kind != NodeKind.text) {
			report.disposition = HighlightDisposition.rawUnsupportedInput;
			return true;
		}
		auto text = doc.text(child);
		if (text.length > maxHighlightCodeBytes - size) {
			report.disposition = HighlightDisposition.rawLimit;
			return true;
		}
		size += text.length;
	}
	const(char)[] language;
	const mode = modeFor(doc, code, language, automaticDefault);
	report.sourceBytes = size;
	if (mode == HighlightMode.plainText) {
		report.disposition = HighlightDisposition.rawDisabled;
		return true;
	}
	auto bytes = cast(char*) malloc(size ? size : 1);
	if (bytes is null) {
		report.disposition = HighlightDisposition.rawLimit;
		return true;
	}
	scope (exit)
		free(bytes);
	size_t offset;
	for (NodeId child = node.firstChild; child; child = doc.node(child).nextSibling) {
		auto text = doc.text(child);
		if (text.length)
			memcpy(bytes + offset, text.ptr, text.length);
		offset += text.length;
	}
	HighlightedCode rendered;
	if (!session.highlight(bytes[0 .. size], rendered, mode, language))
		return false;
	report = rendered.report;
	if (!report.highlighted)
		return true; // original source is still plain text
	if (!report.spanCount)
		return true;
	NodeId staging;
	if (!doc.createNode(NodeKind.fragment, DomNamespace.none, "", "", staging,
			node.ownerDocumentId) || !cloneChildren(rendered.document,
			rendered.code, doc, staging, 0)) {
		report.disposition = HighlightDisposition.rawLimit;
		report.spanCount = 0;
		return true;
	}
	// Inserting a fragment moves already allocated nodes; no new strings.
	return doc.clearChildren(code) && doc.appendChild(code, staging);
}
