// Bounded synchronous adapter for actual D Canvas2D contexts.
module pbengine.canvas.web.host;

import pbengine.canvas;
import pbengine.canvas.web.registry : CanvasRegistry, Entry;
import pbengine.canvas.web.args : Args, fontValue;
import pbengine.canvas.web.facade : canvasFacade;
import pbengine.dom : Document, NodeId, byteEqual;
import pbengine.font : Font;
import pbengine.js : JsVm, JsResult;
import pbengine.svg.colors : parseColor;
import core.stdc.stdio : snprintf;
import core.stdc.string : memcpy;
import std.algorithm.comparison : min;

private bool finish(int n, char[] buffer, out size_t length) nothrow @nogc
{
	if (n < 0 || cast(size_t) n >= buffer.length)
		return false;
	length = cast(size_t) n;
	return true;
}

private bool literal(const(char)[] value, char[] buffer, out size_t length) nothrow @nogc
{
	if (value.length > buffer.length)
		return false;
	if (value.length)
		memcpy(buffer.ptr, value.ptr, value.length);
	length = value.length;
	return true;
}

private bool numbers(const(double)[] values, char[] buffer, out size_t length) nothrow @nogc
{
	foreach (i, v; values) {
		const n = snprintf(buffer.ptr + length, buffer.length - length, i ? ",%.17g" : "%.17g", v);
		if (n < 0 || cast(size_t) n >= buffer.length - length)
			return false;
		length += cast(size_t) n;
	}
	return true;
}

private bool paintResult(Paint paint, char[] buffer, out size_t length) nothrow @nogc
{
	const shade = cast(uint) paint.shade;
	const n = paint.alpha == 255 ? snprintf(buffer.ptr, buffer.length,
			"#%02x%02x%02x", shade, shade, shade) : snprintf(buffer.ptr, buffer.length,
			"rgba(%u,%u,%u,%.9g)", shade, shade, shade, paint.alpha / 255.0);
	return finish(n, buffer, length);
}

private bool parseEnum(E)(const(char)[] text, const(string)[] names, out E result) nothrow @nogc
{
	foreach (i, name; names)
		if (byteEqual(text, name)) {
			result = cast(E) i;
			return true;
		}
	return false;
}

private immutable string[] capNames = ["butt", "round", "square"];
private immutable string[] joinNames = ["miter", "round", "bevel"];
private immutable string[] alignNames = [
	"start", "end", "left", "right", "center"
];
private immutable string[] baselineNames = [
	"alphabetic", "top", "middle", "bottom"
];
private immutable string[] ruleNames = ["nonzero", "evenodd"];

