/// Independent static shape drawing for common mxGraph vertices.
module pbengine.drawio.shapes;
import pbengine.drawio.graph : Cell, Rect;
import pbengine.drawio.style : Shape;
import pbengine.canvas : Canvas2D;
import pbengine.vector : Point;
import std.algorithm.comparison : min, max;

private enum double tau = 6.283185307179586;
private bool polygon(ref Canvas2D c, const(Point)[] ps) nothrow @nogc
{
	if (!ps.length || !c.moveTo(ps[0].x, ps[0].y))
		return false;
	foreach (p; ps[1 .. $])
		if (!c.lineTo(p.x, p.y))
			return false;
	return c.closePath();
}

private bool rectangle(ref Canvas2D c, Rect b, bool rounded) nothrow @nogc
{
	if (!rounded)
		return c.rect(b.x, b.y, b.w, b.h);
	const x = b.x, y = b.y, r = min(b.w, b.h) * .15, w = b.w, h = b.h;
	return c.moveTo(x + r, y) && c.lineTo(x + w - r, y)
		&& c.quadraticCurveTo(x + w, y, x + w, y + r) && c.lineTo(x + w,
				y + h - r) && c.quadraticCurveTo(x + w, y + h, x + w - r, y + h)
		&& c.lineTo(x + r, y + h) && c.quadraticCurveTo(x, y + h, x, y + h - r)
		&& c.lineTo(x, y + r) && c.quadraticCurveTo(x, y, x + r, y) && c.closePath();
}

private bool shapePath(ref Canvas2D c, Shape shape, Rect b, bool rounded) nothrow @nogc
{
	const x = b.x, y = b.y, w = b.w, h = b.h, m = b.center;
	final switch (shape) {
	case Shape.rectangle:
	case Shape.swimlane:
	case Shape.unknown:
		return rectangle(c, b, rounded);
	case Shape.ellipse:
		return c.ellipse(m.x, m.y, w / 2, h / 2, 0, 0, tau) && c.closePath();
	case Shape.diamond: {
			const Point[4] ps = [
				Point(m.x, y), Point(x + w, m.y), Point(m.x, y + h), Point(x, m.y)
			];
			return polygon(c, ps[]);
		}
	case Shape.triangle: {
			const Point[3] ps = [Point(x, y), Point(x + w, m.y), Point(x, y + h)];
			return polygon(c, ps[]);
		}
	case Shape.hexagon: {
			const Point[6] ps = [
				Point(x + w * .25, y), Point(x + w * .75, y), Point(x + w, m.y),
				Point(x + w * .75, y + h), Point(x + w * .25, y + h),
				Point(x, m.y)
			];
			return polygon(c, ps[]);
		}
	case Shape.parallelogram: {
			const Point[4] ps = [
				Point(x + w * .2, y), Point(x + w, y), Point(x + w * .8, y + h),
				Point(x, y + h)
			];
			return polygon(c, ps[]);
		}
	case Shape.cylinder: {
			const e = min(h * .18, 30.0);
			return c.moveTo(x, y + e) && c.bezierCurveTo(x, y - e * .33, x + w,
					y - e * .33, x + w, y + e) && c.lineTo(x + w, y + h - e)
				&& c.bezierCurveTo(x + w, y + h + e * .33, x, y + h + e * .33, x, y + h - e)
				&& c.lineTo(x, y + e) && c.closePath();
		}
	case Shape.text:
	case Shape.group:
		return true;
	}
}

package bool paintVertex(ref Canvas2D c, const ref Cell cell) nothrow @nogc
{
	const s = cell.style, b = cell.box;
	if (s.shape == Shape.text || s.shape == Shape.group)
		return true;
	if (!c.save())
		return false;
	scope (exit)
		c.restore();
	const m = b.center;
	if (s.rotation != 0 && (!c.translate(m.x, m.y)
			|| !c.rotate(s.rotation * tau / 360) || !c.translate(-m.x, -m.y)))
		return false;
	const double[2] dash = [4.0, 4.0];
	if (!c.setGlobalAlpha(s.opacity) || !c.setFillStyle(s.fill.gray)
			|| !c.setStrokeStyle(s.stroke.gray)
			|| !c.setLineWidth(s.strokeWidth) || !c.setLineDash(s.dashed
				? dash[] : null) || !c.beginPath() || !shapePath(c, s.shape, b, s.rounded))
		return false;
	if ((s.fill.visible && !c.fill()) || (s.stroke.visible && !c.stroke()))
		return false;
	if (s.stroke.visible && s.shape == Shape.cylinder) {
		const e = min(b.h * .18, 30.0);
		if (!c.beginPath() || !c.moveTo(b.x, b.y + e) || !c.bezierCurveTo(b.x,
				b.y + e * 2.33, b.x + b.w, b.y + e * 2.33, b.x + b.w, b.y + e) || !c.stroke())
			return false;
	}
	if (s.stroke.visible && s.shape == Shape.swimlane) {
		const line = b.y + min(b.h * .33, 32.0);
		if (!c.beginPath() || !c.moveTo(b.x, line) || !c.lineTo(b.x + b.w, line) || !c.stroke())
			return false;
	}
	return true;
}
