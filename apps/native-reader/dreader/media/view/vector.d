/// Full-screen inspection of a cached Mermaid diagram at any magnification.
/// The verified SVG record is parsed once; each view paints only the visible
/// region directly from the vectors, so text stays sharp at every zoom
/// instead of magnifying a fixed-size raster.
module dreader.media.view.vector;

import dreader.diagrams.source : MermaidSource, extractMermaidSource;
import reader.native_diagrams : DiagramCache, CacheStatus, SvgData, nativeDiagramVersion;
import pbengine.dom : Document, NodeId, NodeKind, DomNamespace;
import pbengine.html : HtmlDiagnostic, parseHtml;
import pbengine.css : StyleSheet;
import pbengine.svg : SvgViewport, SvgBounds, SvgResult, SvgStyleCache, readSvgViewBox, renderSvg;
import pbengine.surface : GraySurface;
import pbengine.font : Font;
import std.math : isFinite;

/// Largest scaled canvas edge (screen pixels) a view may address; keeps
/// every transformed coordinate well inside the SVG renderer's bounds.
private enum double maxVirtualExtent = 500_000;

final class VectorPreview {
	private Document svg;
	private NodeId root;
	private SvgBounds box;
	/// Cascade of this unchanging picture, shared by every repaint.
	private SvgStyleCache styles;

	/// Natural diagram size in SVG user units (the viewBox).
	@property double width() const nothrow @nogc
	{
		return box.width;
	}

	@property double height() const nothrow @nogc
	{
		return box.height;
	}

	/// Loads the verified cache record for the Mermaid block `node`; null
	/// when the diagram is not cached yet or its SVG has no usable viewBox.
	static VectorPreview load(const Document doc, NodeId node, const(char)* cacheDir)
	{
		MermaidSource source;
		if (!extractMermaidSource(doc, node, source))
			return null;
		auto cache = new DiagramCache;
		if (!cache.configure(cacheDir, nativeDiagramVersion))
			return null;
		SvgData record;
		if (cache.load(source.text, record, false) != CacheStatus.hit)
			return null;
		auto preview = new VectorPreview;
		return preview.parse(record.text) ? preview : null;
	}

	private bool parse(const(char)[] bytes)
	{
		HtmlDiagnostic issue;
		if (!parseHtml(bytes, svg, issue))
			return false;
		styles = new SvgStyleCache;
		root = svg.firstElementByTag("svg");
		const n = svg.node(root);
		bool present;
		return n !is null && n.kind == NodeKind.element && n.namespaceId == DomNamespace.svg
			&& readSvgViewBox(svg, root, box, present) && present && box.width > 0 && box.height > 0;
	}

	/// Largest scale whose virtual canvas stays addressable.
	@property double maxScale() const nothrow @nogc
	{
		return maxVirtualExtent / (box.width > box.height ? box.width : box.height);
	}

	/// Paints the window of the diagram scaled by `scale` (screen pixels
	/// per SVG unit) whose top-left corner is (`left`, `top`) in scaled
	/// canvas pixels. `output` is the window; its previous pixels are erased.
	/// An integral corner becomes the surface origin, so the picture is
	/// rasterized in canvas coordinates: any window, or a band of one,
	/// paints exactly the same pixels for the same canvas area.
	bool paint(ref GraySurface output, ref Font font, double scale, double left, double top) nothrow
	{
		if (!output.valid || !isFinite(scale) || scale <= 0 || scale > maxScale
				|| !isFinite(left) || !isFinite(top))
			return false;
		output.clear();
		const integral = left == cast(int) left && top == cast(int) top;
		output.originX = integral ? cast(int) left : 0;
		output.originY = integral ? cast(int) top : 0;
		const viewport = integral ? SvgViewport(0, 0, box.width * scale, box.height * scale) : SvgViewport(-left,
				-top, box.width * scale, box.height * scale);
		StyleSheet author;
		SvgResult result;
		return renderSvg(svg, root, author, output, font, viewport, result, true, styles);
	}
}
