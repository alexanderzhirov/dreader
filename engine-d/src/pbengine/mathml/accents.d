// Native geometric accent layout for the actual KaTeX mover/munder forms.
module pbengine.mathml.accents;
import pbengine.dom : NodeId, NodeKind;
import pbengine.mathml.model;
import std.algorithm.comparison : min, max;

package bool wantsAccent(ref MathContext c, NodeId id) nothrow @nogc
{
	const tag = c.doc.name(id);
	if (tag != "mover" && tag != "munder")
		return false;
	auto flag = c.doc.attribute(id, tag == "mover" ? "accent" : "accentunder");
	if (flag.length && flag != "false")
		return true;
	auto a = c.first(id), d = a ? c.next(a) : 0, t = d ? c.first(d) : 0;
	return t && c.doc.attribute(d, "stretchy") == "true"
		&& (c.doc.text(t) == "⏞" || c.doc.text(t) == "⏟");
}

package bool measureAccent(ref MathContext c, NodeId id, uint size, uint depth, MeasureNode measure) nothrow @nogc
{
	bool under = c.doc.name(id) == "munder";
	auto a = c.first(id), d = a ? c.next(a) : 0, t = d ? c.first(d) : 0;
	if (!a || !d || c.next(d) || !t || c.next(t) || c.doc.name(d) != "mo"
			|| c.doc.node(t).kind != NodeKind.text)
		return c.fail(MathError.unsupported, id);
	auto flag = c.doc.attribute(id, under ? "accentunder" : "accent");
	if (flag.length && flag != "true")
		return c.fail(MathError.unsupported, id);
	if (!measure(c, a, size, depth + 1))
		return false;
	auto b = &c.boxes[id], base = &c.boxes[a];
	const text = c.doc.text(t), stretch = c.doc.attribute(d, "stretchy");
	if (stretch.length && stretch != "true" && stretch != "false")
		return c.fail(MathError.unsupported, id);
	const wide = stretch == "true";
	double w = max(size * 0.36, min(base.width, size * 0.75)), h = size * 0.15;
	Decoration dec;
	if (text == "^" || text == "ˆ" || text == "̂")
		dec = Decoration.accentHat;
	else if (text == "~" || text == "˜" || text == "̃")
		dec = Decoration.accentTilde;
	else if (text == "‾" || text == "ˉ" || text == "¯" || text == "̄") {
		dec = Decoration.accentLine;
		h = 0;
	} else if (text == "⃗" || text == "→") {
		dec = Decoration.accentArrowRight;
		w = max(w, size * 0.48);
	} else if (text == "←") {
		dec = Decoration.accentArrowLeft;
		w = max(w, size * 0.48);
	} else if (text == "˙" || text == "̇") {
		dec = Decoration.accentDot;
		w = h = size * 0.12;
	} else if (text == "¨" || text == "̈") {
		dec = Decoration.accentDoubleDot;
		h = size * 0.12;
		w = size * 0.32;
	} else if (text == "⏞" && !under) {
		dec = Decoration.accentBraceOver;
		h = size * 0.22;
	} else if (text == "⏟" && under) {
		dec = Decoration.accentBraceUnder;
		h = size * 0.22;
	} else
		return c.fail(MathError.unsupported, id);
	if (wide && dec != Decoration.accentDot && dec != Decoration.accentDoubleDot)
		w = max(w, base.width);
	const gap = max(1.0, size * 0.06);
	b.width = max(base.width, w);
	place(*b, *base, (b.width - base.width) / 2, 0);
	b.decoration = dec;
	b.ruleStart = (b.width - w) / 2;
	b.ruleWidth = w;
	b.ruleHeight = h;
	b.ruleThickness = max(1.0, size * 0.045);
	b.ruleY = under ? base.descent + gap : -base.ascent - gap - h;
	const pad = b.ruleThickness / 2;
	b.ascent = max(b.ascent, -b.ruleY + pad);
	b.descent = max(b.descent, b.ruleY + h + pad);
	c.boxes[d].hidden = true;
	++c.report.measuredNodes;
	return true;
}
