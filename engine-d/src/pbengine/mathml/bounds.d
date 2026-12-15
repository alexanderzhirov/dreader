// Measure the actual placed token masks and the decoration strokes.
// Advance rectangles alone can clip italic bearings, roots and fractions.
module pbengine.mathml.bounds;

import pbengine.mathml.model;
import pbengine.dom : NodeId;
import pbengine.vector : Path;
import pbengine.mathml.decoration : decorationPath;
import std.algorithm.comparison : min, max;
import std.math : floor, ceil, isFinite;

private struct InkBounds {
	double left = 0, top = 0, right = 0, bottom = 0;
	bool valid = true, hasInk;
nothrow @nogc:
	void include(double l, double t, double r, double b)
	{
		if (!isFinite(l) || !isFinite(t) || !isFinite(r) || !isFinite(b) || r < l || b < t) {
			valid = false;
			return;
		}
		if (!hasInk) {
			left = l;
			top = t;
			right = r;
			bottom = b;
			hasInk = true;
			return;
		}
		left = min(left, l);
		top = min(top, t);
		right = max(right, r);
		bottom = max(bottom, b);
	}
}

private bool collect(ref MathContext c, NodeId id, double x, double y, ref InkBounds ink, uint depth) nothrow @nogc
{
	if (depth > 128 || !id || id >= c.boxes.length)
		return c.fail(MathError.limit, id);
	const b = &c.boxes[id];
	if (b.hidden)
		return true;
	x += b.x;
	y += b.y;
	if (b.drawToken) {
		// Token paint rounds each positive absolute pen position; the
		// final one-pixel coverage guard covers this subpixel movement.
		if (b.hasInk)
			ink.include(x + b.inkLeft, y - b.ascent, x + b.inkRight, y + b.descent);
		return ink.valid || c.fail(MathError.invalid, id);
	}
	if (b.decoration != Decoration.none) {
		Path path;
		double thickness;
		bool filled;
		if (!decorationPath(*b, path, x, y, thickness, filled))
			return c.fail(MathError.paint, id);
		const radius = filled ? 0.0 : thickness / 2;
		foreach (point; path.points)
			ink.include(point.x - radius, point.y - radius, point.x + radius, point.y + radius);
		if (!ink.valid)
			return c.fail(MathError.invalid, id);
	}
	for (auto child = c.first(id); child; child = c.next(child))
		if (!collect(c, child, x, y, ink, depth + 1))
			return false;
	return true;
}

/// Rect in integer pixels relative to the original formula origin and
/// baseline (x=0, y=0). Natural advances/allotted extents are retained even
/// for invisible mphantom/reserved space. Include one coverage pixel around
/// real ink/bearings; no arbitrary viewport-sized padding is introduced.
package struct TightMathBox {
	uint width, ascent, descent;
	double originX = 0;
}

package bool tightBox(ref MathContext c, NodeId root, out TightMathBox result) nothrow @nogc
{
	InkBounds ink;
	if (!collect(c, root, 0, 0, ink, 0))
		return false;
	const b = c.boxes[root];
	if (!isFinite(b.width) || !isFinite(b.ascent) || !isFinite(b.descent)
			|| b.width < 0 || b.ascent < 0 || b.descent < 0)
		return c.fail(MathError.invalid, root);
	const left = floor(min(0.0, ink.hasInk ? ink.left : 0)) - 1;
	const right = ceil(max(b.width, ink.hasInk ? ink.right : b.width)) + 1;
	const top = floor(min(-b.ascent, ink.hasInk ? ink.top : -b.ascent)) - 1;
	const bottom = ceil(max(b.descent, ink.hasInk ? ink.bottom : b.descent)) + 1;
	if (!isFinite(right - left) || !isFinite(bottom - top) || right <= left
			|| bottom <= top || right - left > uint.max || -top > uint.max || bottom > uint.max)
		return c.fail(MathError.limit, root);
	result = TightMathBox(cast(uint)(right - left), cast(uint)(-top), cast(uint) bottom, -left);
	return true;
}
