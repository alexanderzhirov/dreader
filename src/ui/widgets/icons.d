/// Monochrome vector icons drawn with the engine's anti-aliased rasterizer,
/// so they stay crisp at every screen size and orientation.
module ui.widgets.icons;

import pbengine.surface : GraySurface;
import pbengine.vector : Path, Point, fillPath, strokePath, LineCap, LineJoin;
import ui.widgets.geometry : Rect;
import std.algorithm.comparison : min;

private enum double arc = 0.5522847498; // cubic Bézier circle constant

private bool circle(ref Path path, Point c, double r) nothrow @nogc
{
	const k = r * arc;
	return path.moveTo(Point(c.x + r, c.y)) && path.cubicTo(Point(c.x + r,
			c.y + k), Point(c.x + k, c.y + r), Point(c.x, c.y + r))
		&& path.cubicTo(Point(c.x - k, c.y + r), Point(c.x - r, c.y + k), Point(c.x - r, c.y))
		&& path.cubicTo(Point(c.x - r, c.y - k), Point(c.x - k, c.y - r), Point(c.x, c.y - r))
		&& path.cubicTo(Point(c.x + k, c.y - r), Point(c.x + r, c.y - k), Point(c.x + r, c.y))
		&& path.close();
}

/// Camera: a rounded body with a viewfinder hump, lens ring and flash dot,
/// centered in `box`. Sized and weighted like a 30 px header caption
/// (about the cap height, a text-stem stroke), so it reads as part of the
/// header text rather than a heavy symbol. Design grid 48×36 units.
bool drawCamera(ref GraySurface target, Rect box, ubyte shade) nothrow @nogc
{
	if (box.empty || !target.valid)
		return false;
	const u = min(box.h * 0.36 / 36.0, box.w * 0.5 / 48.0);
	const ox = box.x + (box.w - 48 * u) / 2, oy = box.y + (box.h - 36 * u) / 2;
	Point at(double x, double y) nothrow @nogc
	{
		return Point(ox + x * u, oy + y * u);
	}

	// Body outline (rounded rectangle) joined with the viewfinder hump.
	enum double r = 5;
	Path body;
	const k = r * arc;
	const ok = body.moveTo(at(r, 9)) && body.lineTo(at(15, 9))
		&& body.lineTo(at(18.5, 3)) && body.lineTo(at(29.5, 3))
		&& body.lineTo(at(33, 9)) && body.lineTo(at(48 - r, 9))
		&& body.cubicTo(at(48 - r + k, 9), at(48, 9 + r - k), at(48, 9 + r))
		&& body.lineTo(at(48, 36 - r)) && body.cubicTo(at(48, 36 - r + k),
				at(48 - r + k, 36), at(48 - r, 36)) && body.lineTo(at(r, 36))
		&& body.cubicTo(at(r - k, 36), at(0, 36 - r + k), at(0, 36 - r))
		&& body.lineTo(at(0, 9 + r)) && body.cubicTo(at(0, 9 + r - k), at(r - k, 9), at(r, 9))
		&& body.close();
	Path lens, flash;
	return ok && circle(lens, at(24, 22), 7.5) && circle(flash, at(40, 15),
			1.9) && strokePath(target, body, 2.6 * u, shade, 255, LineCap.round,
			LineJoin.round) && strokePath(target, lens, 2.6 * u, shade, 255,
			LineCap.round, LineJoin.round) && fillPath(target, flash, shade);
}

enum Arrow : ubyte {
	left,
	up,
	down,
	right
}

/// A solid triangular arrow with softened corners, centered in `box`.
bool drawArrow(ref GraySurface target, Rect box, Arrow direction, ubyte shade) nothrow @nogc
{
	if (box.empty || !target.valid)
		return false;
	const size = min(box.w, box.h) * 0.34;
	const along = size * 0.5, across = size * 0.6;
	const cx = box.x + box.w / 2.0, cy = box.y + box.h / 2.0;
	Point tip, first, second;
	final switch (direction) {
	case Arrow.left:
		tip = Point(cx - along, cy);
		first = Point(cx + along, cy - across);
		second = Point(cx + along, cy + across);
		break;
	case Arrow.right:
		tip = Point(cx + along, cy);
		first = Point(cx - along, cy - across);
		second = Point(cx - along, cy + across);
		break;
	case Arrow.up:
		tip = Point(cx, cy - along);
		first = Point(cx - across, cy + along);
		second = Point(cx + across, cy + along);
		break;
	case Arrow.down:
		tip = Point(cx, cy + along);
		first = Point(cx - across, cy - along);
		second = Point(cx + across, cy - along);
		break;
	}
	Path triangle;
	return triangle.moveTo(tip) && triangle.lineTo(first)
		&& triangle.lineTo(second) && triangle.close() && fillPath(target,
				triangle, shade) && strokePath(target, triangle, size * 0.1,
				shade, 255, LineCap.round, LineJoin.round);
}

unittest {
	// Each arrow is inked toward its tip and leaves the opposite edge paper.
	foreach (direction; [Arrow.left, Arrow.up, Arrow.down, Arrow.right]) {
		GraySurface a;
		assert(a.create(100, 100));
		a.clear();
		assert(drawArrow(a, Rect(0, 0, 100, 100), direction, 18));
		assert(a.pixels[50 * 100 + 50] < 128, "arrow body");
		const tip = direction == Arrow.left ? 50 * 100 + 36 : direction == Arrow.right
			? 50 * 100 + 63 : direction == Arrow.up ? 36 * 100 + 50 : 63 * 100 + 50;
		const corner = direction == Arrow.left ? 22 * 100 + 36 : direction == Arrow.right
			? 22 * 100 + 63 : direction == Arrow.up ? 36 * 100 + 22 : 63 * 100 + 22;
		assert(a.pixels[tip] < 200 && a.pixels[corner] > 200, "arrow points the wrong way");
	}
}

unittest {
	GraySurface s;
	assert(s.create(124, 93));
	s.clear();
	assert(drawCamera(s, Rect(0, 0, 124, 93), 18));
	size_t dark;
	foreach (p; s.pixels)
		if (p < 128)
			++dark;
	assert(dark > 100 && dark < 124 * 93 / 6, "camera icon ink");
	// Lens center stays paper: the ring is stroked, not filled.
	assert(s.pixels[cast(size_t)(93 / 2 + 2) * 124 + 62] > 200);
}
