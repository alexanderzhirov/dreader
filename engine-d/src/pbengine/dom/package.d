/// Independent local-document tree; no renderer or network dependencies.
/// Stable one-based IDs and bounded compact GC-owned storage.
module pbengine.dom;

public import pbengine.dom.types : NodeId, invalidNode, NodeKind, DomFailure,
	TextRef, Node, Attribute, DomLimits;
public import pbengine.dom.namespaces : DomNamespace, namespaceUri, parseNamespace;
public import pbengine.dom.ascii : asciiLower, byteEqual, asciiEqual;
public import pbengine.dom.document : Document, DocumentView;
