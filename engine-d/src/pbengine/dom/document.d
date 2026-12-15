/// The local document: GC-owned compact arenas of nodes, attributes and
/// UTF-8 strings, tree queries, and the mutation/attribute concerns mixed in.
module pbengine.dom.document;

import pbengine.dom.types : NodeId, NodeKind, Node, Attribute, TextRef,
	DomFailure, DomLimits, invalidNode;
import pbengine.dom.namespaces : DomNamespace;
import pbengine.dom.ascii : asciiEqual, asciiLower, byteEqual;
import pbengine.dom.storage : reserve;
import pbengine.dom.tree_mutation : TreeMutation;
import pbengine.dom.attribute_store : AttributeStore;
import std.typecons : Rebindable;

/// Rebindable GC reference retaining read-only access.
alias DocumentView = Rebindable!(const Document);

// A Document owns its compact value-node arenas through the D GC. IDs are
// stable as arenas grow, so callers never retain addresses as node identity.
// Borrowed pointers/slices may refer to an earlier snapshot after mutation.
final class Document {
	private Node[] nodes;
	private Attribute[] attributes;
	private char[] bytes;
	private uint nodesUsed, attrsUsed, bytesUsed;
	private DomLimits limits;
	private DomFailure failure;
	private NodeId rootId;

	@property NodeId root() const nothrow @nogc
	{
		return rootId;
	}

	@property size_t nodeCount() const nothrow @nogc
	{
		return nodesUsed;
	}

	@property size_t attributeCount() const nothrow @nogc
	{
		return attrsUsed;
	}

	@property size_t stringBytes() const nothrow @nogc
	{
		return bytesUsed;
	}

	@property DomFailure lastFailure() const nothrow @nogc
	{
		return failure;
	}

	void dispose() nothrow @nogc
	{
		nodes = null;
		attributes = null;
		bytes = null;
		nodesUsed = attrsUsed = bytesUsed = 0;
		rootId = invalidNode;
		failure = DomFailure.none;
	}

	// Initialize an empty document. Call on a fresh (or disposed) instance.
	bool initialize(DomLimits configured = DomLimits.init) nothrow
	{
		if (rootId != invalidNode || nodesUsed != 0) {
			failure = DomFailure.invalid;
			return false;
		}
		limits = configured;
		failure = DomFailure.none;
		if (!reserve(nodes, 1u, limits.maxNodes, failure, DomFailure.nodeLimit))
			return false;
		Node rootNode;
		rootNode.kind = NodeKind.document;
		nodes[0] = rootNode;
		nodesUsed = 1;
		rootId = 1;
		return true;
	}

	const(Node)* node(NodeId id) const nothrow @nogc
	{
		return id != invalidNode && id <= nodesUsed ? &nodes[id - 1] : null;
	}

	const(Attribute)* attr(uint id) const nothrow @nogc
	{
		return id != 0 && id <= attrsUsed ? &attributes[id - 1] : null;
	}

	const(char)[] string(TextRef reference) const nothrow @nogc
	{
		if (reference.length == 0)
			return "";
		if (reference.offset > bytesUsed || reference.length > bytesUsed - reference.offset)
			return null;
		return bytes[reference.offset .. reference.offset + reference.length];
	}

	const(char)[] name(NodeId id) const nothrow @nogc
	{
		auto n = node(id);
		return n is null ? null : string(n.name);
	}

	const(char)[] text(NodeId id) const nothrow @nogc
	{
		auto n = node(id);
		return n is null ? null : string(n.data);
	}

	NodeId findById(const(char)[] value) const nothrow @nogc
	{
		for (auto id = root; id != invalidNode; id = nextInTree(id)) {
			const(char)[] actual;
			if (getAttribute(id, "id", actual) && byteEqual(actual, value))
				return id;
		}
		return invalidNode;
	}

	NodeId firstElementByTag(const(char)[] tag) const nothrow @nogc
	{
		for (auto id = root; id != invalidNode; id = nextInTree(id))
			if (node(id).kind == NodeKind.element && asciiEqual(name(id), tag))
				return id;
		return invalidNode;
	}

	// Depth-first pre-order traversal; includes comments, doctype and text.
	NodeId nextInTree(NodeId id) const nothrow @nogc
	{
		auto n = node(id);
		if (n is null)
			return invalidNode;
		if (n.firstChild != invalidNode)
			return n.firstChild;
		while (n !is null) {
			if (n.nextSibling != invalidNode)
				return n.nextSibling;
			n = node(n.parent);
		}
		return invalidNode;
	}

	private bool store(const(char)[] value, bool lowercase, out TextRef result) nothrow
	{
		result = TextRef.init;
		if (value.length == 0)
			return true;
		if (value.length > limits.maxStringBytes - bytesUsed) {
			failure = DomFailure.stringLimit;
			return false;
		}
		const length = cast(uint) value.length;
		const required = bytesUsed + length;
		if (!reserve(bytes, required, limits.maxStringBytes, failure, DomFailure.stringLimit))
			return false;
		// A caller must not pass a view into the tree itself to a mutating
		// API (growth may invalidate it); parser uses independent source.
		foreach (i, c; value)
			bytes[bytesUsed + i] = lowercase ? asciiLower(c) : c;
		result = TextRef(bytesUsed, length);
		bytesUsed = required;
		return true;
	}

	private bool aliasesStrings(const(char)[] value) const nothrow @nogc
	{
		if (bytes.ptr is null || value.length == 0)
			return false;
		const start = cast(size_t) bytes.ptr;
		const address = cast(size_t) value.ptr;
		return address >= start && address - start < bytes.length;
	}

	mixin TreeMutation;
	mixin AttributeStore;
}
