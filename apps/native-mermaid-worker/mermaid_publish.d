/// The same strict output validation/publication must serve both one-shot
/// and reusable workers. Success is an atomically stored cache record for
/// the exact original input, not just a nonempty string from JavaScript.
module mermaid_publish;

import reader.native_diagrams : DiagramCache;
import reader.native_diagrams.record : diagramFontPx;
import pbengine.mermaid.invoke : mermaidFontPx;
import reader.native_diagrams.warm_protocol : WarmStatus;
import pbengine.html : parseHtml, HtmlDiagnostic;
import pbengine.dom : Document, DomNamespace;
import pbengine.svg : SvgBounds, SvgResult, readSvgViewBox, measureSvg;
import pbengine.css : StyleSheet;
import pbengine.font : Font;
import pbengine.script.memory_profile : memoryCheckpoint;
import core.stdc.stdio : fprintf, stderr;

static assert(mermaidFontPx == diagramFontPx,
		"viewer scale must match the cached diagram text size");

WarmStatus publishMermaidSvg(DiagramCache cache, const(char)[] input,
		const(char)[] svg, ref Font font, out const(char)* detail, bool preserveCache = false)
{
	Document tree;
	scope (exit)
		if (tree !is null)
			tree.dispose();
	HtmlDiagnostic html;
	if (!parseHtml(svg, tree, html)) {
		detail = "SVG parse";
		return WarmStatus.validate;
	}
	const root = tree.firstElementByTag("svg");
	if (!root || tree.node(root).namespaceId != DomNamespace.svg) {
		detail = "SVG namespace missing";
		return WarmStatus.validate;
	}
	SvgBounds box;
	bool viewBox;
	if (!readSvgViewBox(tree, root, box, viewBox) || !viewBox) {
		detail = "SVG viewBox missing";
		return WarmStatus.validate;
	}
	auto sheet = new StyleSheet;
	scope (exit)
		sheet.dispose();
	SvgResult result;
	SvgBounds measured;
	if (!measureSvg(tree, root, sheet, font, measured, result) || !result.geometry) {
		detail = "SVG geometry missing or invalid";
		return WarmStatus.validate;
	}
	if (!cache.store(input, svg, preserveCache)) {
		detail = cache.error;
		// A racing equivalent publisher may have satisfied this input.
		import reader.native_diagrams : SvgData, CacheStatus;

		SvgData prior;
		if (preserveCache && cache.load(input, prior, false) == CacheStatus.hit)
			return WarmStatus.success;
		return preserveCache ? WarmStatus.cacheFull : WarmStatus.publish;
	}
	if (!cache.lastEvictionComplete)
		fprintf(stderr, "native.diagram warning=cache_eviction detail=%s\n", cache.error);
	memoryCheckpoint("mermaid_publish_end");
	return WarmStatus.success;
}
