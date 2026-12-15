/// Standalone formula rasterization. Does not instantiate a browser or JS DOM.
module pbengine.mathml.render;
import pbengine.dom : DocumentView, Document, DomNamespace;
import pbengine.html : parseHtml, HtmlDiagnostic, HtmlLimits;
import pbengine.mathml.model;
import pbengine.mathml.fonts : MathFonts;
import pbengine.mathml.layout : measure;
import pbengine.mathml.paint : paint;
import pbengine.mathml.bounds : TightMathBox, tightBox;
import pbengine.surface : GraySurface;
import core.stdc.stdlib : calloc, free;
import std.algorithm.comparison : min, max;

bool renderMathMl(const(char)[] markup, ref MathFonts fonts,
		ref GraySurface surface, uint requestedSize, out MathReport report) nothrow
{
	if (!surface.valid || surface.width < 24 || surface.height < 24
			|| requestedSize < 8 || requestedSize > 256) {
		report.error = MathError.invalid;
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
		report.error = MathError.invalid;
		return false;
	}
	const root = doc.firstElementByTag("math");
	if (!root || doc.node(root).namespaceId != DomNamespace.mathml) {
		report.error = MathError.invalid;
		return false;
	}
	const n = doc.nodeCount + 1;
	auto memory = cast(Box*) calloc(n, Box.sizeof);
	if (memory is null) {
		report.error = MathError.allocation;
		return false;
	}
	scope (exit)
		free(memory);
	MathContext c = MathContext(DocumentView(doc), &fonts, memory[0 .. n], &report);
	uint s = requestedSize;
	foreach (attempt; 0 .. 8) {
		c.boxes[] = Box.init;
		report.measuredNodes = 0;
		if (!measure(c, root, s))
			return false;
		auto b = c.boxes[root];
		report.width = b.width;
		report.ascent = b.ascent;
		report.descent = b.descent;
		report.pixelSize = s;
		TightMathBox fitted;
		if (!tightBox(c, root, fitted))
			return false;
		const h = cast(ulong) fitted.ascent + fitted.descent;
		if (fitted.width <= surface.width - 16 && h <= surface.height - 16) {
			return paint(c, root, surface,
					(surface.width - fitted.width) * 0.5 + fitted.originX,
					(surface.height - h) * 0.5 + fitted.ascent);
		}
		if (s == 8)
			break;
		double ratio = min((surface.width - 16) / max(1.0,
				cast(double) fitted.width), (surface.height - 16) / max(1.0, cast(double) h));
		s = max(8u, min(s - 1, cast(uint)(s * ratio)));
	}
	report.error = MathError.doesNotFit;
	return false;
}
