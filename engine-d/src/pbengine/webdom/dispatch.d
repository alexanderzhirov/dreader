// VM-independent bounded DOM operations. Script adapters share this
// dispatcher and the same D-owned Document; no VM-specific ABI.
module pbengine.webdom.dispatch;

import pbengine.dom;
import pbengine.webdom.buffer : DomBuffer;
import pbengine.webdom.geometry;
import pbengine.webdom.tree : nextWithin, validName, textContent, serialize,
	cloneNode, setInnerHtml, createHtmlDocument, createXmlDocument, parseDetachedHtml;
import pbengine.webdom.select : querySelector;
import pbengine.webdom.style : inlineProperty, inlineNames, setInlineProperty, computedProperty;
import core.exception : OutOfMemoryError;
import std.math : isFinite;

private struct HostArgs {
	const(char*)* argv;
	const(size_t)* sizes;
	size_t count;
	const(char)[][] slices;
nothrow:
	const(char)[] at(size_t i)
	{
		return i < count ? (slices !is null ? slices[i] : argv[i][0 .. sizes[i]]) : null;
	}

	bool uintAt(size_t i, out uint result)
	{
		result = 0;
		auto s = at(i);
		if (!s.length || s.length > 10)
			return false;
		foreach (c; s) {
			if (c < '0' || c > '9' || result > (uint.max - cast(uint)(c - '0')) / 10)
				return false;
			result = result * 10 + cast(uint)(c - '0');
		}
		return true;
	}
}

final class DomDispatcher {
	private Document doc;
	private GeometryProvider geometry;
	private DomBuffer result;

	this(Document doc, GeometryProvider geometry = GeometryProvider.init) nothrow @nogc
	{
		this.doc = doc;
		this.geometry = geometry;
	}

	~this() nothrow @nogc
	{
		close();
	}

	void close() nothrow @nogc
	{
		result.dispose();
		doc = null;
		geometry = GeometryProvider.init;
	}

	/// Borrowed UTF-8 response, valid until next call or close.
	bool invoke(const(char)[][] args, out const(char)[] text) nothrow
	{
		return dispatch(HostArgs(null, null, args.length, args), text);
	}

	package bool invokeRaw(size_t argc, const(char*)* argv,
			const(size_t)* lengths, out const(char)[] text) nothrow
	{
		return dispatch(HostArgs(argv, lengths, argc, null), text);
	}

	private bool dispatch(HostArgs args, out const(char)[] text) nothrow
	{
		if (doc is null) {
			text = "D DOM dispatcher closed";
			return false;
		}
		bool success;
		try
			success = handle(args);
		catch (OutOfMemoryError) {
			success = false;
		}
		if (success)
			text = result.text();
		else {
			result.clear();
			auto op = args.at(0);
			const isQuery = byteEqual(op, "query") || byteEqual(op,
					"queryAll") || byteEqual(op, "matches");
			if (result.append("Unsupported, invalid, or failed D DOM operation: ")
					&& result.append(op) && (!isQuery
						|| (result.append(" selector: ") && result.append(args.at(2)))))
				text = result.text();
			else
				text = "D DOM operation failed";
		}
		return success;
	}

nothrow:
	private bool geometryCall(NodeId id, const(char)[] op)
	{
		if (byteEqual(op, "ctm") || byteEqual(op, "screenCtm")) {
			GeometryMatrix m;
			if (geometry.transform is null || !geometry.transform.transform(doc,
					id, byteEqual(op, "screenCtm"), m))
				return false;
			foreach (i, v; [m.a, m.b, m.c, m.d, m.e, m.f])
				if (!isFinite(v) || (i && !result.put(',')) || !result.realNumber(v))
					return false;
			return true;
		}
		const kind = byteEqual(op, "bbox") ? GeometryKind.bounds : byteEqual(op,
				"rect") ? GeometryKind.clientRect : GeometryKind.textLength;
		GeometryRect r;
		if (geometry.query is null || !geometry.query.measure(doc, id, kind, r))
			return false;
		if (kind == GeometryKind.textLength)
			return isFinite(r.width) && r.width >= 0 && result.realNumber(r.width);
		if (r.width < 0 || r.height < 0)
			return false;
		foreach (i, v; [r.x, r.y, r.width, r.height])
			if (!isFinite(v) || (i && !result.put(',')) || !result.realNumber(v))
				return false;
		return true;
	}

