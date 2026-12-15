// Local linear-gradient paint servers. Stops interpolated in grayscale;
// no external URI, CSS resource fetch or arbitrary image dependency.
module pbengine.svg.gradient;
import pbengine.dom : Document, NodeId, NodeKind, asciiEqual;
import pbengine.css : StyleSheet, CascadedStyle, CssDiagnostic, CascadeEntry,
	compareSpecificity, cascade;
import pbengine.surface : GraySurface;
import pbengine.vector : Point, Matrix, Path, FillRule, fillPath;
import pbengine.svg.model;
import pbengine.svg.numbers;
import pbengine.svg.colors;
import std.algorithm.comparison : min, max;
import core.stdc.math : floor, ceil, fmod;

private struct Stop {
	double offset = 0;
	Paint paint;
}

private struct Gradient {
	Stop[128] stops;
	size_t count;
	Point origin, axis;
	Matrix inverse;
	enum Spread {
		pad,
		repeat,
		reflect
	}

	Spread spread;
nothrow:
	Paint sample(Point device) const
	{
		auto p = inverse.apply(device) - origin;
		auto denom = axis.dot(axis), t = denom == 0 ? 1.0 : p.dot(axis) / denom;
		if (spread == Spread.repeat) {
			t = fmod(t, 1);
			if (t < 0)
				t += 1;
		} else if (spread == Spread.reflect) {
			t = fmod(t, 2);
			if (t < 0)
				t += 2;
			if (t > 1)
				t = 2 - t;
		} else
			t = min(1.0, max(0.0, t));
		if (t < stops[0].offset)
			return stops[0].paint;
		foreach (i; 1 .. count) {
			if (t >= stops[i].offset)
				continue;
			const a = stops[i - 1], b = stops[i];
			const mix = (t - a.offset) / (b.offset - a.offset);
			auto shade = cast(ubyte)(a.paint.shade * (1 - mix) + b.paint.shade * mix + 0.5);
			auto alpha = cast(ubyte)(a.paint.alpha * (1 - mix) + b.paint.alpha * mix + 0.5);
			return Paint(shade, alpha, true);
		}
		return stops[count - 1].paint;
	}
}

private bool position(const Document doc, NodeId node, const(char)[] key,
		double fallback, bool objectBox, out double n) nothrow
{
	auto v = doc.attribute(node, key);
	if (!v.length) {
		n = fallback;
		return true;
	}
	if (percent(v, n))
		return objectBox;
	return scalar(v, n);
}

