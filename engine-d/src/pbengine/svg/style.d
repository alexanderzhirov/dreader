// Presentation attributes + CSS author cascade + bounded inherited SVG style.
// Unsupported visual properties are counted in SvgResult; nothing loads URLs.
module pbengine.svg.style;
import pbengine.dom : Document, NodeId, asciiEqual, DomNamespace;
import pbengine.css;
import pbengine.vector : FillRule, LineCap, LineJoin;
import pbengine.svg.model;
import pbengine.svg.numbers;
import pbengine.svg.colors;
import pbengine.svg.style_cache : SvgStyleCache;
public import pbengine.svg.shadow : DropShadow;
import pbengine.svg.shadow : parseDropShadow;
import std.algorithm.comparison : min, max;

package:
/// Properties resolved by `apply`, in resolution order: `color` must
/// precede the paints that may use currentColor.
enum string[] styledProperties = [
	"color", "fill", "stroke", "stroke-width", "font-size", "stroke-miterlimit",
	"opacity", "fill-opacity", "stroke-opacity", "fill-rule", "stroke-linecap",
	"stroke-linejoin", "stroke-dasharray", "stroke-dashoffset", "visibility",
	"display", "text-anchor", "text-align", "dominant-baseline",
	"alignment-baseline", "marker-start", "marker-end", "marker-mid",
	"font-weight", "rx", "ry", "filter"
];
static assert(styledProperties.length <= ubyte.max);
enum TextAnchor : ubyte {
	start,
	middle,
	end
}

enum Baseline : ubyte {
	alphabetic,
	central,
	middle,
	hanging,
	beforeEdge,
	afterEdge
}

struct Style {
	Paint fill, stroke = Paint(0, 255, false), currentColor;
	double opacity = 1, fillOpacity = 1, strokeOpacity = 1, width = 1, miterLimit = 4, fontSize = 16;
	double[16] dash = 0;
	size_t dashCount;
	double dashOffset = 0;
	FillRule fillRule;
	LineCap cap;
	LineJoin join;
	TextAnchor anchor;
	Baseline baseline;
	bool hidden, displayNone;
	NodeId startMarker, endMarker, midMarker;
	/// CSS geometry properties of a rect (NaN: not set); not inherited.
	double rx = double.nan, ry = double.nan;
	/// Synthetic bold text (font-weight 600 and above, bold, bolder).
	bool bold;
	/// `filter: drop-shadow(...)`; not inherited.
	DropShadow shadow;
}

nothrow:
private NodeId localUrl(const Document doc, const(char)[] value)
{
	value = trimmed(value);
	if (value == "none")
		return 0;
	if (value.length < 6 || value[0 .. 4] != "url(" || value[$ - 1] != ')')
		return 0;
	auto id = trimmed(value[4 .. $ - 1]);
	if (id.length > 2 && (id[0] == '\'' || id[0] == '"') && id[$ - 1] == id[0])
		id = id[1 .. $ - 1];
	if (id.length < 2 || id[0] != '#')
		return 0;
	return doc.findById(id[1 .. $]);
}

private NodeId markerId(const Document doc, const(char)[] value)
{
	const found = localUrl(doc, value);
	return found && asciiEqual(doc.name(found), "marker") ? found : 0;
}

