// Tree traversal, paint, bounds and local marker resolution. All drawing
// uses the shared D vector rasterizer and FreeType glyph masks.
module pbengine.svg.render;
import pbengine.dom : DocumentView, Document, NodeId, NodeKind, asciiEqual;
import pbengine.css : StyleSheetView, StyleSheet;
import pbengine.surface : GraySurface;
import pbengine.font : Font;
import pbengine.vector : Path, Point, Matrix, FillRule, fillPath, strokeOutline, length;
import pbengine.svg.model;
import pbengine.svg.numbers;
import pbengine.svg.shapes;
import pbengine.svg.style;
import pbengine.svg.colors;
import pbengine.svg.text;
import pbengine.svg.dashes;
import pbengine.svg.stylesheet;
import pbengine.svg.viewport;
import pbengine.svg.gradient : paintGradient;
import pbengine.svg.style_cache : SvgStyleCache;
import pbengine.svg.shadow : blurMask, compositeShadow;
import pbengine.surface : maxSurfaceDimension;
import core.stdc.math : atan2, isfinite, floor, ceil;
import std.algorithm.comparison : min, max;
import core.stdc.stdlib : calloc, free;
import core.stdc.string : memset;

private struct Renderer {
	DocumentView doc;
	StyleSheetView author;
	StyleSheetView local;
	GraySurface* surface;
	Font* font;
	SvgResult* report;
	SvgStyleCache cache; // optional, bound to this document
	bool maskOnly; // paint every visible fill/stroke black: an alpha mask
	bool noShadow; // inside a shadow pass: no nested shadows
	BoundsBuilder bounds;
	const(ubyte)[] clip;
	size_t visits;
	bool measuring;
nothrow:
	/// Computed style; in a mask pass every visible paint becomes black so
	/// the surface records only the element's coverage.
	bool styleOf(NodeId id, const ref Style parent, out Style s)
	{
		if (!resolveStyle(doc, id, author, local, parent, s, *report, cache))
			return false;
		if (maskOnly)
			blacken(s);
		return true;
	}
	/// Paints the drop shadow of element `id` under it: the element is drawn
	/// as a mask into a surface in the same canvas coordinates, blurred,
	/// offset by whole device pixels and tinted. A failure here only skips
	/// the shadow; the element's own pass reports real errors.
	bool dropShadow(NodeId id, Matrix m, Style parent, uint depth,
			bool skipTransform, bool inMarker, const ref Style s)
	{
		SvgResult scratch;
		Renderer probe = this;
		probe.measuring = true;
		probe.noShadow = true;
		probe.surface = null;
		probe.report = &scratch;
		probe.clip = null;
		probe.bounds = BoundsBuilder.init;
		if (!probe.visit(id, m, parent, depth, skipTransform, inMarker) || !probe.bounds.hasPoint)
			return true;
		const b = probe.bounds.result();
		const scaling = scaleOf(m);
		const zero = m.apply(Point(0, 0)), moved = m.apply(Point(s.shadow.x, s.shadow.y));
		const dx = cast(long) floor(moved.x - zero.x + 0.5),
			dy = cast(long) floor(moved.y - zero.y + 0.5);
		const sigma = s.shadow.blur * scaling / 2;
		const pad = cast(long) ceil(3 * sigma) + 1;
		const margin = pad + cast(long) ceil(s.stroke.visible ? s.width * scaling : 0) + 1;
		// Source area whose shadow can reach the window, plus blur context.
		long left = cast(long) floor(b.x) - margin, top = cast(long) floor(b.y) - margin;
		long right = cast(long) ceil(b.x + b.width) + margin,
			bottom = cast(long) ceil(b.y + b.height) + margin;
		left = max(left, cast(long) surface.originX - dx - pad);
		top = max(top, cast(long) surface.originY - dy - pad);
		right = min(right, cast(long) surface.originX + surface.width - dx + pad);
		bottom = min(bottom, cast(long) surface.originY + surface.height - dy + pad);
		if (left >= right || top >= bottom)
			return true;
		right = min(right, left + maxSurfaceDimension);
		bottom = min(bottom, top + maxSurfaceDimension);
		GraySurface mask;
		if (!mask.create(cast(uint)(right - left), cast(uint)(bottom - top)))
			return true;
		mask.originX = cast(int) left;
		mask.originY = cast(int) top;
		Renderer pass = this;
		pass.surface = &mask;
		pass.maskOnly = true;
		pass.noShadow = true;
		pass.report = &scratch;
		pass.clip = null;
		pass.bounds = BoundsBuilder.init;
		if (!pass.visit(id, m, parent, depth, skipTransform, inMarker))
			return true;
		auto coverage = mask.pixels();
		foreach (ref v; coverage)
			v = cast(ubyte)(255 - v);
		blurMask(coverage, mask.width, mask.height, sigma);
		compositeShadow(*surface, coverage, mask.width, mask.height, left + dx,
				top + dy, s.shadow.paint, clip);
		++report.shadows;
		return true;
	}

