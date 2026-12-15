/// Resolve edge terminals, geometry waypoints, orthogonal paths and arrows.
module pbengine.drawio.edges;
import pbengine.dom : NodeId;
import pbengine.drawio.graph : Graph, Cell, Rect, maxEdgePoints, attrNumber;
import pbengine.drawio.style : Shape, Arrow;
import pbengine.vector : Point, unit, length;
import pbengine.canvas : Canvas2D;
import core.stdc.math : fabs, sqrt, cos, sin;
import std.algorithm.comparison : min, max;

package struct EdgePath {
	Point[maxEdgePoints + 4] points;
	uint count;
	bool append(Point p) nothrow @nogc
	{
		if (!p.valid || count == points.length)
			return false;
		if (count && length(points[count - 1] - p) < 1e-8)
			return true;
		points[count++] = p;
		return true;
	}

	Point[] view() nothrow @nogc
	{
		return points[0 .. count];
	}

	Point midpoint() const nothrow @nogc
	{
		double total = 0;
		foreach (i; 1 .. count)
			total += length(points[i] - points[i - 1]);
		double remain = total / 2;
		foreach (i; 1 .. count) {
			const seg = length(points[i] - points[i - 1]);
			if (remain <= seg && seg > 0)
				return points[i - 1] + (points[i] - points[i - 1]) * (remain / seg);
			remain -= seg;
		}
		return count ? points[count - 1] : Point.init;
	}
}

private Point rotate(Point p, double angle) nothrow @nogc
{
	const cs = cos(angle), sn = sin(angle);
	return Point(p.x * cs - p.y * sn, p.x * sn + p.y * cs);
}

private Point terminal(const ref Cell cell, Point toward, double fx, double fy) nothrow @nogc
{
	const b = cell.box, mid = b.center;
	const angle = cell.style.rotation * 3.141592653589793 / 180;
	if (fx >= 0 && fy >= 0)
		return mid + rotate(Point((fx - .5) * b.w, (fy - .5) * b.h), angle);
	auto d = rotate(toward - mid, -angle);
	if (length(d) < 1e-8)
		d = Point(1, 0);
	const hx = b.w / 2, hy = b.h / 2;
	double factor = 1;
	final switch (cell.style.shape) {
	case Shape.ellipse:
		factor = 1 / sqrt(d.x * d.x / (hx * hx) + d.y * d.y / (hy * hy));
		break;
	case Shape.diamond:
		factor = 1 / (fabs(d.x) / hx + fabs(d.y) / hy);
		break;
	case Shape.rectangle:
	case Shape.triangle:
	case Shape.hexagon:
	case Shape.parallelogram:
	case Shape.cylinder:
	case Shape.swimlane:
	case Shape.text:
	case Shape.group:
	case Shape.unknown:
		factor = min(fabs(d.x) > 1e-8 ? hx / fabs(d.x) : double.infinity,
				fabs(d.y) > 1e-8 ? hy / fabs(d.y) : double.infinity);
		break;
	}
	return mid + rotate(d * factor, angle);
}

private bool readPoint(ref Graph g, NodeId id, Point offset, out Point p) nothrow @nogc
{
	return attrNumber(g.doc, id, "x", 0, p.x) && attrNumber(g.doc, id, "y", 0,
			p.y) && (p = p + offset).valid;
}

