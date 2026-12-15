// Narrow actual HTML block-flow measurement for local diagram containers.
// The contract is deliberately smaller than browser CSS: ordinary blocks,
// static flow, widths, margins/padding, single-line text and SVG replaced children. Unsupported
// layout-changing styles fail rather than supplying invented dimensions.
module pbengine.webgeometry.htmlbox;

import pbengine.dom : DocumentView, Document, NodeId, NodeKind, DomNamespace, asciiEqual;
import pbengine.css : StyleSheetView, StyleSheet, CascadedStyle, CssDiagnostic, cascade;
import pbengine.svg : SvgViewport;
import pbengine.webdom : GeometryRect;
import pbengine.font : Font, GlyphView;
import std.algorithm.comparison : min, max;
import core.stdc.stdlib : strtod;
import core.stdc.string : memcpy;
import core.stdc.math : isfinite;
import core.stdc.stdio : fprintf, stderr;

private enum double maxExtent = 16_000_000;
private enum LengthKind : ubyte {
	automatic,
	px,
	percent
}

private struct Length {
	LengthKind kind;
	double value = 0;
}

private struct BoxStyle {
	Length width, height, minWidth, maxWidth;
	Length[4] margin, padding; // top/right/bottom/left
	uint size;
	bool hidden, borderBox, inlineFlow;
}

private bool oneOf(Names...)(const(char)[] s) pure nothrow @safe
{
	static foreach (n; Names)
		if (asciiEqual(s, n))
			return true;
	return false;
}

private bool white(char c) pure nothrow @safe
{
	return c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\f';
}

private const(char)[] trim(const(char)[] s) pure nothrow @safe
{
	while (s.length && white(s[0]))
		s = s[1 .. $];
	while (s.length && white(s[$ - 1]))
		s = s[0 .. $ - 1];
	return s;
}

private bool valid(double v) nothrow
{
	return isfinite(v) && v >= 0 && v <= maxExtent;
}

private bool lengthValue(const(char)[] input, out Length value,
		bool allowAuto = true, bool attribute = false) nothrow
{
	auto text = trim(input);
	if (allowAuto && (!text.length || asciiEqual(text, "auto") || asciiEqual(text, "none")))
		return true;
	if (!text.length || text.length >= 64)
		return false;
	char[64] bytes = 0;
	memcpy(bytes.ptr, text.ptr, text.length);
	char* end;
	const number = strtod(bytes.ptr, &end);
	if (end == bytes.ptr || !valid(number))
		return false;
	if (*end == '%') {
		value = Length(LengthKind.percent, number);
		++end;
	} else if (end[0] == 'p' && end[1] == 'x') {
		value = Length(LengthKind.px, number);
		end += 2;
	} else if ((attribute || number == 0) && !*end)
		value = Length(LengthKind.px, number);
	else
		return false;
	return !*end;
}

private double resolve(Length l, double base, double fallback = 0) pure nothrow @safe
{
	return l.kind == LengthKind.px ? l.value : l.kind == LengthKind.percent
		? base * l.value / 100 : fallback;
}

private bool shorthand(const(char)[] raw, ref Length[4] edges, bool allowAuto) nothrow
{
	Length[4] v;
	size_t n, at;
	while (at < raw.length) {
		while (at < raw.length && white(raw[at]))
			++at;
		if (at == raw.length)
			break;
		const begin = at;
		while (at < raw.length && !white(raw[at]))
			++at;
		if (n == 4 || !lengthValue(raw[begin .. at], v[n++], allowAuto))
			return false;
	}
	if (!n)
		return false;
	edges[0] = v[0];
	edges[1] = n == 1 ? v[0] : v[1];
	edges[2] = n < 3 ? v[0] : v[2];
	edges[3] = n < 4 ? edges[1] : v[3];
	return true;
}

private int side(const(char)[] p, const(char)[] prefix) pure nothrow @safe
{
	if (p.length <= prefix.length || !asciiEqual(p[0 .. prefix.length], prefix))
		return -1;
	const suffix = p[prefix.length .. $];
	return asciiEqual(suffix, "top") ? 0 : asciiEqual(suffix, "right")
		? 1 : asciiEqual(suffix, "bottom") ? 2 : asciiEqual(suffix, "left") ? 3 : -1;
}