	bool fail(SvgError error, NodeId id)
	{
		if (report.error == SvgError.none) {
			report.error = error;
			report.errorNode = id;
		}
		return false;
	}

	bool skipElement(const(char)[] tag)
	{
		static immutable string[12] skipped = [
			"defs", "style", "title", "desc", "metadata", "marker", "symbol",
			"linearGradient", "radialGradient", "filter", "clipPath", "mask"
		];
		foreach (skip; skipped)
			if (asciiEqual(tag, skip))
				return true;
		return false;
	}

	bool children(NodeId id, Matrix m, Style s, uint depth, bool inMarker = false)
	{
		for (NodeId child = doc.node(id).firstChild; child; child = doc.node(child).nextSibling) {
			if (doc.node(child).kind == NodeKind.element && !visit(child, m, s,
					depth + 1, false, inMarker))
				return false;
		}
		return true;
	}
	// Markers reference only in-document definitions. Marker dimensions and
	// viewBox map its ref point to the endpoint; orient auto follows tangent.
	bool marker(NodeId id, Point pos, Point tangent, Matrix parent, Style edge,
			bool start, uint depth)
	{
		if (!id || measuring)
			return true;
		if (depth >= 128)
			return fail(SvgError.limit, id);
		double rx, ry, w, h;
		if (!numberAttr(doc, id, "refX", 0, rx) || !numberAttr(doc, id,
				"refY", 0, ry) || !numberAttr(doc, id, "markerWidth", 3, w)
				|| !numberAttr(doc, id, "markerHeight", 3, h) || w < 0 || h < 0)
			return fail(SvgError.syntax, id);
		if (w == 0 || h == 0)
			return true;
		auto orient = doc.attribute(id, "orient");
		double angle = 0;
		if (orient == "auto" || orient == "auto-start-reverse") {
			angle = atan2(tangent.y, tangent.x);
			if (start && orient == "auto-start-reverse")
				angle += pi;
		} else if (orient.length) {
			if (orient.length > 3 && orient[$ - 3 .. $] == "deg")
				orient = orient[0 .. $ - 3];
			if (!scalar(orient, angle, false)) {
				unsupported(*report, id, "orient", false, true);
				return true;
			}
			angle *= pi / 180;
		}
		auto units = doc.attribute(id, "markerUnits");
		double markerScale = 1;
		if (!units.length || units == "strokeWidth")
			markerScale = edge.width;
		else if (units != "userSpaceOnUse") {
			unsupported(*report, id, "markerUnits", false, true);
			return true;
		}
		if (markerScale == 0)
			return true;
		Matrix viewport;
		if (!viewMap(doc, id, SvgViewport(0, 0, w, h), viewport))
			return fail(SvgError.syntax, id);
		auto refPoint = viewport.apply(Point(rx, ry));
		auto m = parent.multiply(translate(pos.x, pos.y))
			.multiply(rotate(angle)).multiply(scale(markerScale, markerScale))
			.multiply(translate(-refPoint.x, -refPoint.y)).multiply(viewport);
		if (!validMatrix(m))
			return fail(SvgError.limit, id);
		// Definition's own presentation/cascade, not the edge fill.
		Style markerParent, markerStyle;
		markerParent.opacity = edge.opacity;
		if (!styleOf(id, markerParent, markerStyle))
			return false;
		++report.markers;
		return children(id, m, markerStyle, depth, true);
	}

