// Cascade results of one immutable SVG document kept across repaints of the
// same picture (zooming and panning a diagram). The cascade depends only on
// the element and the stylesheets; inheritance from the parent style is
// applied again on every paint, so pixels and diagnostics equal an uncached
// render. Selector matching otherwise repeats for every node on every
// repaint (about a sixth of a zoomed Mermaid repaint).
module pbengine.svg.style_cache;

import pbengine.dom : Document, DocumentView, NodeId;
import pbengine.css : StyleSheet, StyleSheetView;

final class SvgStyleCache {
package:
	/// Cascaded source value of one known property (`styledProperties`).
	struct Value {
		ubyte property;
		string text;
	}
	/// Everything `resolveStyle` derives from the cascade of one element:
	/// present values in property order, then unknown visual properties
	/// in report order.
	struct NodeStyle {
		Value[] values;
		string[] unknown;
		size_t skippedInline;
	}

	NodeStyle[NodeId] nodes;
	StyleSheet local; // parsed embedded stylesheet of the root
	bool hasLocal;
	size_t skippedCssRules;

	/// Binds the cache to one document, root and author sheet. Another
	/// binding (a different picture) drops everything computed before.
	void bind(const Document doc, NodeId root, const StyleSheet author) nothrow
	{
		if (doc is boundDoc && root == boundRoot && author is boundAuthor)
			return;
		nodes = null;
		local = null;
		hasLocal = false;
		skippedCssRules = 0;
		boundDoc = doc;
		boundRoot = root;
		boundAuthor = author;
	}

private:
	DocumentView boundDoc;
	NodeId boundRoot;
	StyleSheetView boundAuthor;
}
