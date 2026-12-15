/// Entry point of the native layout: validates the request and runs one
/// document flow over a cleared surface.
module pbengine.layout.engine;

import pbengine.css : StyleSheet;
import pbengine.dom : Document;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import pbengine.typography : TextShaper;
import pbengine.layout.types : LayoutError, LayoutOptions, LayoutResult;
import pbengine.layout.providers : LayoutObjectProvider;
import pbengine.layout.style : Style, Display;
import pbengine.layout.document_flow : DocumentFlow;
import std.bitmanip : BitArray;

/// Lays out `doc` with `sheet` onto `surface` at `options.scrollY`.
/// The caller owns the document, stylesheet, opened fonts and surface.
/// On failure the surface may be partial: do not publish it.
bool layoutDocument(const Document doc, const StyleSheet sheet, ref GraySurface surface, ref Font regular,
		out LayoutResult result, LayoutOptions options = LayoutOptions.init,
		Font* mono = null, LayoutObjectProvider objects = LayoutObjectProvider.init) nothrow
{
	if (!surface.valid || !regular.pixelSize || !doc.root
			|| !options.acceptable(surface.width) || (mono !is null
				&& !mono.pixelSize) || !objects.consistent) {
		result.error = LayoutError.invalid;
		return false;
	}
	BitArray observed; // painted inline fallbacks, one bit per node
	if (objects.inlines !is null) {
		if (doc.nodeCount > size_t.max - 8) {
			result.error = LayoutError.limit;
			return false;
		}
		observed.length = (doc.nodeCount + 8) / 8 * 8;
	}
	surface.clear(options.background);
	TextShaper shaper;
	auto flow = new DocumentFlow(doc, sheet, &surface, &regular, mono,
			&result, options, objects, &shaper, observed);
	Style initial;
	initial.size = options.baseFontSize;
	initial.display = Display.blockFlow;
	if (!flow.run(doc.root, initial))
		return false;
	result.contentHeight = flow.y;
	return true;
}
