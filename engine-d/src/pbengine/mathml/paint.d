module pbengine.mathml.paint;
import pbengine.dom : NodeId;
import pbengine.mathml.model;
import pbengine.mathml.fonts : TokenMetrics, token;
import pbengine.surface : GraySurface;
import pbengine.vector : Path, fillPath, strokePath, LineCap, LineJoin;
import pbengine.mathml.decoration : decorationPath;
import std.algorithm.comparison : max;

package bool paint(ref MathContext c, NodeId id, ref GraySurface s, double x, double y) nothrow @nogc
{
	auto b = &c.boxes[id];
	if (b.hidden)
		return true;
	x += b.x;
	y += b.y;
	if (b.drawToken) {
		TokenMetrics m;
		return token(*c.fonts, b.face, c.doc.text(id), b.size, m, &s, x, y,
				b.exactFace, b.tokenScaleX, b.tokenScaleY) || c.fail(MathError.glyph, id);
	}
	if (b.decoration != Decoration.none) {
		Path path;
		double thickness;
		bool filled;
		if (!decorationPath(*b, path, x, y, thickness, filled) || !(filled
				? fillPath(s, path, 0) : strokePath(s, path, thickness, 0, 255,
				LineCap.butt, LineJoin.round)))
			return c.fail(MathError.paint, id);
	}
	for (auto child = c.first(id); child; child = c.next(child))
		if (!paint(c, child, s, x, y))
			return false;
	return true;
}