private bool resolveStyle(const Document doc, NodeId id, const StyleSheet sheet,
		uint inherited, out BoxStyle s) nothrow
{
	s.size = inherited;
	const tag = doc.name(id);
	s.hidden = oneOf!("head", "style", "script", "title", "meta", "link", "template")(tag);
	if (!s.hidden && !oneOf!("html", "body", "div", "main", "section",
			"article", "header", "footer", "aside", "p", "pre", "h1", "h2",
			"h3", "h4", "h5", "h6", "svg")(tag))
		s.inlineFlow = true;
	CascadedStyle properties;
	scope (exit)
		properties.dispose();
	CssDiagnostic issue;
	if (!cascade(doc, id, sheet, properties, issue))
		return false;
	// Cascade exposes winning entries; shorthand and longhand are handled in
	// declaration order for this supported subset (no CSS layout engine
	// claims beyond the narrow local block model).
	foreach (const ref e; properties.entries) {
		auto name = properties.text(e.property), value = trim(properties.text(e.value));
		if (asciiEqual(name, "display")) {
			if (asciiEqual(value, "none"))
				s.hidden = true;
			else if (asciiEqual(value, "block"))
				s.inlineFlow = false;
			else if (asciiEqual(value, "inline"))
				s.inlineFlow = true;
			else
				return false;
		} else if (asciiEqual(name, "position")) {
			if (!oneOf!("static", "relative")(value))
				return false;
		} else if (oneOf!("top", "right", "bottom", "left", "inset")(name)) {
			if (!oneOf!("auto", "0", "0px")(value))
				return false;
		} else if (asciiEqual(name, "float")) {
			if (!asciiEqual(value, "none"))
				return false;
		} else if (asciiEqual(name, "transform")) {
			if (!asciiEqual(value, "none"))
				return false;
		} else if (oneOf!("width", "height", "min-width", "max-width")(name)) {
			Length l;
			if (!lengthValue(value, l))
				return false;
			if (asciiEqual(name, "width"))
				s.width = l;
			else if (asciiEqual(name, "height"))
				s.height = l;
			else if (asciiEqual(name, "min-width"))
				s.minWidth = l;
			else
				s.maxWidth = l;
		} else if (asciiEqual(name, "margin")) {
			if (!shorthand(value, s.margin, false))
				return false;
		} else if (asciiEqual(name, "padding")) {
			if (!shorthand(value, s.padding, false))
				return false;
		} else if (side(name, "margin-") >= 0) {
			if (!lengthValue(value, s.margin[side(name, "margin-")], false))
				return false;
		} else if (side(name, "padding-") >= 0) {
			if (!lengthValue(value, s.padding[side(name, "padding-")], false))
				return false;
		} else if (asciiEqual(name, "box-sizing")) {
			if (asciiEqual(value, "border-box"))
				s.borderBox = true;
			else if (!asciiEqual(value, "content-box"))
				return false;
		} else if (oneOf!("border", "border-width", "border-top",
				"border-right", "border-bottom", "border-left", "border-top-width",
				"border-right-width", "border-bottom-width", "border-left-width")(name)) {
			if (!oneOf!("none", "0", "0px")(value))
				return false;
		} else if (asciiEqual(name, "font-size")) {
			Length l;
			if (!asciiEqual(value, "inherit")) {
				if (!lengthValue(value, l, false))
					return false;
				const n = resolve(l, inherited);
				if (!(n >= 1 && n <= 512))
					return false;
				s.size = cast(uint)(n + 0.5);
			}
		} else if (asciiEqual(name, "white-space")) {
			if (!asciiEqual(value, "normal"))
				return false;
		} else if (asciiEqual(name, "line-height")) {
			if (!asciiEqual(value, "normal"))
				return false;
		} else if (oneOf!("min-height", "max-height", "columns",
				"column-count", "column-width", "writing-mode")(name))
			return false;
	}
	return true;
}

