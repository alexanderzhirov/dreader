// Immutable section DOM and visible ordinary text traversal for navigation
// and search. Diagram/formula source is deliberately not an anchor target.
module dreader.session.text;

import md = reader.markdown;
import pbengine.dom : Document, NodeId, NodeKind, asciiEqual, invalidNode;
import pbengine.html : parseHtml, HtmlDiagnostic;
import pbengine.layout : LayoutAnchor;
import reader.markdown.unicode : decode;
import reader.native_media : MediaKind;
import dreader.media.source : mediaKind;
import dreader.diagrams.source : isMermaidBlock;

bool parseSection(const md.Document model, size_t section, ref Document tree,
		out HtmlDiagnostic diagnostic) nothrow
{
	if (model is null || section >= model.sectionCount)
		return false;
	const ref part = model.sections[section];
	return parseHtml(part.htmlText, tree, diagnostic);
}

pure nothrow @nogc @safe bool textWhitespace(uint cp)
{
	return cp == 0x20 || (cp >= 9 && cp <= 13) || cp == 0x85 || cp == 0xa0
		|| cp == 0x1680 || (cp >= 0x2000 && cp <= 0x200a) || cp == 0x2028
		|| cp == 0x2029 || cp == 0x202f || cp == 0x205f || cp == 0x3000 || cp == 0xfeff;
}

private bool oneOf(Names...)(const(char)[] tag) pure nothrow @nogc @safe
{
	static foreach (name; Names)
		if (asciiEqual(tag, name))
			return true;
	return false;
}

bool searchableElement(const Document doc, NodeId id) nothrow @nogc
{
	if (doc is null)
		return false;
	auto n = doc.node(id);
	if (n is null || n.kind != NodeKind.element)
		return false;
	if (oneOf!("script", "style", "title", "head", "meta", "link", "base",
			"template", "svg", "img", "video", "audio", "iframe", "object", "embed", "input")(
			doc.name(id)))
		return false;
	if (isMermaidBlock(doc, id))
		return false;
	MediaKind kind;
	// Highlight keeps the actual ordinary code text, unlike a raster or
	// inline formula which replaces its source and cannot be a stable anchor.
	return !mediaKind(doc, id, kind) || kind == MediaKind.highlight;
}

bool textBoundary(const(char)[] tag) pure nothrow @nogc @safe
{
	return oneOf!("html", "body", "main", "article", "section", "div", "header",
			"footer", "aside", "p", "pre", "blockquote", "ul", "ol", "li",
			"h1", "h2", "h3", "h4", "h5", "h6", "hr", "table", "thead",
			"tbody", "tfoot", "tr", "th", "td", "caption")(tag);
}

private bool anchorIn(const Document doc, NodeId id, uint depth, out LayoutAnchor anchor) nothrow @nogc
{
	if (depth > 256)
		return false;
	auto n = doc.node(id);
	if (n is null)
		return false;
	if (n.kind == NodeKind.text) {
		const text = doc.text(id);
		const(char)[] remaining = text;
		while (remaining.length) {
			const offset = text.length - remaining.length;
			uint cp;
			if (!decode(remaining, cp))
				return false;
			if (!textWhitespace(cp)) {
				anchor = LayoutAnchor(id, offset, 0);
				return true;
			}
		}
		return false;
	}
	if (n.kind != NodeKind.document && !searchableElement(doc, id))
		return false;
	for (NodeId child = n.firstChild; child; child = doc.node(child).nextSibling)
		if (anchorIn(doc, child, depth + 1, anchor))
			return true;
	return false;
}

bool firstTextAnchor(const Document doc, NodeId element, out LayoutAnchor anchor) nothrow @nogc
{
	return doc !is null && anchorIn(doc, element, 0, anchor);
}

/// The next node after `id` and its whole subtree, in document order.
private NodeId following(const Document doc, NodeId id) nothrow @nogc
{
	for (uint depth; id != invalidNode && depth <= 256; ++depth) {
		auto n = doc.node(id);
		if (n is null)
			return invalidNode;
		if (n.nextSibling)
			return n.nextSibling;
		id = n.parent;
	}
	return invalidNode;
}

/// Reading position of a fragment target. An element without text of its
/// own, such as an empty named anchor `<a id="l01"></a>` before a heading,
/// is positioned like in a browser: at the first readable text after it.
bool fragmentTextAnchor(const Document doc, NodeId element, out LayoutAnchor anchor) nothrow @nogc
{
	if (doc is null)
		return false;
	if (anchorIn(doc, element, 0, anchor))
		return true;
	for (NodeId id = following(doc, element); id != invalidNode; id = following(doc, id))
		if (anchorIn(doc, id, 0, anchor))
			return true;
	return false;
}

bool validAnchorByte(const Document doc, NodeId id, size_t offset) nothrow @nogc
{
	if (doc is null)
		return false;
	auto n = doc.node(id);
	if (n is null || n.kind != NodeKind.text)
		return false;
	auto text = doc.text(id);
	if (offset >= text.length || (cast(ubyte) text[offset] & 0xc0) == 0x80)
		return false;
	auto remaining = text[offset .. $];
	uint cp;
	return decode(remaining, cp) && !textWhitespace(cp);
}

private int hex(char c) pure nothrow @nogc @safe
{
	return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f'
		? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
}
// Same-document fragment only. Decode URI percent-octets once, preserving
// literal '+' and case, then validate UTF-8 before an exact DOM id lookup.
bool decodeFragment(const(char)[] input, char[] buffer, out const(char)[] decoded) nothrow @nogc
{
	if (input.length && input[0] == '#')
		input = input[1 .. $];
	size_t used;
	for (size_t i = 0; i < input.length;) {
		char c = input[i++];
		if (c == '%') {
			if (input.length - i < 2)
				return false;
			const a = hex(input[i]), b = hex(input[i + 1]);
			i += 2;
			if (a < 0 || b < 0)
				return false;
			c = cast(char)(a * 16 + b);
		}
		if (!c || used == buffer.length)
			return false;
		buffer[used++] = c;
	}
	if (!used)
		return false;
	const value = cast(const(char)[]) buffer[0 .. used];
	const(char)[] remaining = value;
	while (remaining.length) {
		uint cp;
		if (!decode(remaining, cp))
			return false;
	}
	decoded = value;
	return true;
}
