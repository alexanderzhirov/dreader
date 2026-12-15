/// HTML `details`/`summary` disclosure in the document flow. A closed
/// `details` lays out only its first `summary`; an open one (attribute
/// `open`) lays out all children. The summary label starts with a ▶ or ▼
/// marker in the monospace face (the reading face has no such glyphs).
/// Layout never toggles anything: the reader owns the `open` attribute and
/// gets the summary's hit boxes through the optional link observer.
module pbengine.layout.disclosure;

import pbengine.dom : Document, NodeId, NodeKind, invalidNode, asciiEqual;

/// The `details` element is open (`open` present, any value).
bool detailsOpen(const Document doc, NodeId details) nothrow @nogc
{
	const(char)[] value;
	return doc.getAttribute(details, "open", value);
}

/// The first `summary` child element, or `invalidNode`.
NodeId detailsSummary(const Document doc, NodeId details) nothrow @nogc
{
	auto n = doc.node(details);
	if (n is null)
		return invalidNode;
	for (NodeId child = n.firstChild; child != invalidNode; child = doc.node(child).nextSibling) {
		auto c = doc.node(child);
		if (c.kind == NodeKind.element && asciiEqual(doc.name(child), "summary"))
			return child;
	}
	return invalidNode;
}

/// The `details` element that a `summary` labels, or `invalidNode`.
NodeId summaryDetails(const Document doc, NodeId summary) nothrow @nogc
{
	auto n = doc.node(summary);
	if (n is null || n.kind != NodeKind.element || !asciiEqual(doc.name(summary), "summary"))
		return invalidNode;
	const parent = n.parent;
	if (parent == invalidNode || !asciiEqual(doc.name(parent), "details"))
		return invalidNode;
	return detailsSummary(doc, parent) == summary ? parent : invalidNode;
}

/// Disclosure markers in UTF-8 (JetBrains Mono covers U+25B2..U+25CC).
enum string closedMarker = "\u25B6", openMarker = "\u25BC";

package(pbengine.layout):

mixin template Disclosure() {
nothrow:
	/// A closed `details` without a `summary` has no label to tap; like a
	/// browser's default label it must stay reachable, so it lays out open.
	bool visitDetails(NodeId id, Style s, uint depth)
	{
		const summary = detailsSummary(doc, id);
		if (summary == invalidNode || detailsOpen(doc, id))
			return children(id, s, depth);
		return visit(summary, s, depth + 1);
	}

	/// Marker first, then the summary's own content.
	bool visitSummary(NodeId id, Style s, uint depth)
	{
		const details = summaryDetails(doc, id);
		if (details != invalidNode) {
			auto marker = s;
			marker.mono = true;
			marker.bold = false;
			// The separating space uses the reading face: a monospace space
			// would leave a visibly wider gap before the label.
			if (!emit(detailsOpen(doc, details) ? openMarker : closedMarker,
					marker) || !emit(" ", s))
				return false;
		}
		return children(id, s, depth);
	}
}
