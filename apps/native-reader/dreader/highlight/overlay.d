// Apply only verified grayscale shades to existing source text bytes.
// No DOM mutations, JS, or changes to wrapping/metrics/line heights.
module dreader.highlight.overlay;

import pbengine.dom : Document, DocumentView, NodeId, NodeKind, asciiEqual, byteEqual;
import pbengine.highlight.model : HighlightedCode;
import pbengine.highlight.cached : decodeHighlightMarkup;
import dreader.media.source : MediaSource;
import core.exception : OutOfMemoryError;

enum size_t maxOverlayBytes = 1024 * 1024;
enum size_t maxOverlaySourceBytes = 64 * 1024;
private enum size_t maxOverlayMarkupBytes = 512 * 1024, maxOverlaySpans = 8192;
private enum size_t maxTextSegments = 4096;

private struct TextSegment {
	NodeId node;
	size_t start, length;
}

enum OverlayStatus : ubyte {
	ready,
	raw,
	invalid,
	limit
}

final class HighlightOverlay {
	private DocumentView sourceDoc;
	private ubyte[] shades;
	private TextSegment[] segments;
	private size_t segmentCount;

nothrow:
	@property size_t bytes() const
	{
		return shades.length;
	}

	void clear()
	{
		shades = null;
		segments = null;
		segmentCount = 0;
		sourceDoc = cast(const Document) null;
	}

	const(ubyte)[] colorsFor(const Document doc, NodeId textNode) const
	{
		if (sourceDoc.get !is doc)
			return null;
		foreach (ref entry; segments[0 .. segmentCount])
			if (entry.node == textNode)
				return shades[entry.start .. entry.start + entry.length];
		return null;
	}

	OverlayStatus build(const Document doc, const ref MediaSource source,
			const(char)[] markup, size_t availableBytes)
	{
		clear();
		if (source.text.length > maxOverlaySourceBytes
				|| source.text.length > availableBytes || markup.length > maxOverlayMarkupBytes)
			return OverlayStatus.limit;
		HighlightedCode decoded;
		if (!decodeHighlightMarkup(markup, source.text, decoded))
			return OverlayStatus.invalid;
		if (!decoded.report.spanCount || !source.text.length)
			return OverlayStatus.raw;
		if (decoded.report.spanCount > maxOverlaySpans)
			return OverlayStatus.limit;
		size_t count;
		auto root = doc.node(source.textRoot);
		if (root is null)
			return OverlayStatus.invalid;
		for (NodeId child = root.firstChild; child; child = doc.node(child).nextSibling) {
			if (doc.node(child).kind != NodeKind.text)
				return OverlayStatus.invalid;
			if (doc.text(child).length && ++count > maxTextSegments)
				return OverlayStatus.limit;
		}
		const bytes = source.text.length;
		if (count > availableBytes / TextSegment.sizeof
				|| bytes > availableBytes - count * TextSegment.sizeof)
			return OverlayStatus.limit;
		try {
			shades = new ubyte[bytes];
			segments = new TextSegment[count];
		} catch (OutOfMemoryError) {
			clear();
			return OverlayStatus.limit;
		}
		size_t at;
		if (!paintShades(decoded.document, decoded.code, 0x18, false,
				shades[0 .. bytes], at, 0) || at != bytes) {
			clear();
			return OverlayStatus.invalid;
		}
		size_t offset;
		for (NodeId child = root.firstChild; child; child = doc.node(child).nextSibling) {
			const len = doc.text(child).length;
			if (!len)
				continue;
			segments[segmentCount++] = TextSegment(child, offset, len);
			offset += len;
		}
		if (offset != bytes || segmentCount != count) {
			clear();
			return OverlayStatus.invalid;
		}
		sourceDoc = doc;
		return OverlayStatus.ready;
	}

	@property size_t allocatedBytes() const
	{
		return shades.length + segmentCount * TextSegment.sizeof;
	}
}

