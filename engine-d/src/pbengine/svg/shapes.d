// Primitive shapes -> shared flattened vector path. All numeric attributes
// use SVG user units or px; percentages require an explicit viewport.
module pbengine.svg.shapes;
import pbengine.dom : Document, NodeId, asciiEqual;
import pbengine.vector : Matrix, Point, Path;
import pbengine.svg.numbers;
import pbengine.svg.path;
import std.algorithm.comparison : min;

package:
nothrow @nogc:
enum ShapeStatus : ubyte {
	ok,
	unsupported,
	invalid
}

bool numberAttr(const Document doc, NodeId id, const(char)[] key, double fallback, out double value)
{
	auto attr = doc.attribute(id, key);
	if (!attr.length) {
		value = fallback;
		return true;
	}
	return scalar(attr, value);
}

public bool svgNodeTransform(const Document doc, NodeId id, out Matrix m)
{
	return parseSvgTransform(doc.attribute(id, "transform"), m);
}

bool ellipse(ref PathBuilder b, double x, double y, double rx, double ry)
{
	if (rx <= 0 || ry <= 0)
		return true;
	const k = 0.5522847498307936;
	return b.move(Point(x + rx, y)) && b.cubic(Point(x + rx, y + k * ry),
			Point(x + k * rx, y + ry), Point(x, y + ry))
		&& b.cubic(Point(x - k * rx, y + ry), Point(x - rx, y + k * ry), Point(x - rx, y))
		&& b.cubic(Point(x - rx, y - k * ry), Point(x - k * rx, y - ry), Point(x, y - ry))
		&& b.cubic(Point(x + k * rx, y - ry), Point(x + rx, y - k * ry), Point(x + rx, y))
		&& b.close();
}

bool roundedRect(ref PathBuilder b, double x, double y, double w, double h, double rx, double ry)
{
	if (w <= 0 || h <= 0)
		return true;
	if (rx <= 0 || ry <= 0)
		return b.move(Point(x, y)) && b.line(Point(x + w, y))
			&& b.line(Point(x + w, y + h)) && b.line(Point(x, y + h)) && b.close();
	rx = min(rx, w / 2);
	ry = min(ry, h / 2);
	const k = 0.5522847498307936;
	return b.move(Point(x + rx, y)) && b.line(Point(x + w - rx, y))
		&& b.cubic(Point(x + w - rx + k * rx, y), Point(x + w, y + ry - k * ry), Point(x + w, y + ry))
		&& b.line(Point(x + w, y + h - ry)) && b.cubic(Point(x + w,
				y + h - ry + k * ry), Point(x + w - rx + k * rx, y + h), Point(x + w - rx, y + h))
		&& b.line(Point(x + rx, y + h)) && b.cubic(Point(x + rx - k * rx, y + h),
				Point(x, y + h - ry + k * ry), Point(x, y + h - ry))
		&& b.line(Point(x, y + ry)) && b.cubic(Point(x, y + ry - k * ry),
				Point(x + rx - k * rx, y), Point(x + rx, y)) && b.close();
}
/// `cssRx`/`cssRy` are the computed CSS geometry properties of a rect or
/// ellipse (NaN: use the attributes); the cascade already lets CSS
/// override the presentation attributes.
ShapeStatus shapePath(const Document doc, NodeId id, Matrix transform, ref Path path,
		double cssRx = double.nan, double cssRy = double.nan)
{
	auto tag = doc.name(id);
	PathBuilder b = PathBuilder(&path, transform);
	double x, y, w, h, rx, ry;
	bool num(const(char)[] key, out double v, double fallback = 0)
	{
		return numberAttr(doc, id, key, fallback, v);
	}

	bool good;
	if (asciiEqual(tag, "rect")) {
		good = num("x", x) && num("y", y) && num("width", w) && num("height", h)
			&& num("rx", rx, -1) && num("ry", ry, -1) && w >= 0 && h >= 0;
		if (good) {
			if (cssRx == cssRx)
				rx = cssRx;
			if (cssRy == cssRy)
				ry = cssRy;
			if (rx < 0)
				rx = ry;
			if (ry < 0)
				ry = rx;
			good = roundedRect(b, x, y, w, h, rx, ry);
		}
	} else if (asciiEqual(tag, "circle")) {
		good = num("cx", x) && num("cy", y) && num("r", rx) && rx >= 0 && ellipse(b, x, y, rx, rx);
	} else if (asciiEqual(tag, "ellipse")) {
		good = num("cx", x) && num("cy", y) && num("rx", rx) && num("ry", ry);
		if (cssRx == cssRx)
			rx = cssRx;
		if (cssRy == cssRy)
			ry = cssRy;
		good = good && rx >= 0 && ry >= 0 && ellipse(b, x, y, rx, ry);
	} else if (asciiEqual(tag, "line")) {
		good = num("x1", x) && num("y1", y) && num("x2", w) && num("y2", h)
			&& b.move(Point(x, y)) && b.line(Point(w, h));
	} else if (asciiEqual(tag, "polyline") || asciiEqual(tag, "polygon")) {
		Cursor c = Cursor(doc.attribute(id, "points"));
		c.spaces();
		bool first = true;
		good = true;
		while (!c.empty) {
			Point p;
			if (!c.point(p) || (first ? !b.move(p) : !b.line(p))) {
				good = false;
				break;
			}
			first = false;
			c.separator();
		}
		if (good && !first && asciiEqual(tag, "polygon"))
			good = b.close();
	} else if (asciiEqual(tag, "path")) {
		good = parseSvgPath(doc.attribute(id, "d"), transform, path);
	} else
		return ShapeStatus.unsupported;
	return good ? ShapeStatus.ok : ShapeStatus.invalid;
}