private bool nextScalar(ref const(char)[] text, out dchar cp) pure nothrow @safe
{
	if (!text.length)
		return false;
	const a = cast(ubyte) text[0];
	if (a < 128) {
		cp = a;
		text = text[1 .. $];
		return true;
	}
	uint n, x, lowest;
	if (a >= 0xc2 && a <= 0xdf) {
		n = 2;
		x = a & 31;
		lowest = 0x80;
	} else if (a >= 0xe0 && a <= 0xef) {
		n = 3;
		x = a & 15;
		lowest = 0x800;
	} else if (a >= 0xf0 && a <= 0xf4) {
		n = 4;
		x = a & 7;
		lowest = 0x10000;
	} else
		return false;
	if (n > text.length)
		return false;
	foreach (c; text[1 .. n]) {
		const b = cast(ubyte) c;
		if ((b & 0xc0) != 0x80)
			return false;
		x = (x << 6) | (b & 63);
	}
	if (x < lowest || x > 0x10ffff || (x >= 0xd800 && x <= 0xdfff))
		return false;
	cp = cast(dchar) x;
	text = text[n .. $];
	return true;
}

private struct InlineLine {
	double width = 0, height = 0, total = 0;
	bool pending;
	void flush() pure nothrow @safe
	{
		total += height;
		width = height = 0;
		pending = false;
	}
}

private struct Measure {
	DocumentView doc;
	StyleSheetView sheet;
	Font* font;
	NodeId wanted;
	GeometryRect result;
	bool found;
	size_t examined, characters;

nothrow:
	bool glyph(dchar cp, uint size, out double advance, out double height)
	{
		if (!font.setSize(size))
			return false;
		GlyphView g;
		if (!font.glyph(cp, g) || g.advance64 < 0)
			return false;
		advance = (g.advance64 + 32L) / 64;
		const above = max(cast(int) size, g.top);
		const below = max(cast(int) size / 4 + 2, cast(int) g.rows - g.top);
		height = above + below;
		return valid(advance) && valid(height);
	}

	bool addText(const(char)[] text, uint size, double available, ref InlineLine line)
	{
		while (text.length) {
			if (++characters > 100_000)
				return false;
			dchar cp;
			if (!nextScalar(text, cp))
				return false;
			if (cp < 128 && white(cast(char) cp)) {
				line.pending = true;
				continue;
			}
			double advance, height;
			if (!glyph(cp, size, advance, height))
				return false;
			if (line.pending && line.width) {
				double gap, gapHeight;
				if (!glyph(' ', size, gap, gapHeight))
					return false;
				if (line.width + gap + advance > available)
					return false;
				line.width += gap;
				line.height = max(line.height, gapHeight);
			}
			if (line.width + advance > available)
				return false;
			line.pending = false;
			line.width += advance;
			line.height = max(line.height, height);
			if (!valid(line.total) || !valid(line.width))
				return false;
		}
		return true;
	}

	bool inlineText(NodeId id, uint size, double available, ref InlineLine line, uint depth)
	{
		if (depth > 128 || ++examined > 16_384)
			return false;
		if (id == wanted)
			return false; // this host exposes block boxes, not inline fragments
		auto n = doc.node(id);
		if (n.kind == NodeKind.text)
			return addText(doc.text(id), size, available, line);
		if (n.kind != NodeKind.element)
			return true;
		if (asciiEqual(doc.name(id), "br")) {
			line.flush();
			return true;
		}
		if (!oneOf!("span", "em", "strong", "b", "i", "code", "a", "small")(doc.name(id)))
			return false;
		BoxStyle s;
		if (!resolveStyle(doc, id, sheet, size, s))
			return false;
		if (s.hidden)
			return true;
		if (!s.inlineFlow || s.width.kind != LengthKind.automatic
				|| s.height.kind != LengthKind.automatic)
			return false;
		foreach (m; s.margin)
			if (m.kind != LengthKind.automatic)
				return false;
		foreach (p; s.padding)
			if (p.kind != LengthKind.automatic)
				return false;
		for (NodeId child = n.firstChild; child; child = doc.node(child).nextSibling)
			if (!inlineText(child, s.size, available, line, depth + 1))
				return false;
		return true;
	}

