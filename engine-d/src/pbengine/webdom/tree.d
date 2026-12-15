// DOM serialization, text content and actual fragment insertion/cloning.
module pbengine.webdom.tree;

import pbengine.dom;
import pbengine.html : parseHtml, HtmlDiagnostic, HtmlLimits;
import pbengine.webdom.buffer : DomBuffer;
import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcpy;

package NodeId nextWithin(const Document doc, NodeId current, NodeId root) nothrow @nogc
{
	auto n = doc.node(current);
	if (n is null)
		return invalidNode;
	if (n.firstChild)
		return n.firstChild;
	while (current != root && n !is null) {
		if (n.nextSibling)
			return n.nextSibling;
		current = n.parent;
		n = doc.node(current);
	}
	return invalidNode;
}

package bool validName(const(char)[] name) nothrow
{
	if (!name.length || name.length > 1024)
		return false;
	foreach (i, c; name) {
		const a = cast(ubyte) c;
		const asciiLetter = a >= 'a' && a <= 'z' || a >= 'A' && a <= 'Z';
		if (!(asciiLetter || a >= 128 || a == '_' || a == ':' || i && (a >= '0'
				&& a <= '9' || a == '-' || a == '.')))
			return false;
	}
	return true;
}

package bool textContent(const Document doc, NodeId id, ref DomBuffer outText) nothrow
{
	const n = doc.node(id);
	if (n is null)
		return false;
	if (n.kind == NodeKind.text || n.kind == NodeKind.comment)
		return outText.append(doc.text(id));
	for (NodeId child = n.firstChild; child; child = nextWithin(doc, child, id))
		if (doc.node(child).kind == NodeKind.text && !outText.append(doc.text(child)))
			return false;
	return true;
}

private bool escape(ref DomBuffer outText, const(char)[] text, bool attribute) nothrow
{
	foreach (c; text) {
		switch (c) {
		case '&':
			if (!outText.append("&amp;"))
				return false;
			break;
		case '<':
			if (!outText.append("&lt;"))
				return false;
			break;
		case '>':
			if (!outText.append("&gt;"))
				return false;
			break;
		case '"':
			if (!(attribute ? outText.append("&quot;") : outText.put(c)))
				return false;
			break;
		default:
			if (!outText.put(c))
				return false;
			break;
		}
	}
	return true;
}

private bool htmlVoid(const(char)[] tag) nothrow
{
	foreach (candidate; [
		"area", "base", "br", "col", "embed", "hr", "img", "input", "link",
		"meta", "param", "source", "track", "wbr"
	])
		if (byteEqual(tag, candidate))
			return true;
	return false;
}

private bool serializeNode(const Document doc, NodeId id, ref DomBuffer target,
		bool xml, DomNamespace parentNs, uint depth) nothrow
{
	if (depth > 512)
		return false;
	const n = doc.node(id);
	if (n is null)
		return false;
	final switch (n.kind) {
	case NodeKind.text:
		if (!xml && n.parent && doc.node(n.parent)
				.namespaceId == DomNamespace.html && (byteEqual(doc.name(n.parent),
					"script") || byteEqual(doc.name(n.parent), "style")))
			return target.append(doc.text(id));
		return escape(target, doc.text(id), false);
	case NodeKind.comment:
		return target.append("<!--")
			&& target.append(doc.text(id)) && target.append("-->");
	case NodeKind.doctype:
		return target.append("<!DOCTYPE ")
			&& target.append(doc.text(id)) && target.put('>');
	case NodeKind.document:
	case NodeKind.fragment:
		for (NodeId child = n.firstChild; child; child = doc.node(child).nextSibling)
			if (!serializeNode(doc, child, target, xml, DomNamespace.none, depth + 1))
				return false;
		return true;
	case NodeKind.element:
		const tag = doc.name(id);
		if (!target.put('<') || !target.append(tag))
			return false;
		const ns = n.namespaceId;
		const(char)[] ignored;
		if (xml && ns != parentNs && !doc.getAttribute(id, "xmlns", ignored))
			if (!target.append(" xmlns=\"")
					|| !target.append(namespaceUri(ns)) || !target.put('"'))
				return false;
		for (uint at = n.firstAttribute; at; at = doc.attr(at).nextAttribute) {
			const a = doc.attr(at);
			if (!target.put(' ') || !target.append(doc.string(a.name))
					|| !target.append("=\"") || !escape(target,
						doc.string(a.value), true) || !target.put('"'))
				return false;
		}
		const childrenRoot = n.templateContentId ? doc.node(n.templateContentId) : n;
		if (xml && !childrenRoot.firstChild)
			return target.append("/>");
		if (!target.put('>'))
			return false;
		if (!xml && ns == DomNamespace.html && htmlVoid(tag))
			return true;
		for (NodeId child = childrenRoot.firstChild; child; child = doc.node(child).nextSibling)
			if (!serializeNode(doc, child, target, xml, ns, depth + 1))
				return false;
		return target.append("</") && target.append(tag) && target.put('>');
	}
}

