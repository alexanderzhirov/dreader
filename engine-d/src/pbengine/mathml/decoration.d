// One source of truth for mathematical rule/radical/accent vector
// geometry, shared by painting and exact ink-bound collection.
module pbengine.mathml.decoration;
import pbengine.mathml.model : Box, Decoration;
import pbengine.vector : Path, Point;
import std.algorithm.comparison : max;

private bool disk(ref Path p, double cx, double cy, double r) nothrow @nogc
{
	const k = 0.5522847498307936;
	return p.moveTo(Point(cx + r, cy)) && p.cubicTo(Point(cx + r, cy + k * r),
			Point(cx + k * r, cy + r), Point(cx, cy + r))
		&& p.cubicTo(Point(cx - k * r, cy + r), Point(cx - r, cy + k * r), Point(cx - r, cy))
		&& p.cubicTo(Point(cx - r, cy - k * r), Point(cx - k * r, cy - r), Point(cx, cy - r))
		&& p.cubicTo(Point(cx + k * r, cy - r), Point(cx + r, cy - k * r), Point(cx + r, cy))
		&& p.close();
}

package bool decorationPath(const ref Box b, ref Path p, double x, double y,
		out double thickness, out bool fill) nothrow @nogc
{
	thickness = b.ruleThickness > 0 ? b.ruleThickness : max(1.0, b.size * 0.045);
	const top = y + b.ruleY, left = x + b.ruleStart, w = b.ruleWidth, h = b.ruleHeight;
	const right = left + w, mid = left + w / 2, cy = top + h / 2;
	final switch (b.decoration) {
	case Decoration.none:
		return true;
	case Decoration.fraction:
		return p.moveTo(Point(x, top)) && p.lineTo(Point(x + b.width, top));
	case Decoration.radical:
		const origin = x + b.radicalStartX, bottom = y + b.descent + b.size * 0.035;
		return p.moveTo(Point(origin + b.size * 0.03, y - b.size * 0.19))
			&& p.lineTo(Point(origin + b.size * 0.14, y - b.size * 0.2))
			&& p.lineTo(Point(origin + b.size * 0.28, bottom))
			&& p.lineTo(Point(left, top)) && p.lineTo(Point(x + b.width, top));
	case Decoration.accentLine:
		return p.moveTo(Point(left, cy)) && p.lineTo(Point(right, cy));
	case Decoration.accentHat:
		return p.moveTo(Point(left, top + h)) && p.lineTo(Point(mid, top))
			&& p.lineTo(Point(right, top + h));
	case Decoration.accentTilde:
		return p.moveTo(Point(left, cy))
			&& p.cubicTo(Point(left + w * 0.2, top - h * 0.2),
					Point(left + w * 0.32, top - h * 0.2), Point(mid, cy))
			&& p.cubicTo(Point(left + w * 0.68, top + h * 1.2),
					Point(left + w * 0.8, top + h * 1.2), Point(right, cy));
	case Decoration.accentArrowRight:
	case Decoration.accentArrowLeft:
		const head = b.decoration == Decoration.accentArrowRight ? right : left;
		const arm = b.decoration == Decoration.accentArrowRight ? head - h : head + h;
		return p.moveTo(Point(left, cy)) && p.lineTo(Point(right, cy))
			&& p.moveTo(Point(arm, top)) && p.lineTo(Point(head, cy))
			&& p.lineTo(Point(arm, top + h));
	case Decoration.accentDot:
	case Decoration.accentDoubleDot:
		fill = true;
		thickness = 0;
		if (b.decoration == Decoration.accentDot)
			return disk(p, mid, cy, h / 2);
		return disk(p, left + h / 2, cy, h / 2) && disk(p, right - h / 2, cy, h / 2);
	case Decoration.accentBraceOver:
	case Decoration.accentBraceUnder:
		const high = b.decoration == Decoration.accentBraceOver ? top : top + h;
		const low = b.decoration == Decoration.accentBraceOver ? top + h : top;
		return p.moveTo(Point(left, low)) && p.cubicTo(Point(left + w * 0.1, low),
				Point(left + w * 0.1, cy), Point(left + w * 0.31, cy))
			&& p.cubicTo(Point(left + w * 0.42, cy), Point(mid - w * 0.035, cy), Point(mid, high))
			&& p.cubicTo(Point(mid + w * 0.035, cy), Point(left + w * 0.58, cy),
					Point(left + w * 0.69, cy)) && p.cubicTo(Point(left + w * 0.9,
					cy), Point(left + w * 0.9, low), Point(right, low));
	}
}
