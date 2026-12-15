/// Direct typed calls to the native D path, transform and text drawing core.
module pbengine.jsbridge.canvas_methods;

import pbengine.script : Interpreter, Value, ValueKind, JsObject, JsError, ErrorKind, Span;
import pbengine.script : NativeContext;
import pbengine.jsbridge.canvas_binding;
import pbengine.jsbridge.canvas_host : canvasReceiver;
import pbengine.canvas : Canvas2D, CanvasGradient, CanvasTextMetrics, Matrix,
	FillRule, maxDashEntries;
import pbengine.script : truthy;
import std.conv : to;
import std.math : isFinite, isNaN;
import std.meta : AliasSeq;
import std.traits : Parameters;

private enum bool raster(string name) = name == "fillRect"
	|| name == "strokeRect" || name == "clearRect" || name == "stroke";

/// Derive the binding and argument count from the actual D native method.
private void bindNumbers(string name)(Interpreter vm, JsObject proto)
{
	enum size_t n = Parameters!(__traits(getMember, Canvas2D, name)).length;
	hostMethod(vm, proto, name.to!wstring, n, delegate Value(NativeContext c,
			Value receiver, Value[] args) {
		auto object = canvasReceiver(receiver);
		double[n] values;
		if (!numbers(c, args, values))
			return Value.undefinedValue;
		auto native = object.nativeContext;
		static if (raster!name)
			object.chargePaint(c);
		static if (n == 0) {
			static if (name == "stroke")
				if (args.length)
					throw new JsError(ErrorKind.unsupported, Span.init,
						"external Path2D not supported");
			checked(native, __traits(getMember, *native, name)());
		} else static if (n == 1)
			checked(native, __traits(getMember, *native, name)(values[0]));
		else static if (n == 2)
			checked(native, __traits(getMember, *native, name)(values[0], values[1]));
		else static if (n == 4)
			checked(native, __traits(getMember, *native, name)(values[0],
				values[1], values[2], values[3]));
		else static if (n == 5)
			checked(native, __traits(getMember, *native, name)(values[0],
				values[1], values[2], values[3], values[4]));
		else static if (n == 6)
			checked(native, __traits(getMember, *native, name)(values[0],
				values[1], values[2], values[3], values[4], values[5]));
		else
			static assert(false, "unhandled native method arity");
		return Value.undefinedValue;
	});
}

private FillRule fillRule(NativeContext c, Value[] args)
{
	auto value = argument(args, 0);
	if (value.kind == ValueKind.undefined)
		return FillRule.nonzero;
	if (value.kind != ValueKind.text)
		throw new JsError(ErrorKind.unsupported, Span.init, "external Path2D unsupported");
	switch (value.asText) {
	case "nonzero"w:
		return FillRule.nonzero;
	case "evenodd"w:
		return FillRule.evenOdd;
	default:
		throw new JsError(ErrorKind.type, Span.init, "invalid canvas fill rule");
	}
}

private Value fillOrClip(bool clip)(NativeContext c, Value receiver, Value[] args)
{
	auto object = canvasReceiver(receiver);
	auto native = object.nativeContext;
	auto rule = fillRule(c, args);
	object.chargePaint(c);
	static if (clip) {
		if (!object.clipAvailable())
			throw new JsError(ErrorKind.resourceLimit, Span.init, "native canvas clip budget");
		checked(native, native.clip(rule));
	} else
		checked(native, native.fill(rule));
	return Value.undefinedValue;
}

private Value arcOrEllipse(bool ellipse)(NativeContext c, Value receiver, Value[] args)
{
	auto object = canvasReceiver(receiver);
	auto native = object.nativeContext;
	enum n = ellipse ? 7 : 5;
	double[n] values;
	if (!numbers(c, args, values))
		return Value.undefinedValue;
	bool anticlockwise = argument(args, n).truthy;
	static if (ellipse)
		checked(native, native.ellipse(values[0], values[1], values[2],
				values[3], values[4], values[5], values[6], anticlockwise));
	else
		checked(native, native.arc(values[0], values[1], values[2], values[3],
				values[4], anticlockwise));
	return Value.undefinedValue;
}

