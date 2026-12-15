/// Reader-owned open state of HTML `details` blocks.
///
/// A section DOM is parsed again after navigation, so the state the reader
/// chose (tapping a `summary`, or reaching text hidden in a closed block)
/// is kept by section and node id and applied to every fresh parse. Node
/// ids are deterministic for a section's generated HTML. Layout only reads
/// the `open` attribute this state maintains.
module dreader.session.details;

import pbengine.dom : Document, NodeId, NodeKind, invalidNode, asciiEqual;
import pbengine.layout : detailsOpen, summaryDetails;

final class DetailsState {
	private bool[ulong] chosen; // section<<32 | node -> open

	private static ulong key(size_t section, NodeId node) pure nothrow @nogc @safe
	{
		return (cast(ulong) section << 32) | cast(uint) node;
	}

	void clear() nothrow
	{
		chosen = null;
	}

	/// Sets the attribute and remembers the choice. A choice equal to the
	/// document's own default would be harmless; it is kept for simplicity.
	private bool set(Document doc, size_t section, NodeId details, bool open) nothrow
	{
		const ok = open ? doc.setAttribute(details, "open", "") : (!detailsOpen(doc,
				details) || doc.removeAttribute(details, "open"));
		if (ok)
			chosen[key(section, details)] = open;
		return ok;
	}

	/// Re-applies the reader's choices to a freshly parsed section DOM.
	void apply(size_t section, Document doc) nothrow
	{
		if (doc is null || !chosen.length)
			return;
		foreach (k, open; chosen) {
			if (k >> 32 != section)
				continue;
			const node = cast(NodeId)(k & 0xffff_ffff);
			auto n = doc.node(node);
			if (n is null || n.kind != NodeKind.element || !asciiEqual(doc.name(node), "details"))
				continue;
			if (open)
				doc.setAttribute(node, "open", "");
			else if (detailsOpen(doc, node))
				doc.removeAttribute(node, "open");
		}
	}

	/// Opens or closes the `details` labelled by `summary`. False when the
	/// node is not the label of a `details` element in `doc`.
	bool toggle(Document doc, size_t section, NodeId summary) nothrow
	{
		if (doc is null)
			return false;
		const details = summaryDetails(doc, summary);
		return details != invalidNode && set(doc, section, details, !detailsOpen(doc, details));
	}

	/// Opens every closed `details` around `node`, so that text found by
	/// search or a fragment target is actually laid out. Returns how many
	/// blocks were opened.
	uint reveal(Document doc, size_t section, NodeId node) nothrow
	{
		if (doc is null)
			return 0;
		uint opened;
		for (uint depth; node != invalidNode && depth <= 256; ++depth) {
			auto n = doc.node(node);
			if (n is null)
				break;
			const parent = n.parent;
			if (parent != invalidNode && asciiEqual(doc.name(parent),
					"details") && !detailsOpen(doc, parent)) {
				// The summary itself is always visible; its siblings are not.
				if (!(n.kind == NodeKind.element && asciiEqual(doc.name(node),
						"summary")) && set(doc, section, parent, true))
					++opened;
			}
			node = parent;
		}
		return opened;
	}
}