private bool property(Args a, ref Canvas2D c, ref CanvasRegistry registry,
		char[] output, out size_t used) nothrow @nogc
{
	if (a.count != 3 && a.count != 4)
		return false;
	const name = a.at(2);
	const setting = a.count == 4;
	if (byteEqual(name, "fillStyle") || byteEqual(name, "strokeStyle")) {
		const fill = byteEqual(name, "fillStyle");
		if (!setting) {
			const identity = fill ? c.fillGradientIdentity : c.strokeGradientIdentity;
			if (identity !is null) {
				const id = registry.gradientId(identity);
				return id && finish(snprintf(output.ptr, output.length, "@%u", id), output, used);
			}
			return paintResult(fill ? c.fillStyle : c.strokeStyle, output, used);
		}
		ubyte shade, alpha;
		if (a.at(3).length > 512)
			return false;
		if (!parseColor(a.at(3), shade, alpha))
			return true; // invalid CSS color leaves previous paint
		return fill ? c.setFillStyle(shade, alpha) : c.setStrokeStyle(shade, alpha);
	}
	if (byteEqual(name, "font")) {
		if (!setting) {
			const family = c.isMonospace ? "monospace".ptr : "sans-serif".ptr;
			const slant = c.fontSlant == FontSlant.italic ? "italic ".ptr
				: c.fontSlant == FontSlant.oblique ? "oblique ".ptr : "".ptr;
			const n = c.fontWeight == 400 ? snprintf(output.ptr, output.length,
					"%s%.12gpx %s", slant, c.fontSize, family) : snprintf(output.ptr, output.length,
					"%s%u %.12gpx %s", slant, c.fontWeight, c.fontSize, family);
			return finish(n, output, used);
		}
		double size;
		uint weight;
		FontSlant slant;
		bool mono;
		return fontValue(a.at(3), size, weight, slant, mono) && c.setFont(size,
				weight, slant, mono);
	}
	if (byteEqual(name, "lineCap")) {
		if (!setting)
			return literal(capNames[c.lineCap], output, used);
		LineCap value;
		return parseEnum(a.at(3), capNames, value) && c.setLineCap(value);
	}
	if (byteEqual(name, "lineJoin")) {
		if (!setting)
			return literal(joinNames[c.lineJoin], output, used);
		LineJoin value;
		return parseEnum(a.at(3), joinNames, value) && c.setLineJoin(value);
	}
	if (byteEqual(name, "textAlign")) {
		if (!setting)
			return literal(alignNames[c.textAlign], output, used);
		TextAlign value;
		return parseEnum(a.at(3), alignNames, value) && c.setTextAlign(value);
	}
	if (byteEqual(name, "textBaseline")) {
		if (!setting)
			return literal(baselineNames[c.textBaseline], output, used);
		TextBaseline value;
		return parseEnum(a.at(3), baselineNames, value) && c.setTextBaseline(value);
	}
	double v;
	if (byteEqual(name, "lineWidth")) {
		if (setting)
			return a.realAt(3, v) && c.setLineWidth(v);
		v = c.lineWidth;
	} else if (byteEqual(name, "globalAlpha")) {
		if (setting)
			return a.realAt(3, v) && c.setGlobalAlpha(v);
		v = c.globalAlpha;
	} else if (byteEqual(name, "miterLimit")) {
		if (setting)
			return a.realAt(3, v) && c.setMiterLimit(v);
		v = c.miterLimit;
	} else if (byteEqual(name, "lineDashOffset")) {
		if (setting)
			return a.realAt(3, v) && c.setLineDashOffset(v);
		v = c.lineDashOffset;
	} else
		return false;
	return finish(snprintf(output.ptr, output.length, "%.17g", v), output, used);
}

