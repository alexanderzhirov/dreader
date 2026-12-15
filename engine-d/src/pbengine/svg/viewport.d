// SVG viewport mapping and preserveAspectRatio.
module pbengine.svg.viewport;
import pbengine.dom : Document, NodeId;
import pbengine.vector : Matrix;
import pbengine.svg.numbers;
import pbengine.svg.model;
import std.algorithm.comparison : min, max;

nothrow @nogc:
bool readViewBox(const Document doc, NodeId node, out SvgBounds box, out bool present)
{
	auto value = doc.attribute(node, "viewBox");
	present = value.length != 0;
	if (!present)
		return true;
	Cursor c = Cursor(value);
	if (!c.number(box.x) || !c.number(box.y) || !c.number(box.width) || !c.number(box.height))
		return false;
	c.spaces();
	return c.empty && box.width > 0 && box.height > 0;
}

bool viewMap(const Document doc, NodeId node, SvgViewport viewport, out Matrix matrix)
{
	SvgBounds box;
	bool has;
	if (!readViewBox(doc, node, box, has))
		return false;
	matrix = translate(viewport.x, viewport.y);
	if (!has)
		return true;
	if (viewport.width <= 0 || viewport.height <= 0)
		return false;
	auto sx = viewport.width / box.width, sy = viewport.height / box.height;
	auto alignment = trimmed(doc.attribute(node, "preserveAspectRatio"));
	if (alignment == "none") {
		matrix = matrix.multiply(scale(sx, sy)).multiply(translate(-box.x, -box.y));
		return validMatrix(matrix);
	}
	if (!alignment.length)
		alignment = "xMidYMid meet";
	if (alignment.length < 8)
		return false;
	auto position = alignment[0 .. 8], mode = trimmed(alignment[8 .. $]);
	if (mode.length && mode != "meet" && mode != "slice")
		return false;
	double horizontal, vertical;
	if (position[0 .. 4] == "xMin")
		horizontal = 0;
	else if (position[0 .. 4] == "xMid")
		horizontal = 0.5;
	else if (position[0 .. 4] == "xMax")
		horizontal = 1;
	else
		return false;
	if (position[4 .. 8] == "YMin")
		vertical = 0;
	else if (position[4 .. 8] == "YMid")
		vertical = 0.5;
	else if (position[4 .. 8] == "YMax")
		vertical = 1;
	else
		return false;
	auto s = mode == "slice" ? max(sx, sy) : min(sx, sy);
	matrix = matrix.multiply(translate((viewport.width - box.width * s) * horizontal,
			(viewport.height - box.height * s) * vertical)).multiply(scale(s,
			s)).multiply(translate(-box.x, -box.y));
	return validMatrix(matrix);
}