private bool apply(const Document doc, const(char)[] property, const(char)[] value,
		ref Style s, const ref Style parent)
{
	value = trimmed(value);
	bool inherit = value == "inherit";
	double n;
	Paint paint;
	if (property == "color") {
		if (inherit) {
			s.currentColor = parent.currentColor;
			return true;
		}
		if (!color(value, s.currentColor, paint))
			return false;
		s.currentColor = paint;
		return true;
	}
	if (property == "fill" || property == "stroke") {
		if (inherit)
			paint = property == "fill" ? parent.fill : parent.stroke;
		else if (!color(value, s.currentColor, paint)) {
			const server = localUrl(doc, value);
			if (!server || !asciiEqual(doc.name(server), "linearGradient"))
				return false;
			paint = Paint.init;
			paint.server = server;
		}
		if (property == "fill")
			s.fill = paint;
		else
			s.stroke = paint;
		return true;
	}
	if (property == "stroke-width" || property == "font-size" || property == "stroke-miterlimit") {
		if (inherit)
			n = property == "stroke-width" ? parent.width
				: property == "font-size" ? parent.fontSize : parent.miterLimit;
		else if (property == "font-size") {
			if (!lengthValue(value, parent.fontSize, parent.fontSize, n) || n <= 0)
				return false;
		} else if (!scalar(value, n) || n < 0)
			return false;
		if (property == "stroke-width")
			s.width = n;
		else if (property == "font-size") {
			if (n <= 0 || n > 512)
				return false;
			s.fontSize = n;
		} else {
			if (n < 1 || n > 100)
				return false;
			s.miterLimit = n;
		}
		return true;
	}
	if (property == "opacity" || property == "fill-opacity" || property == "stroke-opacity") {
		if (inherit)
			n = property == "opacity" ? 1 : property == "fill-opacity"
				? parent.fillOpacity : parent.strokeOpacity;
		else if (!opacity(value, n))
			return false;
		if (property == "opacity")
			s.opacity = parent.opacity * n;
		else if (property == "fill-opacity")
			s.fillOpacity = n;
		else
			s.strokeOpacity = n;
		return true;
	}
	if (property == "fill-rule") {
		if (inherit)
			s.fillRule = parent.fillRule;
		else if (value == "evenodd")
			s.fillRule = FillRule.evenOdd;
		else if (value == "nonzero")
			s.fillRule = FillRule.nonzero;
		else
			return false;
		return true;
	}
	if (property == "stroke-linecap") {
		if (inherit)
			s.cap = parent.cap;
		else if (value == "butt")
			s.cap = LineCap.butt;
		else if (value == "round")
			s.cap = LineCap.round;
		else if (value == "square")
			s.cap = LineCap.square;
		else
			return false;
		return true;
	}
	if (property == "stroke-linejoin") {
		if (inherit)
			s.join = parent.join;
		else if (value == "round")
			s.join = LineJoin.round;
		else if (value == "miter")
			s.join = LineJoin.miter;
		else if (value == "bevel")
			s.join = LineJoin.bevel;
		else
			return false;
		return true;
	}
	if (property == "stroke-dasharray") {
		if (inherit) {
			s.dash = parent.dash;
			s.dashCount = parent.dashCount;
			return true;
		}
		if (value == "none") {
			s.dashCount = 0;
			return true;
		}
		Cursor c = Cursor(value);
		size_t count;
		double total = 0;
		double[16] dash = 0;
		while (!c.empty) {
			if (count == dash.length || !c.number(dash[count]) || dash[count] < 0)
				return false;
			if (c.input[c.pos .. $].length >= 2 && c.input[c.pos .. c.pos + 2] == "px")
				c.pos += 2;
			total += dash[count++];
			c.separator();
		}
		if (total == 0) {
			s.dashCount = 0;
			return true;
		}
		if (count % 2) {
			if (count * 2 > dash.length)
				return false;
			foreach (i; 0 .. count)
				dash[count + i] = dash[i];
			count *= 2;
		}
		s.dash = dash;
		s.dashCount = count;
		return true;
	}
	if (property == "stroke-dashoffset") {
		if (inherit)
			n = parent.dashOffset;
		else if (!scalar(value, n))
			return false;
		s.dashOffset = n;
		return true;
	}
	if (property == "visibility") {
		if (inherit)
			s.hidden = parent.hidden;
		else if (value == "visible")
			s.hidden = false;
		else if (value == "hidden" || value == "collapse")
			s.hidden = true;
		else
			return false;
		return true;
	}
	if (property == "display") {
		// display:none on an ancestor is handled in the tree visitor.
		s.displayNone = value == "none";
		return true;
	}
	if (property == "text-anchor" || property == "text-align") {
		if (inherit)
			s.anchor = parent.anchor;
		else if (value == "start" || value == "left")
			s.anchor = TextAnchor.start;
		else if (value == "middle" || value == "center")
			s.anchor = TextAnchor.middle;
		else if (value == "end" || value == "right")
			s.anchor = TextAnchor.end;
		else
			return false;
		return true;
	}
	if (property == "dominant-baseline" || property == "alignment-baseline") {
		if (inherit)
			s.baseline = parent.baseline;
		else if (value == "central")
			s.baseline = Baseline.central;
		else if (value == "middle")
			s.baseline = Baseline.middle;
		else if (value == "hanging")
			s.baseline = Baseline.hanging;
		else if (value == "text-before-edge" || value == "before-edge" || value == "text-top")
			s.baseline = Baseline.beforeEdge;
		else if (value == "text-after-edge" || value == "after-edge" || value == "text-bottom")
			s.baseline = Baseline.afterEdge;
		else if (value == "auto" || value == "alphabetic" || value == "baseline")
			s.baseline = Baseline.alphabetic;
		else
			return false;
		return true;
	}
	if (property == "font-weight") {
		// One regular face: weights from 600 are drawn with synthetic bold.
		if (inherit)
			s.bold = parent.bold;
		else if (value == "normal" || value == "lighter")
			s.bold = false;
		else if (value == "bold" || value == "bolder")
			s.bold = true;
		else if (scalar(value, n) && n >= 1 && n <= 1000)
			s.bold = n >= 600;
		else
			return false;
		return true;
	}
	if (property == "filter") {
		if (value == "none") {
			s.shadow = DropShadow.init;
			return true;
		}
		DropShadow shadow;
		if (!parseDropShadow(value, s.currentColor, parent.fontSize, shadow))
			return false;
		s.shadow = shadow;
		return true;
	}
	if (property == "rx" || property == "ry") {
		if (inherit)
			n = property == "rx" ? parent.rx : parent.ry;
		else if (value == "auto")
			n = double.nan;
		else if (!lengthValue(value, parent.fontSize, -1, n) || !(n >= 0))
			return false;
		if (property == "rx")
			s.rx = n;
		else
			s.ry = n;
		return true;
	}
	if (property == "marker-start" || property == "marker-end" || property == "marker-mid") {
		auto id = inherit ? (property == "marker-start" ? parent.startMarker
				: property == "marker-mid" ? parent.midMarker : parent.endMarker) : markerId(doc,
				value);
		if (!id && value != "none" && !inherit)
			return false;
		if (property == "marker-start")
			s.startMarker = id;
		else if (property == "marker-mid")
			s.midMarker = id;
		else
			s.endMarker = id;
		return true;
	}
	return false;
}

