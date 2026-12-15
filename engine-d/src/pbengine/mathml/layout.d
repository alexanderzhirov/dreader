/// Bounded native box layout for a defined subset of KaTeX MathML.
module pbengine.mathml.layout;
import pbengine.dom : NodeId, NodeKind, byteEqual;
import pbengine.font : Utf8Range, FontMetrics;
import pbengine.mathml.fonts : MathFace, TokenMetrics, token;
import pbengine.mathml.model;
import pbengine.mathml.rows : measureRow, measureSpace;
import pbengine.mathml.table : measureTable;
import pbengine.mathml.fences : fenceRequested, measureFence;
import pbengine.mathml.accents : wantsAccent, measureAccent;
import pbengine.mathml.lengths : lengthValue;
import std.algorithm.comparison : min, max;

private bool leaf(ref MathContext c, NodeId id, uint size, uint depth) nothrow @nogc
{
	auto b = &c.boxes[id];
	auto tag = c.doc.name(id);
	const isOp = byteEqual(tag, "mo");
	auto ch = c.first(id);
	b.face = MathFace.normal;
	if (byteEqual(tag, "mi") && ch && !c.next(ch)) {
		auto r = Utf8Range(c.doc.text(ch));
		if (!r.empty) {
			r.popFront();
			if (r.empty)
				b.face = MathFace.italic;
		}
	}
	const variant = c.doc.attribute(id, "mathvariant");
	if (variant == "normal")
		b.face = MathFace.normal;
	else if (variant == "italic")
		b.face = MathFace.italic;
	else if (variant == "bold")
		b.face = MathFace.bold;
	else if (variant == "bold-italic")
		b.face = MathFace.boldItalic;
	else if (variant == "double-struck") {
		b.face = MathFace.ams;
		b.exactFace = true;
	} else if (variant == "script")
		b.face = MathFace.script;
	else if (variant == "fraktur")
		b.face = MathFace.fraktur;
	else if (variant == "sans-serif")
		b.face = MathFace.sans;
	else if (variant == "monospace")
		b.face = MathFace.mono;
	else if (variant.length)
		return c.fail(MathError.unsupported, id);
	if (!c.fonts.available(b.face))
		return c.fail(MathError.unsupported, id);
	if (fenceRequested(c, id))
		return measureFence(c, id, size, size * 0.65, size * 0.2);
	// KaTeX encodes TeX mu spacing using these exact mtext sequences.
	if (tag == "mtext" && ch && !c.next(ch) && c.doc.node(ch).kind == NodeKind.text) {
		auto raw = c.doc.text(ch);
		double mu = 0;
		if (raw == " ")
			mu = 3;
		else if (raw == " " || raw == " ")
			mu = 4;
		else if (raw == "  ")
			mu = 5;
		else if (raw == " ⁣")
			mu = -3;
		else if (raw == " ⁣")
			mu = -4;
		else if (raw == " ⁣")
			mu = -5;
		if (mu) {
			b.width = size * mu / 18;
			c.boxes[ch].hidden = true;
			return true;
		}
	}
	double left = isOp ? size * 0.09 : 0, right = left;
	if (isOp) {
		foreach (k, key; ["lspace", "rspace"]) {
			auto raw = c.doc.attribute(id, key);
			if (raw.length) {
				FontMetrics fm;
				double value;
				if (!c.fonts.metrics(size, fm) || !lengthValue(raw, size, fm.xHeight, value))
					return c.fail(MathError.unsupported, id);
				if (k == 0)
					left = value;
				else
					right = value;
			}
		}
	}
	// Some KaTeX overset/underset forms wrap actual MathML elements in a
	// token wrapper. Preserve real nested geometry, not flattened text.
	if (ch && c.doc.node(ch).kind == NodeKind.element) {
		if (variant.length)
			return c.fail(MathError.unsupported, id);
		if (!measureRow(c, id, size, depth, &measure))
			return false;
		for (auto child = ch; child; child = c.next(child))
			c.boxes[child].x += left;
		b.width = max(0.0, b.width + left + right);
		return true;
	}
	if (ch && isOp) {
		const text = c.doc.text(ch);
		// Textstyle sums/products still use the KaTeX Size1 face (their
		// glyphs do not exist in Main). Integral has a Main text-size
		// glyph; use it in inline nondisplay context. Keep the established
		// display renderer's Size1 policy unchanged.
		if (byteEqual(text, "∑") || byteEqual(text, "∏") || (byteEqual(text,
				"∫") && c.displayStyle))
			b.face = MathFace.large1;
	}
	for (; ch; ch = c.next(ch)) {
		if (c.doc.node(ch).kind != NodeKind.text)
			return c.fail(MathError.unsupported, ch);
		auto g = &c.boxes[ch];
		g.size = size;
		g.face = b.face;
		g.drawToken = true;
		g.exactFace = b.exactFace;
		TokenMetrics m;
		if (!token(*c.fonts, g.face, c.doc.text(ch), size, m, null, 0, 0, g.exactFace))
			return c.fail(MathError.glyph, ch);
		g.width = m.width;
		g.ascent = m.above;
		g.descent = m.below;
		g.inkLeft = m.inkLeft;
		g.inkRight = m.inkRight;
		g.hasInk = m.hasInk;
		place(*b, *g, b.width + (isOp && b.width == 0 ? left : 0), 0);
	}
	b.width = max(0.0, b.width + right);
	return true;
}