	bool paintPath(const ref Path screen, const ref Path path, Matrix m, Paint color,
			ubyte alpha, FillRule rule)
	{
		if (color.server)
			return paintGradient(doc, color.server, author, local, *surface,
					screen, path, m, color, alpha, rule, clip, *report);
		return fillPath(*surface, screen, color.shade, alpha, rule, clip);
	}

	bool paint(NodeId id, const ref Path path, Matrix m, Style s, uint depth, bool inMarker)
	{
		Path screen;
		if (!path.transformed(m, screen))
			return fail(SvgError.limit, id);
		if (!inMarker)
			foreach (p; screen.points)
				if (!bounds.add(p))
					return fail(SvgError.limit, id);
		++report.geometry;
		if (measuring || s.hidden || s.displayNone)
			return true;
		if (s.fill.visible) {
			const alpha = combinedAlpha(s.fill, s.opacity, s.fillOpacity);
			if (alpha && !paintPath(screen, path, m, s.fill, alpha, s.fillRule))
				return fail(SvgError.raster, id);
		}
		if (s.stroke.visible && s.width > 0) {
			const alpha = combinedAlpha(s.stroke, s.opacity, s.strokeOpacity);
			if (alpha) {
				Path outline, device, dashed;
				const(Path)* source = &path;
				if (s.dashCount) {
					if (!dashedPath(path, s, dashed))
						return fail(SvgError.limit, id);
					source = &dashed;
				}
				if (!strokeOutline(*source, s.width, s.cap, s.join,
						s.miterLimit, outline) || !outline.transformed(m, device)
						|| !paintPath(device, path, m, s.stroke, alpha, FillRule.nonzero))
					return fail(SvgError.raster, id);
			}
		}
		if (inMarker)
			return true;
		if (s.midMarker)
			unsupported(*report, id, "marker-mid");
		if (s.startMarker || s.endMarker) {
			foreach (c; path.contours) {
				if (c.count < 2)
					continue;
				auto ps = path.points[c.first .. c.first + c.count];
				if (s.startMarker) {
					size_t second = 1;
					while (second < ps.length && length(ps[second] - ps[0]) < 1e-8)
						++second;
					if (second < ps.length && !marker(s.startMarker, ps[0],
							ps[second] - ps[0], m, s, true, depth + 1))
						return false;
				}
				if (s.endMarker) {
					if (c.closed && length(ps[0] - ps[$ - 1]) >= 1e-8) {
						if (!marker(s.endMarker, ps[0], ps[0] - ps[$ - 1], m, s, false, depth + 1))
							return false;
					} else {
						size_t prior = ps.length - 1;
						while (prior > 0 && length(ps[$ - 1] - ps[prior]) < 1e-8)
							--prior;
						if (length(ps[$ - 1] - ps[prior]) >= 1e-8 && !marker(s.endMarker,
								ps[$ - 1], ps[$ - 1] - ps[prior], m, s, false, depth + 1))
							return false;
					}
				}
			}
		}
		return true;
	}

