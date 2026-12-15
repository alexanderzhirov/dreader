// Horizontal row layout with deferred fences and true signed mspace advances.
module pbengine.mathml.rows;
import pbengine.dom : NodeId, NodeKind, byteEqual;
import pbengine.font : FontMetrics;
import pbengine.mathml.model;
import pbengine.mathml.lengths : lengthValue;
import pbengine.mathml.fences : fenceRequested, measureFence;
import std.algorithm.comparison : max;

package bool measureSpace(ref MathContext c, NodeId id, uint size) nothrow @nogc
{
	auto b = &c.boxes[id];
	if (c.first(id) || c.doc.attribute(id, "linebreak").length)
		return c.fail(MathError.unsupported, id);
	FontMetrics metrics;
	if (!c.fonts.metrics(size, metrics))
		return c.fail(MathError.glyph, id);
	foreach (k, name; ["width", "height", "depth"]) {
		auto value = c.doc.attribute(id, name);
		if (value.length) {
			double n;
			if (!lengthValue(value, size, metrics.xHeight, n) || (k && n < 0))
				return c.fail(MathError.unsupported, id);
			if (k == 0)
				b.width = n;
			else if (k == 1)
				b.ascent = n;
			else
				b.descent = n;
		}
	}
	return true;
}

package bool measureRow(ref MathContext c, NodeId id, uint size, uint depth, MeasureNode measure) nothrow @nogc
{
	auto b = &c.boxes[id];
	double above = 0, below = 0;
	// Fences depend on the completed row content. Measure ordinary children
	// first, then size fences using the real adjacent box extents.
	for (auto child = c.first(id); child; child = c.next(child)) {
		if (fenceRequested(c, child))
			continue;
		if (!measure(c, child, size, depth + 1))
			return false;
		above = max(above, c.boxes[child].ascent);
		below = max(below, c.boxes[child].descent);
	}
	double pen = 0;
	for (auto child = c.first(id); child; child = c.next(child)) {
		if (fenceRequested(c, child)) {
			++c.report.measuredNodes;
			if (!measureFence(c, child, size, above, below))
				return false;
		}
		place(*b, c.boxes[child], pen, 0);
		pen += c.boxes[child].width;
		if (!(pen >= -16384 && pen <= 4_194_304))
			return c.fail(MathError.limit, id);
	}
	// Natural advance can shrink with negative spacing; actual overhang is
	// retained by the separate ink-bound pass.
	b.width = max(0.0, pen);
	return true;
}
