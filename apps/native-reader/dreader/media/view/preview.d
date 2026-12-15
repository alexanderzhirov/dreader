/// Full-object inspection uses the original DOM and verified local caches,
/// never takes a screenshot of a partially clipped viewport or runs JS.
module dreader.media.view.preview;

import dreader.media.view.objects : ViewObject, ViewObjectKind;
import dreader.media.provider : MediaBlocks, MediaSource, extractMediaSource;
import dreader.diagrams.source : MermaidSource, extractMermaidSource;
import pbengine.dom : Document, NodeId, NodeKind, asciiEqual;
import pbengine.css : StyleSheet;
import pbengine.font : Font;
import pbengine.layout : LayoutOptions, LayoutResult, LayoutObjectBox,
	LayoutInlineBox, LayoutInlineMetrics, LayoutObjectStatus, layoutDocument;
import pbengine.surface : GraySurface, maxSurfaceDimension;
import std.algorithm.comparison : min, max;
import std.array : appender;

private string ordinaryText(const Document doc, NodeId root)
{
	auto text = appender!string;
	for (auto id = root; id;) {
		const n = doc.node(id);
		if (n.kind == NodeKind.text) {
			const bytes = doc.text(id);
			if (bytes.length > 256 * 1024 - text.data.length)
				break;
			text.put(bytes);
		}
		if (n.firstChild) {
			id = n.firstChild;
			continue;
		}
		while (id != root && !doc.node(id).nextSibling)
			id = doc.node(id).parent;
		id = id == root ? 0 : doc.node(id).nextSibling;
	}
	return text.data;
}

private bool cloneLocal(const Document original, NodeId id, Document copy,
		NodeId parent, uint depth = 0)
{
	if (depth > 128)
		return false;
	const node = original.node(id);
	if (node is null)
		return false;
	if (node.kind != NodeKind.element && node.kind != NodeKind.text)
		return true;
	NodeId next;
	if (!copy.appendNode(node.kind, parent, original.name(id), original.text(id), next))
		return false;
	if (node.kind == NodeKind.element)
		for (uint at = node.firstAttribute; at; at = original.attr(at).nextAttribute) {
			const a = original.attr(at);
			if (!copy.setAttribute(next, original.string(a.name), original.string(a.value)))
				return false;
		}
	for (NodeId child = node.firstChild; child; child = original.node(child).nextSibling)
		if (!cloneLocal(original, child, copy, next, depth + 1))
			return false;
	return true;
}

private bool previewTable(const Document doc, ViewObject item, const StyleSheet style, ref Font regular,
		ref Font mono, MediaBlocks provider, LayoutOptions options, ref GraySurface output)
{
	auto copy = new Document;
	if (!copy.initialize() || !cloneLocal(doc, item.node, copy, copy.root))
		return false;
	options.margin = 24;
	options.scrollY = 0;
	options.targetAnchor = typeof(options.targetAnchor).init;
	const width = min(maxSurfaceDimension, max(1800u, item.box.width));
	GraySurface probe;
	if (!probe.create(width, 1))
		return false;
	LayoutResult measured;
	provider.startPass();
	if (!layoutDocument(copy, style, probe, regular, measured, options, &mono, provider.provider))
		return false;
	auto h = min(maxSurfaceDimension, max(1u, measured.contentHeight));
	if (!output.create(width, h))
		return false;
	provider.startPass();
	return layoutDocument(copy, style, output, regular, measured, options,
			&mono, provider.provider);
}

bool previewObject(const Document doc, ViewObject item, const StyleSheet style,
		ref Font regular, ref Font mono, const(char)* cacheDir, const(char)* bookRoot,
		LayoutOptions options, ref GraySurface output, out string source,
		out string language, bool paint = true)
{
	output.dispose();
	if (item.kind == ViewObjectKind.none || !doc.node(item.node))
		return false;
	if (item.kind == ViewObjectKind.diagram) {
		MermaidSource m;
		if (extractMermaidSource(doc, item.node, m))
			source = m.text.idup;
		language = "mermaid";
	} else {
		MediaSource m;
		if (extractMediaSource(doc, item.node, m)) {
			source = m.text.idup;
			language = m.language.idup;
		} else if (item.kind == ViewObjectKind.code)
			source = ordinaryText(doc, item.node);
	}
	if (item.kind == ViewObjectKind.code)
		return source.length != 0;
	if (!paint)
		return true; // source only: the caller paints the object itself
	auto provider = new MediaBlocks;
	scope (exit)
		provider.close();
	if (!provider.configure(cacheDir, regular, &mono, bookRoot))
		return false;
	if (item.kind == ViewObjectKind.table)
		return previewTable(doc, item, style, regular, mono, provider, options, output);
	auto width = item.box.width, height = item.box.height;
	if (item.kind == ViewObjectKind.diagram) {
		// Cached Mermaid is SVG, so produce a fresh high-resolution vector
		// paint rather than magnifying the reading-page raster.
		width = 2048;
		height = 2048;
	}
	if (!output.create(width, height))
		return false;
	const box = LayoutObjectBox(0, 0, width, height, 0, height);
	uint queried;
	if (item.kind == ViewObjectKind.math && asciiEqual(doc.name(item.node), "code")) {
		LayoutInlineMetrics metrics;
		const decision = provider.queryInline(doc, item.node,
				options.baseFontSize, width, metrics);
		import pbengine.layout : LayoutInlineStatus;

		if (decision != LayoutInlineStatus.handled)
			return false;
		if (!output.create(metrics.width, metrics.ascent + metrics.descent))
			return false;
		const inlineBox = LayoutInlineBox(0, 0, cast(int) metrics.ascent,
				metrics, 0, cast(int) metrics.width, 0, metrics.ascent + metrics.descent);
		return provider.paintInline(doc, item.node, inlineBox, output);
	}
	if (item.kind == ViewObjectKind.image) {
		// Some images participate in inline flow; probe both genuine
		// layout hooks rather than guessing the decoded format.
		if (provider.queryBlock(doc, item.node, width, queried) != LayoutObjectStatus.handled) {
			import pbengine.layout : LayoutInlineStatus;

			LayoutInlineMetrics metrics;
			if (provider.queryInline(doc, item.node, options.baseFontSize,
					width, metrics) != LayoutInlineStatus.handled)
				return false;
			if (!output.create(metrics.width, metrics.ascent + metrics.descent))
				return false;
			const inlineBox = LayoutInlineBox(0, 0, cast(int) metrics.ascent,
					metrics, 0, cast(int) metrics.width, 0, metrics.ascent + metrics.descent);
			return provider.paintInline(doc, item.node, inlineBox, output);
		}
		if (queried != height) {
			if (!output.create(width, queried))
				return false;
			const resized = LayoutObjectBox(0, 0, width, queried, 0, queried);
			return provider.paintBlock(doc, item.node, resized, output);
		}
	}
	return provider.paintBlock(doc, item.node, box, output);
}