	bool visit(NodeId id, Matrix m, Style parent, uint depth,
			bool skipTransform = false, bool inMarker = false)
	{
		if (depth > 128 || ++visits > 200000)
			return fail(SvgError.limit, id);
		auto node = doc.node(id);
		if (node is null || node.kind != NodeKind.element)
			return fail(SvgError.invalid, id);
		auto tag = doc.name(id);
		if (skipElement(tag))
			return true;
		Style s;
		if (!styleOf(id, parent, s))
			return false;
		if (s.displayNone)
			return true;
		if (s.shadow.present && !noShadow && !measuring && surface !is null
				&& !dropShadow(id, m, parent, depth, skipTransform, inMarker, s))
			return false;
		Matrix transform;
		if (!skipTransform && !svgNodeTransform(doc, id, transform))
			return fail(SvgError.syntax, id);
		m = m.multiply(transform);
		if (!validMatrix(m))
			return fail(SvgError.limit, id);
		if (asciiEqual(tag, "svg")) {
			if (depth > 0) {
				SvgBounds box;
				bool present;
				if (!readViewBox(doc, id, box, present))
					return fail(SvgError.syntax, id);
				SvgViewport viewport;
				if (!numberAttr(doc, id, "x", 0, viewport.x)
						|| !numberAttr(doc, id, "y", 0, viewport.y)
						|| !numberAttr(doc, id, "width", present ? box.width
							: 0, viewport.width) || !numberAttr(doc, id,
							"height", present ? box.height : 0, viewport.height)) {
					unsupported(*report, id, "nested viewport", false, true);
					return true;
				}
				Matrix nested;
				if (!viewMap(doc, id, viewport, nested))
					return fail(SvgError.syntax, id);
				m = m.multiply(nested);
				unsupported(*report, id, "nested SVG viewport clipping");
			}
			return children(id, m, s, depth, inMarker);
		}
		if (asciiEqual(tag, "g") || asciiEqual(tag, "a"))
			return children(id, m, s, depth, inMarker);
		if (asciiEqual(tag, "switch")) {
			unsupported(*report, id, "switch conditions");
			for (NodeId child = node.firstChild; child; child = doc.node(child).nextSibling)
				if (doc.node(child).kind == NodeKind.element)
					return visit(child, m, s, depth + 1, false, inMarker);
			return true;
		}
		if (asciiEqual(tag, "text") || asciiEqual(tag, "tspan")) {
			BoundsBuilder markerBounds;
			if (!renderText(doc, id, author, local, *font, surface, m,
					inMarker ? markerBounds : bounds, s, clip, *report, cache, maskOnly))
				return fail(SvgError.font, id);
			return true;
		}
		if (asciiEqual(tag, "foreignObject")) {
			BoundsBuilder markerBounds;
			if (!renderForeignText(doc, id, author, local, *font, surface, m,
					inMarker ? markerBounds : bounds, s, clip, *report, cache, maskOnly))
				return fail(SvgError.font, id);
			return true;
		}
		// Local <use> of a real shape/group is supported; cycles hit depth/
		// visit bounds. Never load href targets outside the DOM.
		if (asciiEqual(tag, "use")) {
			auto href = doc.attribute(id, "href");
			if (!href.length)
				href = doc.attribute(id, "xlink:href");
			double x, y;
			if (href.length > 1 && href[0] == '#' && numberAttr(doc, id, "x", 0,
					x) && numberAttr(doc, id, "y", 0, y)) {
				auto target = doc.findById(href[1 .. $]);
				if (target && target != id && !skipElement(doc.name(target)))
					return visit(target, m.multiply(translate(x, y)), s,
							depth + 1, false, inMarker);
			}
			unsupported(*report, id, "use target", false, true);
			return true;
		}
		Path path;
		const status = shapePath(doc, id, Matrix.init, path, s.rx, s.ry);
		if (status == ShapeStatus.invalid)
			return fail(SvgError.syntax, id);
		if (status == ShapeStatus.ok)
			return paint(id, path, m, s, depth, inMarker);
		unsupported(*report, id, tag, true);
		return true;
	}
}

private bool ancestors(const Document doc, NodeId id, const StyleSheet author,
		const StyleSheet local, out Style computed, ref SvgResult report, SvgStyleCache cache = null) nothrow
{
	NodeId[128] chain;
	size_t n;
	NodeId parent = doc.node(id).parent;
	while (parent && doc.node(parent).kind == NodeKind.element) {
		if (n == chain.length) {
			report.error = SvgError.limit;
			report.errorNode = id;
			return false;
		}
		chain[n++] = parent;
		parent = doc.node(parent).parent;
	}
	while (n) {
		Style resolved;
		if (!resolveStyle(doc, chain[--n], author, local, computed, resolved, report, cache))
			return false;
		computed = resolved;
	}
	return true;
}