package bool serialize(const Document doc, NodeId id, bool childrenOnly,
		bool xml, ref DomBuffer target) nothrow
{
	const n = doc.node(id);
	if (n is null)
		return false;
	if (!childrenOnly)
		return serializeNode(doc, id, target, xml, DomNamespace.none, 0);
	for (NodeId child = n.firstChild; child; child = doc.node(child).nextSibling)
		if (!serializeNode(doc, child, target, xml, n.namespaceId, 0))
			return false;
	return true;
}

// Independent temporary source is needed for same-document cloning:
// mutation may grow the target's string storage and invalidate old slices.
private bool appendCopy(const Document source, NodeId sourceId, ref Document target,
		bool deep, DomNamespace inherited, ref NodeId result, uint depth) nothrow
{
	if (depth > 512)
		return false;
	const n = source.node(sourceId);
	if (n is null || n.kind == NodeKind.document)
		return false;
	const kind = n.kind;
	DomNamespace ns = n.namespaceId;
	if (kind == NodeKind.element && inherited == DomNamespace.svg && ns == DomNamespace.html)
		ns = DomNamespace.svg;

	// The caller may provide the same arena as both source and target.
	// Copy the names/data/attribute values before any allocating mutation.
	DomBuffer storage;
	scope (exit)
		storage.dispose();
	const name = source.name(sourceId);
	const data = source.text(sourceId);
	const nlen = name.length;
	if (!storage.append(name) || !storage.append(data))
		return false;
	const bytes = storage.text();
	if (!target.createNode(kind, ns, bytes[0 .. nlen], bytes[nlen .. $], result,
			&source is &target ? n.ownerDocumentId : target.root))
		return false;
	for (uint at = source.node(sourceId).firstAttribute; at;) {
		const a = source.attr(at);
		const next = a.nextAttribute;
		const attrNs = a.namespaceId;
		auto key = source.string(a.name);
		auto value = source.string(a.value);
		const keyLength = key.length;
		storage.clear();
		if (!storage.append(key) || !storage.append(value))
			return false;
		auto copied = storage.text();
		if (!target.setAttributeNS(result, attrNs, copied[0 .. keyLength], copied[keyLength .. $]))
			return false;
		at = next;
	}
	if (!deep)
		return true;
	const templateContent = source.node(sourceId).templateContentId;
	NodeId copyParent = result;
	if (templateContent && !target.ensureTemplateContent(result, copyParent))
		return false;
	const inheritedNs = ns == DomNamespace.svg
		&& asciiEqual(source.name(sourceId), "foreignObject") ? DomNamespace.html : ns;
	for (NodeId child = source.node(templateContent ? templateContent : sourceId).firstChild;
			child;) {
		const next = source.node(child).nextSibling;
		NodeId newChild;
		if (!appendCopy(source, child, target, true, inheritedNs, newChild,
				depth + 1) || !target.appendChild(copyParent, newChild))
			return false;
		child = next;
	}
	return true;
}

package bool cloneNode(ref Document doc, NodeId id, bool deep, out NodeId result) nothrow
{
	return appendCopy(doc, id, doc, deep, DomNamespace.none, result, 0);
}

package bool setInnerHtml(ref Document doc, NodeId id, const(char)[] html) nothrow
{
	const n = doc.node(id);
	if (n is null || (n.kind != NodeKind.element && n.kind != NodeKind.fragment))
		return false;
	const ns = n.namespaceId;
	Document local;
	scope (exit)
		local = null;
	HtmlDiagnostic issue;
	if (!parseHtml(html, local, issue))
		return false;
	// Stage children in a detached container; the visible tree is unchanged
	// on parse/allocation errors. Preserve context namespace for SVG markup.
	NodeId staging;
	if (!doc.createNode(NodeKind.fragment, DomNamespace.none, "", "", staging, n.ownerDocumentId))
		return false;
	for (NodeId child = local.node(local.root).firstChild; child; child = local.node(child)
			.nextSibling) {
		NodeId imported;
		if (!appendCopy(local, child, doc, true, ns, imported, 0)
				|| !doc.appendChild(staging, imported))
			return false;
	}
	if (!doc.clearChildren(id))
		return false;
	while (doc.node(staging).firstChild)
		if (!doc.appendChild(id, doc.node(staging).firstChild))
			return false;
	return true;
}