// Equivalent color-only subset of pbengine.highlight.palette's scoped
// pre/code/span rules. Each rule index is stylesheet source order; the
// special nested .hljs-meta .hljs-keyword rule has greater specificity.
// This avoids a full CSS cascade per token on the foreground thread.
private bool any(Names...)(const(char)[] token) pure nothrow @nogc @safe
{
	static foreach (name; Names)
		if (byteEqual(token, name))
			return true;
	return false;
}

private uint ruleShade(const(char)[] token, out ubyte shade) pure nothrow @nogc @safe
{
	if (any!("hljs-comment", "hljs-quote")(token)) {
		shade = 0x77;
		return 1;
	}
	if (any!("hljs-keyword", "hljs-selector-tag", "hljs-literal", "hljs-doctag")(token)) {
		shade = 0x00;
		return 2;
	}
	if (any!("hljs-string", "hljs-regexp", "hljs-template-variable", "hljs-template-tag")(token)) {
		shade = 0x55;
		return 3;
	}
	if (any!("hljs-number", "hljs-symbol", "hljs-bullet")(token)) {
		shade = 0x38;
		return 4;
	}
	if (any!("hljs-title", "hljs-section", "hljs-name", "hljs-type", "hljs-class")(token)) {
		shade = 0x22;
		return 5;
	}
	if (any!("hljs-attr", "hljs-attribute", "hljs-property",
			"hljs-selector-id", "hljs-selector-class", "hljs-selector-attr")(token)) {
		shade = 0x4a;
		return 6;
	}
	if (any!("hljs-built_in", "hljs-variable", "hljs-params", "hljs-meta")(token)) {
		shade = 0x30;
		return 7;
	}
	if (byteEqual(token, "hljs-addition")) {
		shade = 0x45;
		return 8;
	}
	if (byteEqual(token, "hljs-deletion")) {
		shade = 0x66;
		return 9;
	}
	return 0;
}

private bool classSpace(char c) pure nothrow @nogc @safe
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f';
}

private ubyte spanShade(const(char)[] classes, ubyte inherited, bool ancestorMeta, out bool hasMeta) pure nothrow @nogc @safe
{
	ubyte result = inherited;
	uint strongest;
	bool keyword;
	while (classes.length) {
		while (classes.length && classSpace(classes[0]))
			classes = classes[1 .. $];
		size_t len;
		while (len < classes.length && !classSpace(classes[len]))
			++len;
		const token = classes[0 .. len];
		classes = classes[len .. $];
		if (byteEqual(token, "hljs-meta"))
			hasMeta = true;
		if (byteEqual(token, "hljs-keyword"))
			keyword = true;
		ubyte shade;
		const rule = ruleShade(token, shade);
		if (rule > strongest) {
			strongest = rule;
			result = shade;
		}
	}
	return ancestorMeta && keyword ? cast(ubyte) 0 : result;
}

private bool paintShades(const Document doc, NodeId id, ubyte inherited,
		bool ancestorMeta, ubyte[] colors, ref size_t offset, uint depth) nothrow @nogc
{
	if (depth > 128)
		return false;
	auto node = doc.node(id);
	if (node is null || node.kind != NodeKind.element)
		return false;
	bool hasMeta;
	const shade = spanShade(doc.attribute(id, "class"), inherited, ancestorMeta, hasMeta);
	for (NodeId child = node.firstChild; child; child = doc.node(child).nextSibling) {
		auto entry = doc.node(child);
		if (entry.kind == NodeKind.text) {
			const count = doc.text(child).length;
			if (offset > colors.length || count > colors.length - offset)
				return false;
			foreach (ref pixel; colors[offset .. offset + count])
				pixel = shade;
			offset += count;
		} else if (entry.kind == NodeKind.element && asciiEqual(doc.name(child), "span")) {
			if (!paintShades(doc, child, shade, ancestorMeta || hasMeta, colors, offset, depth + 1))
				return false;
		} else
			return false;
	}
	return true;
}
