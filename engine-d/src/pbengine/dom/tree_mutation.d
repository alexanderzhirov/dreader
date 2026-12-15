/// Structural operations of a Document: node creation, insertion,
/// removal, adoption between documents and text content.
module pbengine.dom.tree_mutation;

package(pbengine.dom):

mixin template TreeMutation() {
	import pbengine.dom.types : NodeId, NodeKind, Node, TextRef, DomFailure, invalidNode;
	import pbengine.dom.namespaces : DomNamespace, svgTagCase;
	import pbengine.dom.ascii : asciiEqual;
	import pbengine.dom.storage : reserve;

	// Create a detached stable node. A caller may later insert/reparent it
	// without changing its handle. All strings belong to this document.
	bool createNode(NodeKind kind, DomNamespace ns, const(char)[] nodeName,
			const(char)[] data, out NodeId result, NodeId owner = invalidNode) nothrow
	{
		result = invalidNode;
		failure = DomFailure.none;
		if (!owner)
			owner = root;
		if (kind > NodeKind.fragment || (kind != NodeKind.document
				&& (node(owner) is null || node(owner).kind != NodeKind.document))
				|| aliasesStrings(nodeName) || aliasesStrings(data)
				|| (kind == NodeKind.element && nodeName.length == 0)
				|| (kind != NodeKind.element && ns != DomNamespace.none)) {
			failure = DomFailure.invalid;
			return false;
		}
		if (nodesUsed >= limits.maxNodes) {
			failure = DomFailure.nodeLimit;
			return false;
		}
		const required = nodesUsed + 1;
		if (!reserve(nodes, required, limits.maxNodes, failure, DomFailure.nodeLimit))
			return false;
		Node newNode;
		newNode.kind = kind;
		newNode.ownerDocumentId = kind == NodeKind.document ? invalidNode : owner;
		newNode.namespaceId = ns;
		const oldBytes = bytesUsed;
		if (!store(nodeName, ns == DomNamespace.html, newNode.name)
				|| !store(data, false, newNode.data)) {
			bytesUsed = oldBytes;
			return false;
		}
		nodes[nodesUsed] = newNode;
		nodesUsed = result = required;
		return true;
	}

	bool removeNode(NodeId id) nothrow @nogc
	{
		failure = DomFailure.none;
		if (node(id) is null || node(id).kind == NodeKind.document) {
			failure = DomFailure.invalid;
			return false;
		}
		auto n = &nodes[id - 1];
		if (!n.parent)
			return true;
		auto p = &nodes[n.parent - 1];
		if (n.previousSibling)
			nodes[n.previousSibling - 1].nextSibling = n.nextSibling;
		else
			p.firstChild = n.nextSibling;
		if (n.nextSibling)
			nodes[n.nextSibling - 1].previousSibling = n.previousSibling;
		else
			p.lastChild = n.previousSibling;
		n.parent = n.previousSibling = n.nextSibling = invalidNode;
		return true;
	}

	bool adoptNode(NodeId owner, NodeId id) nothrow @nogc
	{
		const n = node(id);
		const target = node(owner);
		if (n is null || n.kind == NodeKind.document || target is null
				|| target.kind != NodeKind.document) {
			failure = DomFailure.invalid;
			return false;
		}
		if (!removeNode(id))
			return false;
		NodeId current = id;
		while (current) {
			nodes[current - 1].ownerDocumentId = owner;
			if (node(current).firstChild) {
				current = node(current).firstChild;
				continue;
			}
			while (current != id && !node(current).nextSibling)
				current = node(current).parent;
			current = current == id ? invalidNode : node(current).nextSibling;
		}
		return true;
	}

	bool insertBefore(NodeId parent, NodeId id, NodeId before = invalidNode) nothrow @nogc
	{
		failure = DomFailure.none;
		auto p = node(parent);
		auto n = node(id);
		auto b = node(before);
		if (p is null || n is null || n.kind == NodeKind.document || parent == id
				|| (p.kind != NodeKind.document && p.kind != NodeKind.element
					&& p.kind != NodeKind.fragment) || (before && (b is null || b.parent != parent))) {
			failure = DomFailure.invalid;
			return false;
		}
		for (auto ancestor = parent; ancestor; ancestor = node(ancestor).parent)
			if (ancestor == id) {
				failure = DomFailure.invalid;
				return false;
			}
		if (before == id)
			return true;
		if (n.kind == NodeKind.fragment) {
			// A DocumentFragment is a real container; insertion moves its
			// children, retaining the fragment handle as an empty container.
			while (node(id).firstChild)
				if (!insertBefore(parent, node(id).firstChild, before))
					return false;
			return true;
		}
		const newOwner = p.kind == NodeKind.document ? parent : p.ownerDocumentId;
		if (n.ownerDocumentId != newOwner) {
			if (!adoptNode(newOwner, id))
				return false;
		} else if (!removeNode(id))
			return false;
		auto writableParent = &nodes[parent - 1];
		auto writableNode = &nodes[id - 1];
		writableNode.parent = parent;
		writableNode.nextSibling = before;
		writableNode.previousSibling = before ? nodes[before - 1].previousSibling
			: writableParent.lastChild;
		if (writableNode.previousSibling)
			nodes[writableNode.previousSibling - 1].nextSibling = id;
		else
			writableParent.firstChild = id;
		if (before)
			nodes[before - 1].previousSibling = id;
		else
			writableParent.lastChild = id;
		return true;
	}

	bool appendChild(NodeId parent, NodeId id) nothrow @nogc
	{
		return insertBefore(parent, id);
	}

	// Append in parse order, inheriting foreign namespaces. Explicit DOM
	// creation uses createNode() and does not infer SVG from a tag name.
	bool appendNode(NodeKind kind, NodeId parent, const(char)[] nodeName,
			const(char)[] data, out NodeId result) nothrow
	{
		result = invalidNode;
		auto p = node(parent);
		if (p is null || (p.kind != NodeKind.document && p.kind != NodeKind.element
				&& p.kind != NodeKind.fragment)) {
			failure = DomFailure.invalid;
			return false;
		}
		auto ns = DomNamespace.none;
		if (kind == NodeKind.element) {
			ns = p.kind == NodeKind.element ? p.namespaceId : DomNamespace.html;
			if (ns == DomNamespace.svg && asciiEqual(name(parent), "foreignObject"))
				ns = DomNamespace.html;
			if (asciiEqual(nodeName, "svg"))
				ns = DomNamespace.svg;
			else if (asciiEqual(nodeName, "math"))
				ns = DomNamespace.mathml;
		}
		if (ns == DomNamespace.svg)
			nodeName = svgTagCase(nodeName);
		if (!createNode(kind, ns, nodeName, data, result,
				p.kind == NodeKind.document ? parent : p.ownerDocumentId))
			return false;
		return appendChild(parent, result);
	}

	bool setText(NodeId id, const(char)[] value) nothrow
	{
		failure = DomFailure.none;
		auto n = node(id);
		if (n is null || (n.kind != NodeKind.text && n.kind != NodeKind.comment)
				|| aliasesStrings(value)) {
			failure = DomFailure.invalid;
			return false;
		}
		TextRef stored;
		if (!store(value, false, stored))
			return false;
		nodes[id - 1].data = stored;
		return true;
	}

	bool clearChildren(NodeId id) nothrow @nogc
	{
		auto n = node(id);
		if (n is null || (n.kind != NodeKind.document && n.kind != NodeKind.element
				&& n.kind != NodeKind.fragment)) {
			failure = DomFailure.invalid;
			return false;
		}
		while (nodes[id - 1].firstChild)
			if (!removeNode(nodes[id - 1].firstChild))
				return false;
		return true;
	}

	bool setTextContent(NodeId id, const(char)[] value) nothrow
	{
		auto n = node(id);
		if (n is null) {
			failure = DomFailure.invalid;
			return false;
		}
		if (n.kind == NodeKind.text || n.kind == NodeKind.comment)
			return setText(id, value);
		if (n.kind != NodeKind.element && n.kind != NodeKind.document && n.kind != NodeKind
				.fragment) {
			failure = DomFailure.invalid;
			return false;
		}
		NodeId created;
		if (value.length && !createNode(NodeKind.text, DomNamespace.none, "", value, created))
			return false;
		if (!clearChildren(id))
			return false;
		return !created || appendChild(id, created);
	}

	bool ensureTemplateContent(NodeId templateId, out NodeId result) nothrow
	{
		const n = node(templateId);
		if (n is null || n.namespaceId != DomNamespace.html
				|| !asciiEqual(name(templateId), "template"))
			return false;
		result = n.templateContentId;
		if (result)
			return true;
		// Inert template content belongs to a detached document, not the
		// active HTML document; no script/resource execution is involved.
		NodeId inert;
		if (!createNode(NodeKind.document, DomNamespace.none, "", "text/html",
				inert) || !createNode(NodeKind.fragment, DomNamespace.none, "", "", result, inert))
			return false;
		nodes[templateId - 1].templateContentId = result;
		while (node(templateId).firstChild)
			if (!appendChild(result, node(templateId).firstChild))
				return false;
		return true;
	}
}