	bool block(NodeId id, double x, double y, double containingW,
			double containingH, uint inherited, out double occupied, uint depth)
	{
		occupied = 0;
		if (depth > 128 || ++examined > 16_384)
			return false;
		const node = doc.node(id);
		if (node is null || node.kind != NodeKind.element)
			return false;
		BoxStyle s;
		if (!resolveStyle(doc, id, sheet, inherited, s)) {
			auto tag = doc.name(id);
			fprintf(stderr, "HTMLBOX style unsupported node=%u tag=%.*s\n", id,
					cast(int) tag.length, tag.ptr);
			return false;
		}
		if (s.hidden) {
			if (id == wanted) {
				result = GeometryRect.init;
				found = true;
			}
			return true;
		}
		const svg = node.namespaceId == DomNamespace.svg && asciiEqual(doc.name(id), "svg");
		if (!svg && node.namespaceId != DomNamespace.html)
			return false;
		if (s.inlineFlow && !svg)
			return false;
		double[4] margin, padding;
		foreach (i; 0 .. 4) {
			margin[i] = resolve(s.margin[i], containingW);
			padding[i] = resolve(s.padding[i], containingW);
			if (!valid(margin[i]) || !valid(padding[i]))
				return false;
		}
		Length w = s.width, h = s.height;
		if (svg) {
			if (w.kind == LengthKind.automatic && !lengthValue(doc.attribute(id,
					"width"), w, true, true))
				return false;
			if (h.kind == LengthKind.automatic && !lengthValue(doc.attribute(id,
					"height"), h, true, true))
				return false;
		}
		const horizontal = padding[1] + padding[3], vertical = padding[0] + padding[2];
		const room = max(0.0, containingW - margin[1] - margin[3] - horizontal);
		double contentW = resolve(w, containingW, svg ? 300.0 : room);
		if (w.kind != LengthKind.automatic && s.borderBox)
			contentW = max(0.0, contentW - horizontal);
		if (s.maxWidth.kind != LengthKind.automatic)
			contentW = min(contentW, max(0.0, resolve(s.maxWidth,
					containingW) - (s.borderBox ? horizontal : 0)));
		if (s.minWidth.kind != LengthKind.automatic)
			contentW = max(contentW, max(0.0, resolve(s.minWidth,
					containingW) - (s.borderBox ? horizontal : 0)));
		if (!valid(contentW))
			return false;
		const left = x + margin[3], top = y + margin[0];
		double contentH = 0;
		const explicitHeight = h.kind != LengthKind.automatic
			&& (h.kind != LengthKind.percent || containingH >= 0);
		if (explicitHeight) {
			contentH = resolve(h, max(0.0, containingH));
			if (s.borderBox)
				contentH = max(0.0, contentH - vertical);
		}
		if (svg) {
			if (!explicitHeight)
				contentH = 150; // intrinsic HTML SVG viewport
		} else {
			InlineLine line;
			for (NodeId child = node.firstChild; child; child = doc.node(child).nextSibling) {
				auto n = doc.node(child);
				if (n.kind == NodeKind.text) {
					if (!addText(doc.text(child), s.size, contentW, line))
						return false;
				} else if (n.kind == NodeKind.element) {
					if (oneOf!("span", "em", "strong", "b", "i", "code", "a",
							"small", "br")(doc.name(child))) {
						if (!inlineText(child, s.size, contentW, line, depth + 1))
							return false;
					} else {
						line.flush();
						double extent;
						if (!block(child, left + padding[3], top + padding[0] + line.total,
								contentW, explicitHeight ? contentH : -1, s.size, extent, depth + 1))
							return false;
						line.total += extent;
					}
				}
			}
			line.flush();
			if (!explicitHeight)
				contentH = line.total;
		}
		const fullW = contentW + horizontal, fullH = contentH + vertical;
		occupied = margin[0] + fullH + margin[2];
		if (!valid(fullW) || !valid(fullH) || !valid(occupied) || !valid(left) || !valid(top))
			return false;
		if (id == wanted) {
			result = GeometryRect(left, top, fullW, fullH);
			found = true;
		}
		return true;
	}
}

bool measureHtmlBlock(const Document doc, NodeId id, const StyleSheet sheet,
		ref Font font, SvgViewport viewport, out GeometryRect result) nothrow
{
	if (!font.pixelSize || !valid(viewport.width) || !valid(viewport.height)
			|| !viewport.width || !viewport.height)
		return false;
	const original = font.pixelSize;
	scope (exit)
		font.setSize(original);
	Measure flow;
	flow.doc = doc;
	flow.sheet = sheet;
	flow.font = &font;
	flow.wanted = id;
	double y = viewport.y;
	for (NodeId child = doc.node(doc.root).firstChild; child; child = doc.node(child).nextSibling) {
		if (doc.node(child).kind != NodeKind.element)
			continue;
		double occupied;
		if (!flow.block(child, viewport.x, y, viewport.width, viewport.height,
				original, occupied, 0))
			return false;
		y += occupied;
	}
	if (!flow.found)
		return false;
	result = flow.result;
	return true;
}