private bool invoke(Args a, ref Entry e, ref CanvasRegistry registry, char[] output, out size_t used) nothrow @nogc
{
	ref c = e.context;
	const op = a.at(0);
	double[1] v1;
	double[2] v2;
	double[4] v4;
	double[6] v6;
	if (byteEqual(op, "property"))
		return property(a, c, registry, output, used);
	if (byteEqual(op, "gradientStyle")) {
		uint id;
		if (a.count != 4 || !a.uintAt(3, id))
			return false;
		auto gradient = registry.gradientAt(id);
		if (gradient is null)
			return false;
		if (byteEqual(a.at(2), "fillStyle"))
			return c.setFillGradient(*gradient);
		if (byteEqual(a.at(2), "strokeStyle"))
			return c.setStrokeGradient(*gradient);
		return false;
	}
	if (byteEqual(op, "createLinearGradient") || byteEqual(op,
			"createRadialGradient") || byteEqual(op, "createConicGradient")) {
		const linear = byteEqual(op, "createLinearGradient"),
			radial = byteEqual(op, "createRadialGradient");
		double[3] v3;
		if (linear && !a.numberList(v4) || radial && !a.numberList(v6)
				|| (!linear && !radial && !a.numberList(v3)))
			return false;
		uint id;
		auto gradient = registry.allocateGradient(id);
		if (gradient is null)
			return false;
		const ok = linear ? c.createLinearGradient(v4[0], v4[1], v4[2], v4[3],
				*gradient) : radial ? c.createRadialGradient(v6[0], v6[1],
				v6[2], v6[3], v6[4], v6[5], *gradient) : c.createConicGradient(v3[0],
				v3[1], v3[2], *gradient);
		if (!ok) {
			registry.discardLastGradient(id);
			return false;
		}
		return finish(snprintf(output.ptr, output.length, "%u", id), output, used);
	}
	if (byteEqual(op, "save"))
		return a.count == 2 && c.save();
	if (byteEqual(op, "restore"))
		return a.count == 2 && c.restore();
	if (byteEqual(op, "beginPath"))
		return a.count == 2 && c.beginPath();
	if (byteEqual(op, "closePath"))
		return a.count == 2 && c.closePath();
	if (byteEqual(op, "stroke"))
		return a.count == 2 && c.stroke();
	if (byteEqual(op, "fill") || byteEqual(op, "clip")) {
		FillRule rule;
		if (a.count != 3 || !parseEnum(a.at(2), ruleNames, rule))
			return false;
		if (byteEqual(op, "fill"))
			return c.fill(rule);
		return registry.clipBudget(e.surface.pixels.length) && c.clip(rule);
	}
	if (byteEqual(op, "resetTransform"))
		return a.count == 2 && c.resetTransform();
	if (byteEqual(op, "getTransform")) {
		if (a.count != 2)
			return false;
		const m = c.currentTransform;
		const double[6] values = [m.a, m.b, m.c, m.d, m.e, m.f];
		return numbers(values[], output, used);
	}
	if (byteEqual(op, "setTransform") || byteEqual(op, "transform")) {
		if (!a.numberList(v6))
			return false;
		const m = Matrix(v6[0], v6[1], v6[2], v6[3], v6[4], v6[5]);
		return byteEqual(op, "setTransform") ? c.setTransform(m) : c.transform(m);
	}
	if (byteEqual(op, "rotate"))
		return a.numberList(v1) && c.rotate(v1[0]);
	if (byteEqual(op, "translate"))
		return a.numberList(v2) && c.translate(v2[0], v2[1]);
	if (byteEqual(op, "scale"))
		return a.numberList(v2) && c.scale(v2[0], v2[1]);
	if (byteEqual(op, "moveTo"))
		return a.numberList(v2) && c.moveTo(v2[0], v2[1]);
	if (byteEqual(op, "lineTo"))
		return a.numberList(v2) && c.lineTo(v2[0], v2[1]);
	if (byteEqual(op, "quadraticCurveTo"))
		return a.numberList(v4) && c.quadraticCurveTo(v4[0], v4[1], v4[2], v4[3]);
	if (byteEqual(op, "bezierCurveTo"))
		return a.numberList(v6) && c.bezierCurveTo(v6[0], v6[1], v6[2], v6[3], v6[4], v6[5]);
	if (byteEqual(op, "rect"))
		return a.numberList(v4) && c.rect(v4[0], v4[1], v4[2], v4[3]);
	if (byteEqual(op, "fillRect"))
		return a.numberList(v4) && c.fillRect(v4[0], v4[1], v4[2], v4[3]);
	if (byteEqual(op, "strokeRect"))
		return a.numberList(v4) && c.strokeRect(v4[0], v4[1], v4[2], v4[3]);
	if (byteEqual(op, "clearRect"))
		return a.numberList(v4) && c.clearRect(v4[0], v4[1], v4[2], v4[3]);
	if (byteEqual(op, "arc") || byteEqual(op, "arcTo")) {
		double[5] n;
		const arc = byteEqual(op, "arc");
		if (a.count != (arc ? 8 : 7))
			return false;
		foreach (i, ref v; n)
			if (!a.realAt(i + 2, v))
				return false;
		return arc ? c.arc(n[0], n[1], n[2], n[3], n[4], byteEqual(a.at(7), "1")) : c.arcTo(n[0],
				n[1], n[2], n[3], n[4]);
	}
	if (byteEqual(op, "ellipse")) {
		if (a.count != 10)
			return false;
		double[7] n;
		foreach (i, ref v; n)
			if (!a.realAt(i + 2, v))
				return false;
		return c.ellipse(n[0], n[1], n[2], n[3], n[4], n[5], n[6], byteEqual(a.at(9), "1"));
	}
	if (byteEqual(op, "setLineDash")) {
		const n = a.count - 2;
		if (n > maxDashEntries)
			return false;
		double[maxDashEntries] values;
		foreach (i; 0 .. n)
			if (!a.realAt(i + 2, values[i]))
				return false;
		return c.setLineDash(values[0 .. n]);
	}
	if (byteEqual(op, "getLineDash"))
		return a.count == 2 && numbers(c.lineDash, output, used);
	if (byteEqual(op, "measureText")) {
		CanvasTextMetrics m;
		if (a.count != 3 || !c.measureText(a.at(2), m))
			return false;
		const double[7] values = [
			m.width, m.actualBoundingBoxLeft, m.actualBoundingBoxRight,
			m.actualBoundingBoxAscent, m.actualBoundingBoxDescent,
			m.fontBoundingBoxAscent, m.fontBoundingBoxDescent
		];
		return numbers(values[], output, used);
	}
	if (byteEqual(op, "fillText")) {
		double x, y, limit = double.infinity;
		return (a.count == 5 || a.count == 6) && a.realAt(3, x) && a.realAt(4,
				y) && (a.count == 5 || a.realAt(5, limit)) && c.fillText(a.at(2), x, y, limit);
	}
	return false;
}