private bool known(const(char)[] p)
{
	static foreach (x; styledProperties)
		if (p == x)
			return true;
	return false;
}

private bool nonVisual(const(char)[] p)
{
	// Browser interaction and metadata deliberately not used for reading.
	// Diagram text always uses the reader's monospace face, which is also
	// the face the diagram was laid out with, so font-family changes nothing.
	return p == "cursor" || p == "pointer-events" || p == "animation" || p == "transition"
		|| p == "max-width" || p == "position" || p == "z-index" || p == "font-family";
}
/// Declared but without effect: a CSS background on an SVG element (SVG
/// paints with fill), or a filter, clip or mask explicitly set to none.
private bool inert(const Document doc, NodeId id, const(char)[] key, const(char)[] value)
{
	if (key.length >= 10 && key[0 .. 10] == "background" && doc.node(id)
			.namespaceId == DomNamespace.svg)
		return true;
	return (key == "filter" || key == "clip-path" || key == "mask") && trimmed(value) == "none";
}

private bool overrides(const ref CascadeEntry incoming, const ref CascadeEntry earlier)
{
	if (incoming.important != earlier.important)
		return incoming.important;
	if (incoming.inlineSource != earlier.inlineSource)
		return incoming.inlineSource;
	return compareSpecificity(incoming.specificity, earlier.specificity) >= 0;
}

private bool find(const ref CascadedStyle declarations, const(char)[] property,
		out CascadeEntry entry)
{
	foreach (const ref e; declarations.entries)
		if (asciiEqual(declarations.text(e.property), property)) {
			entry = e;
			return true;
		}
	return false;
}
/// Mask pass of a drop shadow: every visible paint becomes solid black
/// with its own alpha, so the surface records the element's coverage.
void blacken(ref Style s)
{
	if (s.fill.visible) {
		s.fill.shade = 0;
		s.fill.server = 0;
	}
	if (s.stroke.visible) {
		s.stroke.shade = 0;
		s.stroke.server = 0;
	}
}