private bool measureScript(ref MathContext c, NodeId id, uint size, uint depth) nothrow @nogc
{
	const oldDisplay = c.displayStyle;
	c.displayStyle = false;
	scope (exit)
		c.displayStyle = oldDisplay;
	return measure(c, id, size, depth);
}

package bool measure(ref MathContext c, NodeId id, uint size, uint depth = 0) nothrow @nogc
{
	if (depth > 64 || id >= c.boxes.length)
		return c.fail(MathError.limit, id);
	auto node = c.doc.node(id);
	if (node is null || node.kind != NodeKind.element)
		return c.fail(MathError.invalid, id);
	++c.report.measuredNodes;
	auto b = &c.boxes[id];
	b.size = size;
	auto tag = c.doc.name(id);
	const oldDisplay = c.displayStyle;
	scope (exit)
		c.displayStyle = oldDisplay;
	const display = c.doc.attribute(id, "displaystyle");
	if (display.length) {
		if (byteEqual(display, "true"))
			c.displayStyle = true;
		else if (byteEqual(display, "false"))
			c.displayStyle = false;
		else
			return c.fail(MathError.unsupported, id);
	}
	// Never claim arbitrary MathML style or size semantics.
	foreach (attr; ["style", "mathcolor", "mathbackground", "mathsize"])
		if (c.doc.attribute(id, attr).length)
			return c.fail(MathError.unsupported, id);
	foreach (t; ["mi", "mn", "mo", "mtext", "ms"])
		if (byteEqual(tag, t))
			return leaf(c, id, size, depth);
	if (tag == "mspace")
		return measureSpace(c, id, size);
	if (tag == "mtable")
		return measureTable(c, id, size, depth, &measure);
	if (wantsAccent(c, id))
		return measureAccent(c, id, size, depth, &measure);
	auto a = c.first(id);
	auto d = a ? c.next(a) : 0;
	auto e = d ? c.next(d) : 0;
	if (byteEqual(tag, "semantics")) {
		if (!a)
			return c.fail(MathError.invalid, id);
		if (!measure(c, a, size, depth + 1))
			return false;
		place(*b, c.boxes[a], 0, 0);
		for (auto child = d; child; child = c.next(child))
			c.boxes[child].hidden = true;
		return true;
	}
	if (byteEqual(tag, "mfrac")) {
		if (!a || !d || e)
			return c.fail(MathError.invalid, id);
		auto thickness = c.doc.attribute(id, "linethickness");
		double stroke = max(1.0, size * 0.045);
		if (thickness.length) {
			FontMetrics fm;
			if (!c.fonts.metrics(size, fm) || !lengthValue(thickness, size,
					fm.xHeight, stroke) || stroke < 0)
				return c.fail(MathError.unsupported, id);
		}
		auto s = reduced(size, c.displayStyle ? 0.85 : 0.72);
		if (!measureScript(c, a, s, depth + 1) || !measureScript(c, d, s, depth + 1))
			return false;
		auto top = &c.boxes[a];
		auto bottom = &c.boxes[d];
		const w = max(top.width, bottom.width) + size * 0.3;
		b.width = w;
		b.ruleY = -cast(double) size * 0.22;
		b.decoration = stroke > 0 ? Decoration.fraction : Decoration.none;
		b.ruleThickness = stroke;
		const gap = max(2.0, size * 0.13 + stroke / 2);
		place(*b, *top, (w - top.width) / 2, b.ruleY - gap - top.descent);
		place(*b, *bottom, (w - bottom.width) / 2, b.ruleY + gap + bottom.ascent);
		return true;
	}
	const sub = byteEqual(tag, "msub") || byteEqual(tag, "msubsup");
	const sup = byteEqual(tag, "msup") || byteEqual(tag, "msubsup");
	const under = byteEqual(tag, "munder") || byteEqual(tag, "munderover");
	const over = byteEqual(tag, "mover") || byteEqual(tag, "munderover");
	if (sub || sup || under || over) {
		if (!a || !d || ((sub && sup || under && over) ? (!e || c.next(e)) : e != 0))
			return c.fail(MathError.invalid, id);
		if (!measure(c, a, size, depth + 1) || !measureScript(c, d,
				reduced(size, 0.68), depth + 1) || (e && !measureScript(c, e,
				reduced(size, 0.68), depth + 1)))
			return false;
		auto base = &c.boxes[a];
		auto first = &c.boxes[d];
		double width = base.width;
		if (under || over) {
			width = max(width, first.width);
			if (e)
				width = max(width, c.boxes[e].width);
			place(*b, *base, (width - base.width) / 2, 0);
			if (under)
				place(*b, *first, (width - first.width) / 2,
						base.descent + size * 0.08 + first.ascent);
			if (over) {
				auto top = &c.boxes[e ? e : d];
				place(*b, *top, (width - top.width) / 2, -base.ascent - size * 0.08 - top.descent);
			}
		} else {
			place(*b, *base, 0, 0);
			const x = base.width + size * 0.045;
			if (sub)
				place(*b, *first, x, max(size * 0.22,
						base.descent + size * 0.06 + first.ascent * 0.4));
			if (sup) {
				auto top = &c.boxes[e ? e : d];
				double y = min(-cast(double) size * 0.42, -base.ascent + size * 0.12) - top.descent;
				if (sub)
					y = min(y, first.y - first.ascent - size * 0.08 - top.descent);
				place(*b, *top, x, y);
			}
		}
		return true;
	}
	if (tag == "msqrt" || tag == "mroot") {
		if (!a || (tag == "mroot" && (!d || e)))
			return c.fail(MathError.invalid, id);
		b.decoration = Decoration.radical;
		double origin = 0;
		if (tag == "mroot") {
			if (!measureScript(c, d, reduced(size, 0.55), depth + 1))
				return false;
			origin = max(0.0, c.boxes[d].width - size * 0.26);
		}
		b.radicalStartX = origin;
		b.width = origin + size * 0.58;
		if (tag == "mroot") {
			if (!measure(c, a, size, depth + 1))
				return false;
			place(*b, c.boxes[a], b.width, 0);
		} else {
			for (auto child = a; child; child = c.next(child)) {
				if (!measure(c, child, size, depth + 1))
					return false;
				place(*b, c.boxes[child], b.width, 0);
			}
		}
		b.ruleStart = origin + size * 0.48;
		b.ruleY = -max(b.ascent, size * 0.55) - size * 0.12;
		b.ascent = -b.ruleY + size * 0.04;
		if (tag == "mroot") {
			auto degree = &c.boxes[d];
			const bottom = min(-size * 0.35, b.ruleY + size * 0.28);
			place(*b, *degree, 0, bottom - degree.descent);
		}
		return true;
	}
	foreach (t; ["math", "mrow", "mstyle", "mtd", "mphantom"])
		if (byteEqual(tag, t)) {
			if (byteEqual(tag, "mstyle")) {
				const script = c.doc.attribute(id, "scriptlevel");
				if (script.length && !byteEqual(script, "0"))
					return c.fail(MathError.unsupported, id);
			}
			if (!measureRow(c, id, size, depth, &measure))
				return false;
			b.hidden = byteEqual(tag, "mphantom");
			return true;
		}
	return c.fail(MathError.unsupported, id);
}
