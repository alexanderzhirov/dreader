/// Compact value records of the local document tree. Node and attribute
/// identities are stable one-based IDs, never addresses.
module pbengine.dom.types;

import pbengine.dom.namespaces : DomNamespace;

alias NodeId = uint;
enum NodeId invalidNode = 0;
enum NodeKind : ubyte {
	document,
	element,
	text,
	comment,
	doctype,
	fragment
}

enum DomFailure : ubyte {
	none,
	allocation,
	nodeLimit,
	attributeLimit,
	stringLimit,
	invalid
}

struct TextRef {
	uint offset = 0;
	uint length = 0;
}

struct Node {
	NodeKind kind;
	DomNamespace namespaceId;
	NodeId ownerDocumentId;
	NodeId templateContentId;
	NodeId parent, firstChild, lastChild, previousSibling, nextSibling;
	TextRef name, data;
	// Stable one-based attribute IDs, a linked sequence in source order.
	uint firstAttribute, lastAttribute, attributeCount;
}

struct Attribute {
	TextRef name, value;
	DomNamespace namespaceId;
	uint nextAttribute;
}

struct DomLimits {
	uint maxNodes = 65_536;
	uint maxAttributes = 131_072;
	uint maxStringBytes = 16 * 1024 * 1024;
}