package bool createHtmlDocument(ref Document doc, const(char)[] title, out NodeId result) nothrow
{
	NodeId html, head, body;
	if (!doc.createNode(NodeKind.document, DomNamespace.none, "", "text/html",
			result) || !doc.appendNode(NodeKind.element, result, "html", "",
			html) || !doc.appendNode(NodeKind.element, html, "head", "",
			head) || !doc.appendNode(NodeKind.element, html, "body", "", body))
		return false;
	if (title.length) {
		NodeId label, text;
		if (!doc.appendNode(NodeKind.element, head, "title", "", label)
				|| !doc.appendNode(NodeKind.text, label, "", title, text))
			return false;
	}
	return true;
}

package bool createXmlDocument(ref Document doc, DomNamespace ns,
		const(char)[] name, out NodeId result) nothrow
{
	if (!doc.createNode(NodeKind.document, DomNamespace.none, "", "application/xml", result))
		return false;
	if (!name.length)
		return true;
	NodeId element;
	return validName(name) && doc.createNode(NodeKind.element, ns, name, "",
			element, result) && doc.appendChild(result, element);
}

package bool parseDetachedHtml(ref Document doc, const(char)[] input, out NodeId result) nothrow
{
	Document parsed;
	scope (exit)
		parsed = null;
	HtmlDiagnostic issue;
	if (!parseHtml(input, parsed, issue))
		return false;
	if (!doc.createNode(NodeKind.document, DomNamespace.none, "", "text/html", result))
		return false;
	NodeId rootHtml = invalidNode;
	for (NodeId c = parsed.node(parsed.root).firstChild; c; c = parsed.node(c).nextSibling)
		if (parsed.node(c).kind == NodeKind.element && asciiEqual(parsed.name(c), "html")) {
			rootHtml = c;
			break;
		}
	NodeId html, head, body;
	if (rootHtml) {
		if (!appendCopy(parsed, rootHtml, doc, true, DomNamespace.none, html,
				0) || !doc.appendChild(result, html))
			return false;
	} else if (!doc.appendNode(NodeKind.element, result, "html", "", html))
		return false;
	for (NodeId c = doc.node(html).firstChild; c; c = doc.node(c).nextSibling)
		if (doc.node(c).kind == NodeKind.element) {
			if (asciiEqual(doc.name(c), "head"))
				head = c;
			if (asciiEqual(doc.name(c), "body"))
				body = c;
		}
	if (!rootHtml) {
		for (NodeId c = parsed.node(parsed.root).firstChild; c; c = parsed.node(c).nextSibling) {
			const n = parsed.node(c);
			if (n.kind == NodeKind.element && asciiEqual(parsed.name(c), "head")) {
				if (!appendCopy(parsed, c, doc, true, DomNamespace.none, head,
						0) || !doc.appendChild(html, head))
					return false;
			} else if (n.kind == NodeKind.element && asciiEqual(parsed.name(c), "body")) {
				if (!appendCopy(parsed, c, doc, true, DomNamespace.none, body,
						0) || !doc.appendChild(html, body))
					return false;
			}
		}
	}
	if (!head) {
		if (!doc.createNode(NodeKind.element, DomNamespace.html, "head", "",
				head, result) || !doc.insertBefore(html, head, doc.node(html).firstChild))
			return false;
	}
	if (!body && !doc.appendNode(NodeKind.element, html, "body", "", body))
		return false;
	if (!rootHtml) {
		for (NodeId c = parsed.node(parsed.root).firstChild; c; c = parsed.node(c).nextSibling) {
			const n = parsed.node(c);
			if (n.kind == NodeKind.element && (asciiEqual(parsed.name(c),
					"head") || asciiEqual(parsed.name(c), "body")))
				continue;
			NodeId copy;
			if (!appendCopy(parsed, c, doc, true, DomNamespace.none, copy, 0))
				return false;
			if (n.kind == NodeKind.doctype) {
				if (!doc.insertBefore(result, copy, html))
					return false;
			} else if (!doc.appendChild(body, copy))
				return false;
		}
	}
	return true;
}
