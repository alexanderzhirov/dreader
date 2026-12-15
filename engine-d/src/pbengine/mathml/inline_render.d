// Tight inline math raster with a baseline and actual glyph/stroke bearings.
module pbengine.mathml.inline_render;

import pbengine.dom : DocumentView, Document, DomNamespace, byteEqual;
import pbengine.html : parseHtml, HtmlDiagnostic, HtmlLimits, HtmlError;
import pbengine.mathml.model;
import pbengine.mathml.fonts : MathFonts;
import pbengine.mathml.layout : measure;
import pbengine.mathml.bounds : TightMathBox, tightBox;
import pbengine.mathml.paint : paint;
import pbengine.surface : GraySurface, maxSurfaceDimension;
import core.stdc.stdlib : calloc, free;
import std.algorithm.comparison : min, max;
import std.math : sqrt;

enum size_t maxInlineMathPixels = 4 * 1024 * 1024;

bool renderInlineMathMl(const(char)[] markup, ref MathFonts fonts, ref GraySurface output,
		uint requestedPixelSize, uint maxWidth, out MathInlineReport report) nothrow
{
	// Failure never publishes a previously rendered or partly painted box.
	output.dispose();
	if (requestedPixelSize < 8 || requestedPixelSize > 256 || !maxWidth
			|| maxWidth > maxSurfaceDimension) {
		report.math.error = MathError.invalid;
		return false;
	}
	Document doc;
	scope (exit)
		doc = null;
	HtmlLimits limits;
	limits.maxInputBytes = 512 * 1024;
	limits.dom.maxNodes = 4096;
	limits.dom.maxAttributes = 8192;
	limits.dom.maxStringBytes = 512 * 1024;
	limits.maxDepth = 128;
	HtmlDiagnostic diagnostic;
	if (!parseHtml(markup, doc, diagnostic, limits)) {
		// Do not turn an allocator failure into a persistent raw-fallback
		// diagnosis when the caller caches deterministic invalid syntax.
		if (diagnostic.error == HtmlError.allocation)
			report.math.error = MathError.allocation;
		else if (diagnostic.error == HtmlError.inputLimit || diagnostic.error == HtmlError.nodeLimit
				|| diagnostic.error == HtmlError.attributeLimit
				|| diagnostic.error == HtmlError.stringLimit
				|| diagnostic.error == HtmlError.depthLimit)
			report.math.error = MathError.limit;
		else
			report.math.error = MathError.invalid;
		return false;
	}
	const root = doc.firstElementByTag("math");
	if (!root || doc.node(root).namespaceId != DomNamespace.mathml) {
		report.math.error = MathError.invalid;
		return false;
	}
	const n = doc.nodeCount + 1;
	auto memory = cast(Box*) calloc(n, Box.sizeof);
	if (memory is null) {
		report.math.error = MathError.allocation;
		return false;
	}
	scope (exit)
		free(memory);
	MathContext c = MathContext(DocumentView(doc), &fonts, memory[0 .. n], &report.math);
	c.inlineRaster = true;
	// KaTeX displayMode=false normally has no display=block; an explicit
	// MathML displaystyle/mstyle is honored in this inline context too.
	c.displayStyle = byteEqual(doc.attribute(root, "display"), "block");
	uint size = requestedPixelSize;
	while (true) {
		c.boxes[] = Box.init;
		report.math.measuredNodes = 0;
		if (!measure(c, root, size))
			return false;
		const natural = c.boxes[root];
		report.math.width = natural.width;
		report.math.ascent = natural.ascent;
		report.math.descent = natural.descent;
		report.math.pixelSize = size;
		TightMathBox fitted;
		if (!tightBox(c, root, fitted))
			return false;
		const height = cast(ulong) fitted.ascent + fitted.descent;
		const pixels = cast(double) fitted.width * height;
		if (fitted.width <= maxWidth && height <= maxSurfaceDimension
				&& pixels <= maxInlineMathPixels) {
			if (!output.create(fitted.width, cast(uint) height)) {
				report.math.error = MathError.allocation;
				return false;
			}
			if (!paint(c, root, output, fitted.originX, fitted.ascent)) {
				output.dispose();
				return false;
			}
			report.width = fitted.width;
			report.ascent = fitted.ascent;
			report.descent = fitted.descent;
			return true;
		}
		if (size == 8)
			break;
		// Keep the caller's chosen font scale whenever the actual tight
		// box fits. Only an oversize formula is reduced, never enlarged.
		const ratio = min(min(cast(double) maxWidth / fitted.width,
				cast(double) maxSurfaceDimension / height), sqrt(maxInlineMathPixels / pixels));
		size = max(8u, min(size - 1, cast(uint)(size * ratio)));
	}
	report.math.error = MathError.doesNotFit;
	return false;
}