private double matrixField(NativeContext context, Value object, wstring first,
		wstring aliasName, double fallback)
{
	auto a = context.get(object, first);
	auto b = context.get(object, aliasName);
	if (a.kind == ValueKind.undefined && b.kind == ValueKind.undefined)
		return fallback;
	if (a.kind == ValueKind.undefined)
		return context.number(b);
	double n = context.number(a);
	if (b.kind != ValueKind.undefined) {
		double m = context.number(b);
		if (n != m && !(isNaN(n) && isNaN(m)))
			throw new JsError(ErrorKind.type, Span.init, "inconsistent affine matrix members");
	}
	return n;
}

private Value transform(bool set)(NativeContext c, Value receiver, Value[] args)
{
	auto object = canvasReceiver(receiver);
	auto native = object.nativeContext;
	double[6] values;
	static if (set) {
		if (args.length == 0) {
			checked(native, native.resetTransform());
			return Value.undefinedValue;
		}
		if (args.length == 1 && args[0].kind == ValueKind.object) {
			auto m = args[0];
			static immutable wstring[6] domNames = [
				"m11"w, "m12"w, "m21"w, "m22"w, "m41"w, "m42"w
			];
			static foreach (i, key; ["a"w, "b"w, "c"w, "d"w, "e"w, "f"w])
				values[i] = matrixField(c, m, key, domNames[i], i == 0 || i == 3 ? 1 : 0);
			foreach (n; values)
				if (!isFinite(n))
					return Value.undefinedValue;
		} else if (!numbers(c, args, values))
			return Value.undefinedValue;
	} else if (!numbers(c, args, values))
		return Value.undefinedValue;
	auto matrix = Matrix(values[0], values[1], values[2], values[3], values[4], values[5]);
	static if (set)
		checked(native, native.setTransform(matrix));
	else
		checked(native, native.transform(matrix));
	return Value.undefinedValue;
}

private Value matrixValue(NativeContext c, Matrix matrix)
{
	auto result = c.newObject(c.prototypeFor(ValueKind.object));
	double[6] values = [
		matrix.a, matrix.b, matrix.c, matrix.d, matrix.e, matrix.f
	];
	static foreach (i, key; ["a"w, "b"w, "c"w, "d"w, "e"w, "f"w]) {
		c.set(result, key, Value.number(values[i]));
		c.set(result, ["m11"w, "m12"w, "m21"w, "m22"w, "m41"w, "m42"w][i],
				Value.number(values[i]));
	}
	c.set(result, "is2D"w, Value.boolean(true));
	return result;
}

private Value gradient(string kind)(NativeContext c, Value receiver, Value[] args)
{
	auto object = canvasReceiver(receiver);
	auto native = object.nativeContext;
	enum n = kind == "linear" ? 4 : kind == "radial" ? 6 : 3;
	double[n] values;
	if (!numbers(c, args, values))
		throw new JsError(ErrorKind.type, Span.init, "non-finite canvas gradient");
	return object.createGradient(c, (ref CanvasGradient target) {
		static if (kind == "linear")
			return native.createLinearGradient(values[0], values[1], values[2], values[3], target);
		else static if (kind == "radial")
			return native.createRadialGradient(values[0], values[1], values[2],
				values[3], values[4], values[5], target);
		else
			return native.createConicGradient(values[0], values[1], values[2], target);
	});
}