private int describeFailure(ref CanvasRegistry registry, Args a,
		Canvas2D* context, const(char)** output, size_t* len) nothrow @nogc
{
	auto op = a.at(0), first = a.at(2), second = a.at(3);
	const n = snprintf(registry.reply.ptr, registry.reply.length,
			"Canvas operation unsupported, invalid, or exceeded limits: op=%.*s arg2=%.*s arg3=%.*s error=%u",
			cast(int) min(op.length, cast(size_t) 80), op.ptr is null ? "".ptr
			: op.ptr, cast(int) min(first.length, cast(size_t) 160),
			first.ptr is null ? "".ptr : first.ptr, cast(int) min(second.length,
				cast(size_t) 160), second.ptr is null ? "".ptr : second.ptr,
			context is null ? 0u : cast(uint) context.lastError);
	if (n >= 0 && cast(size_t) n < registry.reply.length) {
		*output = registry.reply.ptr;
		*len = cast(size_t) n;
	}
	return 0;
}

private extern (C) int canvasCall(void* opaque, size_t argc,
		const(char*)* argv, const(size_t)* lengths, const(char)** output, size_t* len) nothrow @nogc
{
	auto registry = cast(CanvasRegistry*) opaque;
	enum invalid = "Canvas operation unsupported, invalid, or exceeded limits";
	*output = invalid.ptr;
	*len = invalid.length;
	if (registry is null || argc < 2 || argc > maxDashEntries + 2 || argv is null || lengths is null)
		return 0;
	Args a = Args(argc, argv, lengths);
	NodeId id;
	if (!a.uintAt(1, id))
		return 0;
	if (byteEqual(a.at(0), "gradientStop")) {
		uint gradientId;
		double offset;
		ubyte shade, alpha;
		if (a.count != 5 || !a.uintAt(2, gradientId) || !a.realAt(3, offset)
				|| a.at(4).length > 512 || !parseColor(a.at(4), shade, alpha))
			return 0;
		auto gradient = registry.gradientAt(gradientId);
		if (gradient is null || !gradient.addColorStop(offset, shade, alpha))
			return 0;
		*output = registry.reply.ptr;
		*len = 0;
		return 1;
	}
	const resize = byteEqual(a.at(0), "resize"), get = byteEqual(a.at(0), "get");
	Entry* entry;
	if (!registry.access(id, resize, !resize, entry))
		return describeFailure(*registry, a, null, output, len);
	size_t used;
	if (resize || get) {
		if (argc != 2)
			return 0;
	} else if (entry is null || !invoke(a, *entry, *registry, registry.reply[], used))
		return describeFailure(*registry, a, entry is null ? null : &entry.context, output, len);
	*output = registry.reply.ptr;
	*len = used;
	return 1;
}

// Call after bindWebDom. Registry, DOM and fonts stay alive until vm.close().
bool bindCanvas(JsVm vm, ref Document doc, ref CanvasRegistry registry,
		Font* regular = null, Font* mono = null) nothrow @nogc
{
	if (!registry.initialize(doc, regular, mono))
		return false;
	if (!vm.registerHost("__pbengineCanvas", &registry, &canvasCall))
		return false;
	JsResult result;
	return vm.eval(canvasFacade, result);
}
