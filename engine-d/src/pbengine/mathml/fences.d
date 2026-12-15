// Real glyph-based stretchy fences: choose a designed KaTeX size face,
// center it on the math axis, and stretch only its vertical dimension
// when the requested content box exceeds the available glyph variants.
module pbengine.mathml.fences;
import pbengine.dom : NodeId, NodeKind, byteEqual;
import pbengine.font : FontMetrics;
import pbengine.mathml.model;
import pbengine.mathml.fonts : MathFace, TokenMetrics, token;
import pbengine.mathml.lengths : lengthValue;
import std.algorithm.comparison : max, min;
import core.stdc.math : fabs;

package bool fenceRequested(ref MathContext c, NodeId id) nothrow @nogc
{
	if (!byteEqual(c.doc.name(id), "mo"))
		return false;
	const stretch = c.doc.attribute(id, "stretchy");
	if (stretch == "false")
		return false;
	return stretch == "true" || c.doc.attribute(id, "fence") == "true";
}

private bool supported(const(char)[] glyph) nothrow @nogc
{
	static immutable string[19] fences = [
		"(", ")", "[", "]", "{", "}", "|", "∣", "‖", "∥", "⟨", "⟩",
		"⌊", "⌋", "⌈", "⌉", "/", "\\", "∕"
	];
	foreach (s; fences)
		if (glyph == s)
			return true;
	return false;
}

package bool measureFence(ref MathContext c, NodeId id, uint size,
		double contentAbove, double contentBelow) nothrow @nogc
{
	auto text = c.first(id);
	if (!text || c.next(text) || c.doc.node(text).kind != NodeKind.text
			|| !supported(c.doc.text(text)))
		return c.fail(MathError.unsupported, id);
	auto glyph = c.doc.text(text);
	auto parent = &c.boxes[id], child = &c.boxes[text];
	parent[0] = Box.init;
	child[0] = Box.init;
	parent.size = size;
	child.size = size;
	child.drawToken = true;
	child.exactFace = true;
	FontMetrics fm;
	if (!c.fonts.metrics(size, fm))
		return c.fail(MathError.glyph, id);
	const axis = size * 0.25;
	double required = max(size * 0.9, 2 * (max(contentAbove - axis,
			contentBelow + axis) + size * 0.07));
	double minimum = 0, maximum = 16384;
	bool parseLimit(const(char)[] attr, ref double v) nothrow @nogc
	{
		auto raw = c.doc.attribute(id, attr);
		if (!raw.length)
			return true;
		if (attr == "maxsize" && raw == "infinity") {
			v = 16384;
			return true;
		}
		return lengthValue(raw, size, fm.xHeight, v) && v >= 0;
	}

	if (!parseLimit("minsize", minimum) || !parseLimit("maxsize", maximum) || maximum < minimum)
		return c.fail(MathError.unsupported, id);
	required = min(maximum, max(minimum, required));
	if (required <= 0)
		return c.fail(MathError.unsupported, id);
	double best = double.infinity;
	MathFace selected;
	TokenMetrics metrics;
	bool found;
	static immutable MathFace[5] faces = [
		MathFace.normal, MathFace.large1, MathFace.large2, MathFace.large3,
		MathFace.large4
	];
	foreach (face; faces) {
		TokenMetrics m;
		if (!token(*c.fonts, face, glyph, size, m, null, 0, 0, true)
				|| !m.hasInk || m.above + m.below <= 0)
			continue;
		const h = m.above + m.below;
		// Pick the designed shape closest to the desired height, preferring
		// the same/smaller width when candidates are tied.
		const cost = fabs(h - required) + (h < required ? max(0.0, required - h) * 0.15 : 0);
		if (!found || cost < best) {
			best = cost;
			selected = face;
			metrics = m;
			found = true;
		}
	}
	if (!found)
		return c.fail(MathError.glyph, id);
	const sy = required / (metrics.above + metrics.below);
	if (!(sy > 0 && sy <= 4096))
		return c.fail(MathError.limit, id);
	child.face = selected;
	child.tokenScaleY = sy;
	child.width = metrics.width;
	child.ascent = metrics.above * sy;
	child.descent = metrics.below * sy;
	child.inkLeft = metrics.inkLeft;
	child.inkRight = metrics.inkRight;
	child.hasInk = metrics.hasInk;
	double left = size * 0.035, right = left;
	foreach (k, name; ["lspace", "rspace"]) {
		auto raw = c.doc.attribute(id, name);
		if (raw.length) {
			double n;
			if (!lengthValue(raw, size, fm.xHeight, n))
				return c.fail(MathError.unsupported, id);
			if (k == 0)
				left = n;
			else
				right = n;
		}
	}
	// Glyph ink center, not its font baseline, aligns to the math axis.
	place(*parent, *child, left, -axis + (child.ascent - child.descent) / 2);
	parent.width = max(0.0, left + child.width + right);
	return true;
}