package void installCanvasMethods(Interpreter vm, JsObject proto)
{
	static foreach (name; AliasSeq!("save", "restore", "beginPath",
			"closePath", "stroke", "resetTransform", "translate",
			"scale", "rotate", "moveTo", "lineTo", "quadraticCurveTo",
			"bezierCurveTo", "arcTo", "rect", "fillRect", "strokeRect", "clearRect"))
		bindNumbers!name(vm, proto);

	hostStaticMethod(vm, proto, "fill"w, 0, &fillOrClip!false);
	hostStaticMethod(vm, proto, "clip"w, 0, &fillOrClip!true);
	hostStaticMethod(vm, proto, "arc"w, 5, &arcOrEllipse!false);
	hostStaticMethod(vm, proto, "ellipse"w, 7, &arcOrEllipse!true);
	hostStaticMethod(vm, proto, "transform"w, 6, &transform!false);
	hostStaticMethod(vm, proto, "setTransform"w, 0, &transform!true);
	hostMethod(vm, proto, "getTransform"w, 0, (NativeContext c, Value receiver, Value[] args) {
		return matrixValue(c, canvasReceiver(receiver).nativeContext.currentTransform);
	});
	hostMethod(vm, proto, "getContextAttributes"w, 0, (NativeContext c,
			Value receiver, Value[] args) {
		canvasReceiver(receiver).nativeContext;
		auto result = c.newObject(c.prototypeFor(ValueKind.object));
		c.set(result, "alpha"w, Value.boolean(false));
		return result;
	});
	hostMethod(vm, proto, "setLineDash"w, 1, (NativeContext c, Value receiver, Value[] args) {
		auto native = canvasReceiver(receiver).nativeContext;
		requireCount(args, 1);
		auto input = c.iterate(args[0]);
		if (input.length > maxDashEntries)
			throw new JsError(ErrorKind.resourceLimit, Span.init, "canvas dash count limit");
		double[maxDashEntries] values;
		bool valid = true;
		foreach (i, v; input) {
			values[i] = c.number(v);
			valid = valid && isFinite(values[i]) && values[i] >= 0;
		}
		if (valid)
			checked(native, native.setLineDash(values[0 .. input.length]));
		return Value.undefinedValue;
	});
	hostMethod(vm, proto, "getLineDash"w, 0, (NativeContext c, Value receiver, Value[] args) {
		Value[] values;
		foreach (n; canvasReceiver(receiver).nativeContext.lineDash)
			values ~= Value.number(n);
		return c.newArray(values);
	});
	hostMethod(vm, proto, "measureText"w, 1, (NativeContext c, Value receiver, Value[] args) {
		auto native = canvasReceiver(receiver).nativeContext;
		requireCount(args, 1);
		auto text = utf8(c, args[0]);
		c.tick(Span.init, 1 + text.length);
		CanvasTextMetrics metrics;
		checked(native, native.measureText(text, metrics));
		auto result = c.newObject(c.prototypeFor(ValueKind.object));
		static foreach (key; AliasSeq!("width", "actualBoundingBoxLeft",
			"actualBoundingBoxRight", "actualBoundingBoxAscent",
			"actualBoundingBoxDescent", "fontBoundingBoxAscent", "fontBoundingBoxDescent"))
			result.asObject.defineData(key.to!wstring,
				Value.number(__traits(getMember, metrics, key)), false, true, false);
		return result;
	});
	hostMethod(vm, proto, "fillText"w, 3, (NativeContext c, Value receiver, Value[] args) {
		auto object = canvasReceiver(receiver);
		auto native = object.nativeContext;
		requireCount(args, 3);
		auto text = utf8(c, args[0]);
		// Optional Web IDL arguments explicitly passed as undefined are
		// equivalent to omission (Chart.js uses this for tick/legend text).
		const hasMaxWidth = args.length > 3 && args[3].kind != ValueKind.undefined;
		double x = c.number(args[1]), y = c.number(args[2]),
			maxWidth = hasMaxWidth ? c.number(args[3]) : double.infinity;
		if (!isFinite(x) || !isFinite(y) || !(maxWidth > 0) || hasMaxWidth && !isFinite(maxWidth))
			return Value.undefinedValue;
		c.tick(Span.init, 1 + text.length);
		object.chargePaint(c);
		checked(native, native.fillText(text, x, y, maxWidth));
		return Value.undefinedValue;
	});
	hostStaticMethod(vm, proto, "createLinearGradient"w, 4, &gradient!"linear");
	hostStaticMethod(vm, proto, "createRadialGradient"w, 6, &gradient!"radial");
	hostStaticMethod(vm, proto, "createConicGradient"w, 3, &gradient!"conic");
}