private bool gradient(const Document doc, NodeId id, const StyleSheet author, const StyleSheet local,
		const ref Path geometry, Matrix transform, out Gradient g, ref SvgResult report) nothrow
{
	if (!geometry.points.length)
		return true;
	if (doc.attribute(id, "href").length || doc.attribute(id, "xlink:href").length) {
		unsupported(report, id, "gradient references");
		return false;
	}
	auto units = doc.attribute(id, "gradientUnits");
	const bool objectBox = units.length == 0 || units == "objectBoundingBox";
	if (!objectBox && units != "userSpaceOnUse") {
		unsupported(report, id, "gradientUnits", false, true);
		return false;
	}
	double x1, y1, x2, y2;
	if (!position(doc, id, "x1", 0, objectBox, x1) || !position(doc, id, "y1",
			0, objectBox, y1) || !position(doc, id, "x2", 1, objectBox, x2)
			|| !position(doc, id, "y2", 0, objectBox, y2)) {
		unsupported(report, id, "gradient coordinates", false, true);
		return false;
	}
	if (objectBox) {
		BoundsBuilder box;
		foreach (p; geometry.points)
			if (!box.add(p))
				return false;
		auto dw = box.right - box.left, dh = box.bottom - box.top;
		if (!(dw > 0 && dh > 0)) {
			unsupported(report, id, "degenerate gradient box", false, true);
			return false;
		}
		transform = transform.multiply(translate(box.left, box.top)).multiply(scale(dw, dh));
	}
	Matrix gt;
	if (!parseSvgTransform(doc.attribute(id, "gradientTransform"), gt)
			|| !transform.multiply(gt).inverse(g.inverse)) {
		unsupported(report, id, "gradientTransform", false, true);
		return false;
	}
	g.origin = Point(x1, y1);
	g.axis = Point(x2 - x1, y2 - y1);
	auto spread = doc.attribute(id, "spreadMethod");
	if (spread == "repeat")
		g.spread = Gradient.Spread.repeat;
	else if (spread == "reflect")
		g.spread = Gradient.Spread.reflect;
	else if (spread.length && spread != "pad") {
		unsupported(report, id, "spreadMethod", false, true);
		return false;
	}
	// Presentation attributes and inline/author stop rules are resolved with
	// the existing author cascade. Later embedded rules win equal specificity.
	for (NodeId stop = doc.node(id).firstChild; stop; stop = doc.node(stop).nextSibling) {
		if (doc.node(stop).kind != NodeKind.element || !asciiEqual(doc.name(stop), "stop"))
			continue;
		if (g.count == g.stops.length) {
			unsupported(report, id, "gradient stop limit", false, true);
			return false;
		}
		Stop s;
		if (!position(doc, stop, "offset", 0, true, s.offset)) {
			unsupported(report, stop, "offset", false, true);
			return false;
		}
		s.offset = min(1.0, max(0.0, s.offset));
		if (g.count)
			s.offset = max(s.offset, g.stops[g.count - 1].offset);
		CascadedStyle outer, inner;
		scope (exit) {
			outer.dispose();
			inner.dispose();
		}
		CssDiagnostic d;
		if (!cascade(doc, stop, author, outer, d, false) || !cascade(doc,
				stop, local, inner, d, true)) {
			report.css = d;
			report.error = SvgError.css;
			report.errorNode = stop;
			return false;
		}
		const(char)[] lookup(const(char)[] name)
		{
			auto value = doc.attribute(stop, name);
			const(char)[] a, b;
			bool hasA = outer.get(name, a), hasB = inner.get(name, b);
			if (hasA)
				value = a;
			if (hasB) {
				CascadeEntry ea, eb; // Compare across the two sheets.
				foreach (const ref entry; inner.entries)
					if (inner.text(entry.property) == name) {
						eb = entry;
						break;
					}
				if (hasA)
					foreach (const ref entry; outer.entries)
						if (outer.text(entry.property) == name) {
							ea = entry;
							break;
						}
				if (!hasA || (eb.important != ea.important ? eb.important : eb.inlineSource
						|| compareSpecificity(eb.specificity, ea.specificity) >= 0))
					value = b;
			}
			return value;
		}

		auto c = lookup("stop-color"), o = lookup("stop-opacity");
		if (c.length && (!color(c, Paint.init, s.paint) || !s.paint.visible)) {
			unsupported(report, stop, "stop-color", false, true);
			return false;
		}
		double alpha = 1;
		if (o.length && !opacity(o, alpha)) {
			unsupported(report, stop, "stop-opacity", false, true);
			return false;
		}
		s.paint.alpha = cast(ubyte)(s.paint.alpha * alpha + 0.5);
		g.stops[g.count++] = s;
	}
	return g.count != 0;
}

package bool paintGradient(const Document doc, NodeId id, const StyleSheet author, const StyleSheet local,
		ref GraySurface target, const ref Path device, const ref Path geometry,
		Matrix transform, Paint paint, ubyte alpha, FillRule rule,
		const(ubyte)[] clip, ref SvgResult report) nothrow
{
	Gradient g;
	if (!gradient(doc, id, author, local, geometry, transform, g, report)) {
		if (report.error != SvgError.none)
			return false;
		unsupported(report, id, "gradient paint", false, true);
		// Keep an explicit monochrome fallback for unsupported local paint
		// constructs, rather than silently removing a visible outline.
		return fillPath(target, device, paint.shade, alpha, rule, clip);
	}
	if (!device.points.length || !g.count)
		return true;
	// The path is in canvas coordinates; target pixels are relative to its
	// integer origin (zero for an ordinary surface).
	const ox = target.originX, oy = target.originY;
	BoundsBuilder box;
	foreach (p; device.points)
		if (!box.add(p))
			return false;
	const left = cast(int) max(0.0, min(cast(double) target.width, floor(box.left) - ox));
	const top = cast(int) max(0.0, min(cast(double) target.height, floor(box.top) - oy));
	const right = cast(int) max(0.0, min(cast(double) target.width, ceil(box.right) - ox));
	const bottom = cast(int) max(0.0, min(cast(double) target.height, ceil(box.bottom) - oy));
	if (left >= right || top >= bottom)
		return true;
	GraySurface mask;
	if (!mask.create(cast(uint)(right - left), cast(uint)(bottom - top)))
		return false;
	Path shifted;
	if (!device.transformed(translate(-(left + ox), -(top + oy)), shifted)
			|| !fillPath(mask, shifted, 0, 255, rule))
		return false;
	foreach (y; top .. bottom)
		foreach (x; left .. right) {
			uint coverage = 255 - mask.pixels[cast(size_t)(y - top) * mask.width + x - left];
			if (!coverage)
				continue;
			if (clip.length)
				coverage = (coverage * clip[cast(size_t) y * target.width + x] + 127) / 255;
			if (!coverage)
				continue;
			const p = g.sample(Point(x + ox + 0.5, y + oy + 0.5));
			const a = (cast(uint) p.alpha * alpha * coverage + 32512) / 65025;
			if (a)
				target.blend(x, y, p.shade, cast(ubyte) a);
		}
	return true;
}
