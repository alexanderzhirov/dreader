/// Canvas property descriptors expose actual native saved-state properties.
module pbengine.jsbridge.canvas_styles;

import pbengine.script : Interpreter, Value, JsObject, JsError, ErrorKind, Span;
import pbengine.script : NativeContext;
import pbengine.jsbridge.canvas_binding;
import pbengine.jsbridge.canvas_host : canvasReceiver;
import pbengine.canvas : Canvas2D, CanvasError, CanvasGradient, Paint,
	FontSlant, LineCap, LineJoin, TextAlign, TextBaseline;
import pbengine.canvas.web.args : fontValue;
import pbengine.svg.colors : parseColor;
import std.conv : to;
import std.format : format;
import std.math : isFinite;
import std.traits : EnumMembers;

void styleResult(Canvas2D* native, bool ok)
{
	// Invalid CSS values are ignored, as in the browser API. Real renderer
	// allocation/target/geometry failures are not ignored.
	if (!ok && native.lastError != CanvasError.invalidArgument)
		checked(native, false);
}

private void bindNumeric(string property, string setter)(Interpreter vm, JsObject proto)
{
	hostAccessor(vm, proto, property.to!wstring, delegate Value(NativeContext c,
			Value receiver, Value[] args) {
		auto native = canvasReceiver(receiver).nativeContext;
		return Value.number(__traits(getMember, *native, property));
	}, delegate Value(NativeContext c, Value receiver, Value[] args) {
		auto native = canvasReceiver(receiver).nativeContext;
		double value = c.number(argument(args, 0));
		if (isFinite(value))
			styleResult(native, __traits(getMember, *native, setter)(value));
		return Value.undefinedValue;
	});
}

private void bindEnum(E, string property, string setter)(Interpreter vm, JsObject proto)
{
	hostAccessor(vm, proto, property.to!wstring, delegate Value(NativeContext c,
			Value receiver, Value[] args) {
		auto native = canvasReceiver(receiver).nativeContext;
		return Value.text(__traits(getMember, *native, property).to!wstring);
	}, delegate Value(NativeContext c, Value receiver, Value[] args) {
		auto native = canvasReceiver(receiver).nativeContext;
		auto text = c.text(argument(args, 0));
		static foreach (item; EnumMembers!E) {
			if (text == item.to!wstring) {
				styleResult(native, __traits(getMember, *native, setter)(item));
				return Value.undefinedValue;
			}
		}
		return Value.undefinedValue;
	});
}

private wstring paintText(Paint paint)
{
	if (paint.alpha == 255)
		return format!"#%02x%02x%02x"(paint.shade, paint.shade, paint.shade).to!wstring;
	return format!"rgba(%s,%s,%s,%.9g)"(paint.shade, paint.shade, paint.shade, paint.alpha / 255.0)
		.to!wstring;
}

private void bindPaint(bool fill)(Interpreter vm, JsObject proto)
{
	enum key = fill ? "fillStyle"w : "strokeStyle"w;
	hostAccessor(vm, proto, key, delegate Value(NativeContext c, Value receiver, Value[] args) {
		auto context = canvasReceiver(receiver);
		auto native = context.nativeContext;
		static if (fill) {
			if (native.fillGradientIdentity !is null)
				return context.gradientValue(native.fillGradientIdentity);
			return Value.text(paintText(native.fillStyle));
		} else {
			if (native.strokeGradientIdentity !is null)
				return context.gradientValue(native.strokeGradientIdentity);
			return Value.text(paintText(native.strokeStyle));
		}
	}, delegate Value(NativeContext c, Value receiver, Value[] args) {
		auto context = canvasReceiver(receiver);
		auto native = context.nativeContext;
		auto value = argument(args, 0);
		if (auto gradient = context.asGradient(value)) {
			static if (fill)
				checked(native, native.setFillGradient(*gradient));
			else
				checked(native, native.setStrokeGradient(*gradient));
			return Value.undefinedValue;
		}
		auto color = utf8(c, value);
		ubyte shade, alpha;
		if (color.length <= 512 && parseColor(color, shade, alpha)) {
			static if (fill)
				checked(native, native.setFillStyle(shade, alpha));
			else
				checked(native, native.setStrokeStyle(shade, alpha));
		}
		return Value.undefinedValue;
	});
}

package void installCanvasStyles(Interpreter vm, JsObject proto)
{
	bindNumeric!("globalAlpha", "setGlobalAlpha")(vm, proto);
	bindNumeric!("lineWidth", "setLineWidth")(vm, proto);
	bindNumeric!("miterLimit", "setMiterLimit")(vm, proto);
	bindNumeric!("lineDashOffset", "setLineDashOffset")(vm, proto);
	bindEnum!(LineCap, "lineCap", "setLineCap")(vm, proto);
	bindEnum!(LineJoin, "lineJoin", "setLineJoin")(vm, proto);
	bindEnum!(TextAlign, "textAlign", "setTextAlign")(vm, proto);
	bindEnum!(TextBaseline, "textBaseline", "setTextBaseline")(vm, proto);
	bindPaint!true(vm, proto);
	bindPaint!false(vm, proto);
	hostAccessor(vm, proto, "font"w, delegate Value(NativeContext c, Value receiver, Value[] args) {
		auto native = canvasReceiver(receiver).nativeContext;
		string value;
		if (native.fontSlant != FontSlant.normal)
			value ~= native.fontSlant.to!string ~ " ";
		if (native.fontWeight != 400)
			value ~= native.fontWeight.to!string ~ " ";
		value ~= format!"%gpx %s"(native.fontSize, native.isMonospace ? "monospace" : "sans-serif");
		return Value.text(value.to!wstring);
	}, delegate Value(NativeContext c, Value receiver, Value[] args) {
		auto native = canvasReceiver(receiver).nativeContext;
		auto font = utf8(c, argument(args, 0));
		double size;
		uint weight;
		FontSlant slant;
		bool mono;
		if (fontValue(font, size, weight, slant, mono))
			styleResult(native, native.setFont(size, weight, slant, mono));
		return Value.undefinedValue;
	});
}