	private bool handle(HostArgs a)
	{
		result.clear();
		const op = a.at(0);
		if (byteEqual(op, "root"))
			return a.count == 1 && result.number(doc.root);
		if (byteEqual(op, "createHtmlDoc")) {
			NodeId fresh;
			return a.count == 2 && createHtmlDocument(doc, a.at(1), fresh) && result.number(fresh);
		}
		if (byteEqual(op, "createXmlDoc")) {
			NodeId fresh;
			DomNamespace ns;
			return a.count == 3 && parseNamespace(a.at(1), ns)
				&& createXmlDocument(doc, ns, a.at(2), fresh) && result.number(fresh);
		}
		if (byteEqual(op, "parseHtmlDoc")) {
			NodeId fresh;
			return a.count == 2 && parseDetachedHtml(doc, a.at(1), fresh) && result.number(fresh);
		}
		if (byteEqual(op, "createElement")) {
			DomNamespace ns;
			const name = a.at(3);
			NodeId id, owner;
			return a.count == 4 && a.uintAt(1, owner) && parseNamespace(a.at(2),
					ns) && validName(name) && doc.createNode(NodeKind.element,
					ns, name, "", id, owner) && result.number(id);
		}
		if (byteEqual(op, "createText") || byteEqual(op, "createComment")
				|| byteEqual(op, "createFragment")) {
			NodeId id, owner;
			const kind = byteEqual(op, "createText") ? NodeKind.text
				: byteEqual(op, "createComment") ? NodeKind.comment : NodeKind.fragment;
			return a.count == 3 && a.uintAt(1, owner) && doc.createNode(kind,
					DomNamespace.none, "", a.at(2), id, owner) && result.number(id);
		}

		NodeId id, other, before;
		if (!a.uintAt(1, id))
			return false;
		const n = doc.node(id);
		if (n is null)
			return false;
		if (byteEqual(op, "templateContent")) {
			NodeId fragment;
			return doc.ensureTemplateContent(id, fragment) && result.number(fragment);
		}
		if (byteEqual(op, "kind")) {
			final switch (n.kind) {
			case NodeKind.element:
				return result.number(1);
			case NodeKind.text:
				return result.number(3);
			case NodeKind.comment:
				return result.number(8);
			case NodeKind.document:
				return result.number(9);
			case NodeKind.doctype:
				return result.number(10);
			case NodeKind.fragment:
				return result.number(11);
			}
		}
		if (byteEqual(op, "name"))
			return result.append(doc.name(id));
		if (byteEqual(op, "ns"))
			return result.append(namespaceUri(n.namespaceId));
		if (byteEqual(op, "parent"))
			return result.number(n.parent);
		if (byteEqual(op, "first"))
			return result.number(n.firstChild);
		if (byteEqual(op, "last"))
			return result.number(n.lastChild);
		if (byteEqual(op, "next"))
			return result.number(n.nextSibling);
		if (byteEqual(op, "prev"))
			return result.number(n.previousSibling);
		if (byteEqual(op, "doc")) {
			return result.number(n.ownerDocumentId);
		}
		if (byteEqual(op, "children") || byteEqual(op, "nodes")) {
			bool first = true;
			const all = byteEqual(op, "nodes");
			for (NodeId child = n.firstChild; child; child = all ? nextWithin(doc, child, id) : doc.node(child)
					.nextSibling) {
				if (!first && !result.put(','))
					return false;
				first = false;
				if (!result.number(child))
					return false;
			}
			return true;
		}
		if (byteEqual(op, "insert")) {
			return a.count == 4 && a.uintAt(2, other) && a.uintAt(3, before)
				&& doc.insertBefore(id, other, before);
		}
		if (byteEqual(op, "removeChild")) {
			return a.count == 3 && a.uintAt(2, other) && doc.node(other) !is null
				&& doc.node(other).parent == id && doc.removeNode(other);
		}
		if (byteEqual(op, "remove"))
			return a.count == 2 && doc.removeNode(id);
		if (byteEqual(op, "clone")) {
			NodeId clone;
			return a.count == 3 && cloneNode(doc, id, byteEqual(a.at(2), "1"),
					clone) && result.number(clone);
		}
		if (byteEqual(op, "import")) {
			NodeId clone, owner;
			return a.count == 4 && a.uintAt(2, owner) && cloneNode(doc, id,
					byteEqual(a.at(3), "1"), clone) && doc.adoptNode(owner,
					clone) && result.number(clone);
		}
		if (byteEqual(op, "adopt"))
			return a.count == 3 && a.uintAt(2, other) && doc.adoptNode(other, id);
		if (byteEqual(op, "data"))
			return result.append(doc.text(id));
		if (byteEqual(op, "text"))
			return textContent(doc, id, result);
		if (byteEqual(op, "setText"))
			return a.count == 3 && doc.setTextContent(id, a.at(2));
		if (byteEqual(op, "setInner"))
			return a.count == 3 && setInnerHtml(doc, id, a.at(2));
		if (byteEqual(op, "inner"))
			return serialize(doc, id, true, false, result);
		if (byteEqual(op, "outer"))
			return serialize(doc, id, false, false, result);
		if (byteEqual(op, "xml"))
			return serialize(doc, id, false, true, result);
		if (byteEqual(op, "idQuery")) {
			for (NodeId child = n.firstChild; child; child = nextWithin(doc, child, id)) {
				const(char)[] value;
				if (doc.getAttribute(child, "id", value) && byteEqual(value, a.at(2)))
					return result.number(child);
			}
			return result.number(0);
		}
		if (byteEqual(op, "query") || byteEqual(op, "queryAll") || byteEqual(op, "matches")) {
			return a.count == 3 && querySelector(doc, id, a.at(2), byteEqual(op,
					"queryAll"), byteEqual(op, "matches"), result);
		}
		if (byteEqual(op, "attrs")) {
			for (uint at = n.firstAttribute; at; at = doc.attr(at).nextAttribute) {
				const attr = doc.attr(at);
				if (!result.append(doc.string(attr.name))
						|| !result.put('\0')
						|| !result.append(namespaceUri(attr.namespaceId)) || !result.put('\0'))
					return false;
			}
			return true;
		}
		if (byteEqual(op, "attr") || byteEqual(op, "attrNS")) {
			const(char)[] value;
			bool present;
			if (byteEqual(op, "attrNS")) {
				DomNamespace ns;
				if (a.count != 4 || !parseNamespace(a.at(2), ns))
					return false;
				present = doc.getAttributeNS(id, ns, a.at(3), value);
			} else {
				if (a.count != 3)
					return false;
				present = doc.getAttribute(id, a.at(2), value);
			}
			return present ? result.put('+') && result.append(value) : result.put('-');
		}
		if (byteEqual(op, "setAttr"))
			return a.count == 4 && validName(a.at(2)) && doc.setAttribute(id, a.at(2), a.at(3));
		if (byteEqual(op, "setAttrNS")) {
			DomNamespace ns;
			return a.count == 5 && parseNamespace(a.at(2), ns)
				&& validName(a.at(3)) && doc.setAttributeNS(id, ns, a.at(3), a.at(4));
		}
		if (byteEqual(op, "removeAttr"))
			return a.count == 3 && doc.removeAttribute(id, a.at(2));
		if (byteEqual(op, "removeAttrNS")) {
			DomNamespace ns;
			return a.count == 4 && parseNamespace(a.at(2), ns)
				&& doc.removeAttributeNS(id, ns, a.at(3));
		}
		if (byteEqual(op, "styleGet") || byteEqual(op, "stylePriority"))
			return a.count == 3 && inlineProperty(doc, id, a.at(2), byteEqual(op,
					"stylePriority"), result);
		if (byteEqual(op, "styleNames"))
			return a.count == 2 && inlineNames(doc, id, result);
		if (byteEqual(op, "styleSet"))
			return a.count == 5 && setInlineProperty(doc, id, a.at(2), a.at(3), a.at(4));
		if (byteEqual(op, "computed"))
			return a.count == 3 && computedProperty(doc, id, a.at(2), result);
		if (byteEqual(op, "bbox") || byteEqual(op, "rect") || byteEqual(op,
				"textLength") || byteEqual(op, "ctm") || byteEqual(op, "screenCtm"))
			return a.count == 2 && geometryCall(id, op);
		return false;
	}
}
