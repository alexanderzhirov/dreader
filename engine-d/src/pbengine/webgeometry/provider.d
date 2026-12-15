/// Actual renderer-backed SVG geometry for WebDom measurement methods.
module pbengine.webgeometry.provider;
import pbengine.webgeometry.styles : DocumentStyles;
import pbengine.webgeometry.viewport : treeTransform, elementViewport;
import pbengine.webgeometry.htmlbox : measureHtmlBlock;
import pbengine.dom : Document, NodeId, DomNamespace, NodeKind, asciiEqual;
import pbengine.svg : SvgBounds, SvgResult, SvgViewport, measureSvg;
import pbengine.vector : Matrix, Point;
import pbengine.webdom : GeometryProvider, GeometryKind, GeometryRect,
	GeometryMatrix, GeometrySource, TransformSource;
import pbengine.font : Font;
import std.algorithm.comparison : min, max;
import core.stdc.stdio : fprintf, stderr;

/// SVG measurement through the native SVG/HTML renderer in a fixed
/// headless viewport. Counters expose the work done for diagnostics.
final class NativeGeometry : GeometrySource, TransformSource {
	Font* font;
	SvgViewport viewport;
	DocumentStyles styles;
	size_t queries, transforms, failures;
	SvgResult lastSvg;

	GeometryProvider provider() nothrow
	{
		return GeometryProvider.of(this);
	}

	bool transform(const Document doc, NodeId node, bool screen, out GeometryMatrix result) nothrow
	{
		++transforms;
		Matrix m;
		if (!treeTransform(doc, node, viewport, m)) {
			++failures;
			return false;
		}
		// The headless local viewport has zero screen offset; there is no
		// window chrome/world transform, so both coordinate spaces coincide.
		result = GeometryMatrix(m.a, m.b, m.c, m.d, m.e, m.f);
		return true;
	}

	bool measure(const Document doc, NodeId node, GeometryKind kind, out GeometryRect result) nothrow
	{
		return query(this, doc, node, kind, result);
	}
}

private bool boundsWithTransform(GeometryRect r, Matrix m, out GeometryRect result) nothrow
{
	const a = m.apply(Point(r.x, r.y)), b = m.apply(Point(r.x + r.width, r.y)),
		c = m.apply(Point(r.x, r.y + r.height)), d = m.apply(Point(r.x + r.width, r.y + r.height));
	if (!a.valid || !b.valid || !c.valid || !d.valid)
		return false;
	auto left = min(min(a.x, b.x), min(c.x, d.x)), right = max(max(a.x, b.x), max(c.x, d.x));
	auto top = min(min(a.y, b.y), min(c.y, d.y)), bottom = max(max(a.y, b.y), max(c.y, d.y));
	result = GeometryRect(left, top, right - left, bottom - top);
	return true;
}

private bool geometryFailure(NativeGeometry self, const Document doc, NodeId node,
		GeometryKind kind, const(char)* reason) nothrow
{
	++self.failures;
	auto tag = doc.name(node), name = doc.attribute(node, "id"),
		style = doc.attribute(node, "style");
	fprintf(stderr, "GEOMETRY failure=%s node=%u tag=%.*s id=%.*s kind=%u style=%.*s\n",
			reason, node, cast(int) tag.length, tag.ptr, cast(int) name.length,
			name.ptr, cast(uint) kind, cast(int) min(style.length, cast(size_t) 512), style.ptr);
	if (self.lastSvg.error != 0) {
		const bad = self.lastSvg.errorNode;
		auto bt = doc.name(bad), bi = doc.attribute(bad, "id"),
			transform = doc.attribute(bad, "transform"),
			path = doc.attribute(bad, "d"), st = doc.attribute(bad, "style");
		fprintf(stderr, "GEOMETRY svg-error=%u error_node=%u tag=%.*s id=%.*s transform=%.*s d=%.*s style=%.*s\n",
				cast(uint) self.lastSvg.error, bad, cast(int) bt.length, bt.ptr,
				cast(int) bi.length, bi.ptr, cast(int) min(transform.length,
					cast(size_t) 256), transform.ptr, cast(int) min(path.length,
					cast(size_t) 512), path.ptr, cast(int) min(st.length, cast(size_t) 512), st.ptr);
	}
	return false;
}

private bool query(NativeGeometry self, const Document doc, NodeId node,
		GeometryKind kind, out GeometryRect result) nothrow
{
	++self.queries;
	self.lastSvg = SvgResult.init;
	auto entry = doc.node(node);
	if (entry is null || entry.kind != NodeKind.element || self.font is null)
		return geometryFailure(self, doc, node, kind, "invalid-node-or-font");
	if (entry.namespaceId == DomNamespace.svg) {
		if (!self.styles.refresh(doc))
			return geometryFailure(self, doc, node, kind, "css");
		SvgBounds bounds;
		if (!measureSvg(doc, node, self.styles.sheet, *self.font, bounds, self.lastSvg, false))
			return geometryFailure(self, doc, node, kind, "svg-measure");
		result = GeometryRect(bounds.x, bounds.y, bounds.width, bounds.height);
		if (kind == GeometryKind.clientRect) {
			Matrix m;
			GeometryRect transformed;
			if (!treeTransform(doc, node, self.viewport, m)
					|| !boundsWithTransform(result, m, transformed))
				return geometryFailure(self, doc, node, kind, "transform");
			result = transformed;
		}
		return true;
	}
	// The headless viewport is fixed. Other HTML blocks use the intentionally
	// narrow local block-box measurement path; unsupported layout fails.
	if (kind == GeometryKind.clientRect && (asciiEqual(doc.name(node), "body")
			|| asciiEqual(doc.name(node), "html"))) {
		result = GeometryRect(self.viewport.x, self.viewport.y,
				self.viewport.width, self.viewport.height);
		return true;
	}
	if (kind == GeometryKind.clientRect && entry.namespaceId == DomNamespace.html) {
		if (!self.styles.refresh(doc))
			return geometryFailure(self, doc, node, kind, "html-css");
		if (measureHtmlBlock(doc, node, self.styles.sheet, *self.font, self.viewport, result))
			return true;
		return geometryFailure(self, doc, node, kind, "html-block-measure");
	}
	return geometryFailure(self, doc, node, kind, "unsupported-html-geometry");
}