package bool edgePath(ref Graph graph, const ref Cell edge, out EdgePath path) nothrow @nogc
{
	const from = graph.find(edge.source), to = graph.find(edge.target);
	auto cells = graph.cells;
	const Cell* a = from >= 0 && cells[from].vertex && !cells[from].hidden ? &cells[from] : null;
	const Cell* b = to >= 0 && cells[to].vertex && !cells[to].hidden ? &cells[to] : null;
	Point offset = Point.init;
	if (edge.parentIndex >= 0 && cells[edge.parentIndex].vertex) {
		auto r = cells[edge.parentIndex].box;
		offset = Point(r.x, r.y);
	}
	Point start, end;
	bool hasStart, hasEnd;
	Point[maxEdgePoints] waypoints;
	size_t used;
	for (NodeId child = graph.doc.node(edge.geometry).firstChild; child; child = graph.doc.node(child)
			.nextSibling) {
		const as_ = graph.doc.attribute(child, "as");
		if (graph.doc.name(child) == "mxPoint") {
			if (as_ == "sourcePoint")
				hasStart = readPoint(graph, child, offset, start);
			else if (as_ == "targetPoint")
				hasEnd = readPoint(graph, child, offset, end);
		} else if (graph.doc.name(child) == "Array" && as_ == "points") {
			for (NodeId id = graph.doc.node(child).firstChild; id; id = graph.doc.node(id)
					.nextSibling) {
				if (graph.doc.name(id) != "mxPoint")
					continue;
				if (used == waypoints.length || !readPoint(graph, id, offset, waypoints[used++]))
					return false;
			}
		}
	}
	if (a !is null) {
		start = a.box.center;
		hasStart = true;
	}
	if (b !is null) {
		end = b.box.center;
		hasEnd = true;
	}
	if (!hasStart || !hasEnd)
		return false;
	if (a !is null && a is b && !used) {
		const r = a.box, c = r.center;
		waypoints[used++] = Point(r.x + r.w + 30, c.y);
		waypoints[used++] = Point(r.x + r.w + 30, r.y - 25);
		waypoints[used++] = Point(c.x, r.y - 25);
	} else if (edge.style.orthogonal && !used && fabs(start.x - end.x) > 1e-8
			&& fabs(start.y - end.y) > 1e-8) {
		if (fabs(start.x - end.x) >= fabs(start.y - end.y)) {
			const mid = (start.x + end.x) / 2;
			waypoints[used++] = Point(mid, start.y);
			waypoints[used++] = Point(mid, end.y);
		} else {
			const mid = (start.y + end.y) / 2;
			waypoints[used++] = Point(start.x, mid);
			waypoints[used++] = Point(end.x, mid);
		}
	}
	if (a !is null)
		start = terminal(*a, used ? waypoints[0] : end, edge.style.exitX, edge.style.exitY);
	if (b !is null)
		end = terminal(*b, used ? waypoints[used - 1] : start, edge.style.entryX, edge.style.entryY);
	if (!path.append(start))
		return false;
	foreach (p; waypoints[0 .. used])
		if (!path.append(p))
			return false;
	return path.append(end) && path.count >= 2;
}

private bool arrow(ref Canvas2D c, Point tip, Point toward, Arrow kind, double size, bool filled) nothrow @nogc
{
	if (kind == Arrow.none || kind == Arrow.unknown || size <= 0)
		return true;
	Point dir;
	if (!unit(tip - toward, dir))
		return true;
	const base = tip - dir * size, normal = dir.perpendicular() * (size * .43);
	const left = base + normal, right = base - normal;
	if (!c.beginPath() || !c.moveTo(left.x, left.y) || !c.lineTo(tip.x,
			tip.y) || !c.lineTo(right.x, right.y))
		return false;
	if (kind == Arrow.open)
		return c.stroke();
	if (kind == Arrow.classic) {
		const notch = tip - dir * (size * .72);
		if (!c.lineTo(notch.x, notch.y))
			return false;
	}
	if (!c.closePath())
		return false;
	return (!filled || c.fill()) && c.stroke();
}

package bool paintEdge(ref Canvas2D c, const ref Cell edge, ref EdgePath path) nothrow @nogc
{
	if (!edge.style.stroke.visible)
		return true;
	const s = edge.style;
	if (!c.save())
		return false;
	scope (exit)
		c.restore();
	const double[2] dash = [4.0, 4.0];
	if (!c.setGlobalAlpha(s.opacity) || !c.setStrokeStyle(s.stroke.gray)
			|| !c.setFillStyle(s.stroke.gray) || !c.setLineWidth(s.strokeWidth)
			|| !c.setLineDash(s.dashed ? dash[] : null) || !c.beginPath())
		return false;
	auto ps = path.view;
	if (!c.moveTo(ps[0].x, ps[0].y))
		return false;
	foreach (p; ps[1 .. $])
		if (!c.lineTo(p.x, p.y))
			return false;
	if (!c.stroke() || !c.setLineDash(null))
		return false;
	return arrow(c, ps[0], ps[1], s.startArrow, s.startSize + s.strokeWidth, s.startFill)
		&& arrow(c, ps[$ - 1], ps[$ - 2], s.endArrow, s.endSize + s.strokeWidth, s.endFill);
}