/// Renders `root` into `surface`. A `cache` keeps the cascade of this
/// document between calls (repeated views of one unchanged picture); the
/// output is identical with or without it.
bool renderSvg(const Document doc, NodeId root, const StyleSheet sheet, ref GraySurface surface,
		ref Font font, SvgViewport viewport, out SvgResult result,
		bool includeEmbedded = true, SvgStyleCache cache = null) nothrow
{
	auto n = doc.node(root);
	if (n is null || n.kind != NodeKind.element || !asciiEqual(doc.name(root),
			"svg") || !surface.valid || !font.pixelSize) {
		result.error = SvgError.invalid;
		result.errorNode = root;
		return false;
	}
	if (viewport.width == 0)
		viewport.width = surface.width;
	if (viewport.height == 0)
		viewport.height = surface.height;
	if (!isfinite(viewport.width) || !isfinite(viewport.height)
			|| !isfinite(viewport.x) || !isfinite(viewport.y) || viewport.width <= 0
			|| viewport.height <= 0 || viewport.width > maxCoordinate || viewport.height > maxCoordinate
			|| viewport.x < -maxCoordinate || viewport.x > maxCoordinate
			|| viewport.y < -maxCoordinate || viewport.y > maxCoordinate) {
		result.error = SvgError.invalid;
		result.errorNode = root;
		return false;
	}
	Matrix matrix;
	if (!viewMap(doc, root, viewport, matrix)) {
		result.error = SvgError.syntax;
		result.errorNode = root;
		return false;
	}
	const originalSize = font.pixelSize;
	scope (exit)
		font.setSize(originalSize);
	StyleSheet local;
	scope (exit)
		local = null;
	if (cache !is null)
		cache.bind(doc, root, sheet);
	if (includeEmbedded) {
		if (cache !is null && cache.hasLocal) {
			local = cache.local;
			result.skippedCssRules = cache.skippedCssRules;
		} else {
			if (!svgStyles(doc, root, local, result))
				return false;
			if (cache !is null) {
				cache.local = local;
				cache.skippedCssRules = result.skippedCssRules;
				cache.hasLocal = true;
			}
		}
	} else
		cache = null; // a cached cascade assumes the embedded sheet
	Style style;
	if (!ancestors(doc, root, sheet, local, style, result, cache))
		return false;
	Renderer r;
	r.doc = doc;
	r.author = sheet;
	r.local = local;
	r.surface = &surface;
	r.font = &font;
	r.report = &result;
	r.cache = cache;
	auto width = surface.width, height = surface.height;
	ubyte* mask;
	scope (exit)
		free(mask);
	// Default rendering can paint directly; allocate a viewport clip only
	// when rendering an SVG into a subrectangle of the page. The viewport
	// is in canvas coordinates; the surface covers the canvas from its
	// integer origin (zero for an ordinary surface).
	const vx = viewport.x - surface.originX, vy = viewport.y - surface.originY;
	if (vx > 0 || vy > 0 || vx + viewport.width < width || vy + viewport.height < height) {
		mask = cast(ubyte*) calloc(cast(size_t) width * height, 1);
		if (mask is null)
			return r.fail(SvgError.allocation, root);
		int left = cast(int) max(0.0, min(cast(double) width, ceil(vx)));
		int top = cast(int) max(0.0, min(cast(double) height, ceil(vy)));
		int right = cast(int) max(0.0, min(cast(double) width, floor(vx + viewport.width)));
		int bottom = cast(int) max(0.0, min(cast(double) height, floor(vy + viewport.height)));
		if (right > left && bottom > top)
			foreach (y; top .. bottom)
				memset(mask + cast(size_t) y * width + left, 255, right - left);
		r.clip = mask[0 .. cast(size_t) width * height];
	}
	return r.visit(root, matrix, style, 0);
}

bool measureSvg(const Document doc, NodeId root, const StyleSheet sheet, ref Font font,
		out SvgBounds bounds, out SvgResult result, bool includeEmbedded = false) nothrow
{
	auto n = doc.node(root);
	if (n is null || n.kind != NodeKind.element || !font.pixelSize) {
		result.error = SvgError.invalid;
		result.errorNode = root;
		return false;
	}
	const originalSize = font.pixelSize;
	scope (exit)
		font.setSize(originalSize);
	StyleSheet local;
	scope (exit)
		local = null;
	if (includeEmbedded && !svgStyles(doc, enclosingSvg(doc, root), local, result))
		return false;
	Style style;
	if (!ancestors(doc, root, sheet, local, style, result))
		return false;
	Renderer r;
	r.doc = doc;
	r.author = sheet;
	r.local = local;
	r.font = &font;
	r.report = &result;
	r.measuring = true;
	if (!r.visit(root, Matrix.init, style, 0, true))
		return false;
	bounds = r.bounds.result();
	return true;
}
