/// Host function metadata and typed argument conversion for native graphics.
module pbengine.jsbridge.canvas_binding;

import pbengine.script : Interpreter, Value, ValueKind, JsObject, JsError, ErrorKind, Span;
import pbengine.script : NativeFunction, PropertyDescriptor;
import pbengine.script : NativeContext, NativeMethod, NativeStaticMethod;
import pbengine.canvas : Canvas2D, CanvasError;
import std.conv : to;
import std.utf : UTFException;
import std.math : isFinite;

package Value hostNative(Interpreter vm, wstring name, size_t length,
		NativeMethod callback, bool constructible = false)
{
	auto fn = new NativeFunction(callback, constructible);
	fn.setPrototype(vm.get(vm.intrinsic("Function"), "prototype"w).asObject);
	fn.defineData("name"w, Value.text(name), false, false, true);
	fn.defineData("length"w, Value.number(length), false, false, true);
	return Value.object(fn);
}

package void hostMethod(Interpreter vm, JsObject target, wstring name,
		size_t length, NativeMethod callback)
{
	target.defineData(name, hostNative(vm, name, length, callback), true, false, true);
}

package void hostStaticMethod(Interpreter vm, JsObject target, wstring name,
		size_t length, NativeStaticMethod callback)
{
	hostMethod(vm, target, name, length, (NativeContext c, Value receiver,
			Value[] args) => callback(c, receiver, args));
}

package void hostAccessor(Interpreter vm, JsObject target, wstring name,
		NativeMethod getter, NativeMethod setter = null)
{
	auto read = hostNative(vm, "get "w ~ name, 0, getter);
	auto write = setter is null ? Value.undefinedValue : hostNative(vm, "set "w ~ name, 1, setter);
	target.defineOwn(name, PropertyDescriptor.access(read, write, true, true));
}

package void hostConstructor(Interpreter vm, JsObject proto, string name)
{
	auto fn = hostNative(vm, name.to!wstring, 0, delegate Value(NativeContext _,
			Value receiver, Value[] args) {
		throw new JsError(ErrorKind.type, Span.init, "illegal local host constructor");
	}, true);
	fn.asObject.defineData("prototype"w, Value.object(proto), false, false, false);
	proto.defineData("constructor"w, fn, true, false, true);
	vm.bind(name, fn);
}

package Value argument(Value[] args, size_t index)
{
	return index < args.length ? args[index] : Value.undefinedValue;
}

package void requireCount(Value[] args, size_t count)
{
	if (args.length < count)
		throw new JsError(ErrorKind.type, Span.init, "not enough Canvas2D arguments");
}

package bool numbers(size_t N)(NativeContext context, Value[] args, ref double[N] result)
{
	requireCount(args, N);
	bool valid = true;
	static if (N != 0) {
		foreach (i, ref n; result) {
			n = context.number(args[i]);
			valid = valid && isFinite(n);
		}
	}
	return valid;
}

package string utf8(NativeContext context, Value value)
{
	try {
		return context.text(value).to!string;
	} catch (UTFException e) {
		throw new JsError(ErrorKind.unsupported, Span.init,
				"unpaired surrogate in local graphics text");
	}
}

package void checked(Canvas2D* canvas, bool ok)
{
	if (ok)
		return;
	auto error = canvas.lastError;
	switch (error) {
	case CanvasError.limit, CanvasError.allocation:
		throw new JsError(ErrorKind.resourceLimit,
				Span.init, "native canvas allocation/geometry limit");
	case CanvasError.font, CanvasError.unsupported:
		throw new JsError(ErrorKind.unsupported,
				Span.init, "native canvas operation unavailable: " ~ error.to!string);
	case CanvasError.invalidArgument:
		throw new JsError(ErrorKind.range,
				Span.init, "invalid native canvas argument");
	default:
		throw new JsError(ErrorKind.type, Span.init,
				"native canvas operation failed: " ~ error.to!string);
	}
}
