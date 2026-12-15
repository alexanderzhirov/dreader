/// Real read-only Draw.io geometry rendered by local D Canvas2D.
module pbengine.drawio.render;
import pbengine.drawio.document : DrawioDocument, DiagramPage, DrawioError;
import pbengine.drawio.graph : Graph, Rect, Bounds;
import pbengine.drawio.edges : EdgePath, edgePath, paintEdge;
import pbengine.drawio.shapes : paintVertex;
import pbengine.drawio.labels : paintLabel;
import pbengine.drawio.style : Shape;
import pbengine.surface : GraySurface;
import pbengine.font : Font;
import pbengine.canvas : Canvas2D;
import pbengine.vector : Point;
import std.algorithm.comparison : min, max;
import core.stdc.math : sin, cos, fabs;

struct DrawioReport {
	DrawioError error;
	uint page, pageCount;
	size_t cells, vertices, edges, labels, unsupportedStyles,
		unsupportedShapes, unsupportedEdges, unsupportedLabels;
	double naturalWidth = 0, naturalHeight = 0, scale = 0;
	@property bool partial() const nothrow
	{
		return unsupportedStyles || unsupportedShapes || unsupportedEdges || unsupportedLabels;
	}
}

bool renderDrawio(ref DrawioDocument document, uint pageIndex,
		ref GraySurface surface, ref Font regular, Font* mono, out DrawioReport report) nothrow
{
	report.page = pageIndex;
	report.pageCount = document.pageCount;
	if (!surface.valid || surface.width < 48 || surface.height < 48 || !regular.pixelSize) {
		report.error = DrawioError.geometry;
		return false;
	}
	DiagramPage page;
	if (!document.page(pageIndex, page)) {
		report.error = document.error;
		return false;
	}
	Graph graph;
	if (!graph.open(page.doc, page.model, report.error))
		return false;
	Bounds bounds;
	report.cells = graph.cells.length;
	foreach (ref cell; graph.cells) {
		if (cell.hidden)
			continue;
		report.unsupportedStyles += cell.style.unsupported;
		if (cell.vertex) {
			if (cell.style.rotation != 0) {
				const r = cell.box, m = r.center,
					angle = cell.style.rotation * 3.141592653589793 / 180;
				const halfW = (fabs(cos(angle)) * r.w + fabs(sin(angle)) * r.h) / 2;
				const halfH = (fabs(sin(angle)) * r.w + fabs(cos(angle)) * r.h) / 2;
				bounds.include(Rect(m.x - halfW, m.y - halfH, 2 * halfW, 2 * halfH));
			} else
				bounds.include(cell.box);
		} else if (cell.edge) {
			EdgePath path;
			if (edgePath(graph, cell, path)) {
				foreach (p; path.view)
					bounds.include(p);
			} else
				++report.unsupportedEdges;
		}
	}
	if (!bounds.set || bounds.right <= bounds.left || bounds.bottom <= bounds.top) {
		report.error = DrawioError.geometry;
		return false;
	}
	const w = bounds.right - bounds.left, h = bounds.bottom - bounds.top;
	const padding = 24.0;
	const scale = min(max(1.0, surface.width - 2 * padding) / w, max(1.0,
			surface.height - 2 * padding) / h);
	const ox = (surface.width - w * scale) / 2 - bounds.left * scale,
		oy = (surface.height - h * scale) / 2 - bounds.top * scale;
	report.naturalWidth = w;
	report.naturalHeight = h;
	report.scale = scale;
	surface.clear();
	Canvas2D c;
	if (!c.initialize(surface, &regular, mono) || !c.translate(ox, oy) || !c.scale(scale, scale)) {
		report.error = DrawioError.paint;
		return false;
	}
	// Draw all connectors behind filled vertices. Labels are painted on top.
	foreach (ref cell; graph.cells) {
		if (!cell.edge || cell.hidden)
			continue;
		EdgePath path;
		if (!edgePath(graph, cell, path))
			continue;
		if (!paintEdge(c, cell, path)) {
			report.error = DrawioError.paint;
			return false;
		}
		++report.edges;
	}
	foreach (ref cell; graph.cells) {
		if (!cell.vertex || cell.hidden)
			continue;
		if (cell.style.shape == Shape.unknown)
			++report.unsupportedShapes;
		if (!paintVertex(c, cell)) {
			report.error = DrawioError.paint;
			return false;
		}
		++report.vertices;
	}
	foreach (ref cell; graph.cells) {
		if (cell.hidden || !cell.label.length || (!cell.vertex && !cell.edge))
			continue;
		Rect box = cell.box;
		if (cell.edge) {
			EdgePath path;
			if (!edgePath(graph, cell, path))
				continue;
			auto p = path.midpoint;
			box = Rect(p.x - 70, p.y - 22, 140, 44);
		}
		if (!paintLabel(c, cell.label, cell.style, box, scale, ox, oy)) {
			++report.unsupportedLabels;
			continue;
		}
		++report.labels;
	}
	if (!report.vertices && !report.edges) {
		report.error = DrawioError.geometry;
		return false;
	}
	return true;
}