/// The cascade of one element: each present source value of
/// `styledProperties` (presentation attribute overridden by the author,
/// then the local sheet) in resolution order, then every unknown visual
/// property in report order. Values are borrowed for the call only.
private bool cascadeNode(const Document doc, NodeId id, const StyleSheet author,
		const StyleSheet local, ref SvgResult report, scope void delegate(size_t,
			const(char)[]) nothrow value,
		scope void delegate(const(char)[]) nothrow unknown, out size_t skippedInline)
{
	CascadedStyle outer, inner;
	scope (exit) {
		outer.dispose();
		inner.dispose();
	}
	CssDiagnostic issue;
	if (!cascade(doc, id, author, outer, issue, false) || !cascade(doc, id,
			local, inner, issue, true)) {
		report.css = issue;
		report.error = SvgError.css;
		report.errorNode = id;
		return false;
	}
	const recovered = inner.inlineDiagnostics;
	skippedInline = recovered.invalidDeclarations + recovered.unsupportedDeclarations;
	static foreach (index, key; styledProperties) {
		{
			const(char)[] text = doc.attribute(id, key);
			CascadeEntry a, b;
			bool hasA = find(outer, key, a), hasB = find(inner, key, b);
			if (hasB && (!hasA || overrides(b, a)))
				text = inner.text(b.value);
			else if (hasA)
				text = outer.text(a.value);
			if (text.length)
				value(index, text);
		}
	}
	foreach (const ref e; outer.entries) {
		auto key = outer.text(e.property);
		CascadeEntry duplicateEntry;
		if (!known(key) && !nonVisual(key) && !find(inner, key,
				duplicateEntry) && !inert(doc, id, key, outer.text(e.value)))
			unknown(key);
	}
	foreach (const ref e; inner.entries) {
		auto key = inner.text(e.property);
		if (!known(key) && !nonVisual(key) && !inert(doc, id, key, inner.text(e.value)))
			unknown(key);
	}
	static foreach (key; ["clip-path", "mask", "vector-effect"]) {
		{
			auto text = doc.attribute(id, key);
			if (text.length && text != "none")
				unknown(key);
		}
	}
	return true;
}

/// Computed style of `id` over `parent`. With a cache bound to this
/// document the cascade of each element is computed once; the parent is
/// applied every time, so the style and report equal an uncached call.
bool resolveStyle(const Document doc, NodeId id, const StyleSheet author, const StyleSheet local,
		const ref Style parent, out Style s, ref SvgResult report, SvgStyleCache cache = null)
{
	s = parent;
	s.displayNone = false; // opacity is accumulated for this raster subset.
	s.rx = s.ry = double.nan;
	s.shadow = DropShadow.init;
	void property(size_t index, const(char)[] text)
	{
		if (!apply(doc, styledProperties[index], text, s, parent))
			unsupported(report, id, styledProperties[index], false, true);
	}

	if (cache is null) {
		size_t skipped;
		scope sink = (const(char)[] key) { unsupported(report, id, key); };
		if (!cascadeNode(doc, id, author, local, report, &property, sink, skipped))
			return false;
		report.skippedInlineDeclarations += skipped;
		return true;
	}
	auto entry = id in cache.nodes;
	if (entry is null) {
		SvgStyleCache.NodeStyle computed;
		scope keep = (size_t index, const(char)[] text) {
			computed.values ~= SvgStyleCache.Value(cast(ubyte) index, text.idup);
		};
		scope note = (const(char)[] key) { computed.unknown ~= key.idup; };
		if (!cascadeNode(doc, id, author, local, report, keep, note, computed.skippedInline))
			return false;
		try
			cache.nodes[id] = computed;
		catch (Exception)
			return false;
		entry = id in cache.nodes;
	}
	report.skippedInlineDeclarations += entry.skippedInline;
	foreach (const ref v; entry.values)
		property(v.property, v.text);
	foreach (key; entry.unknown)
		unsupported(report, id, key);
	return true;
}
