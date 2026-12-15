/// Bounded real diagnostic console shared by local rendering libraries.
/// No browser object, I/O capability or network access is exposed to JS.
module pbengine.jsbridge.local_console;

import pbengine.script : Interpreter, Value, ValueKind, JsObject, JsError, ErrorKind, Span;
import pbengine.script : NativeContext;
import pbengine.jsbridge.canvas_binding : hostNative;
import pbengine.script : truthy;
import std.algorithm.comparison : min;
import std.conv : to;
import std.stdio : stderr;

final class LocalConsoleHost {
	private Interpreter vm;
	private size_t logs;

	this(Interpreter vm)
	{
		this.vm = vm;
	}

	private Value log(wstring level, Value[] args)
	{
		if (vm is null)
			throw new JsError(ErrorKind.type, Span.init, "local console closed");
		if (logs++ < 256) {
			stderr.write("js.console ", level.to!string);
			size_t remaining = 4096;
			foreach (arg; args) {
				if (!remaining)
					break;
				auto text = vm.text(arg);
				auto length = min(text.length, remaining);
				// Do not cut a valid UTF-16 surrogate pair at the log bound.
				if (length && text[length - 1] >= 0xd800 && text[length - 1] <= 0xdbff)
					--length;
				try
					stderr.write(" ", text[0 .. length].to!string);
				catch (Exception)
					stderr.write(" [invalid UTF-16 diagnostic]");
				remaining -= length;
			}
			stderr.writeln();
		}
		return Value.undefinedValue;
	}

	void install()
	{
		auto console = new JsObject(vm.prototypeFor(ValueKind.object));
		Value logMethod(wstring level)
		{
			return hostNative(vm, level, 0, delegate Value(NativeContext c,
					Value receiver, Value[] args) { return log(level, args); });
		}

		foreach (level; ["debug"w, "log"w, "info"w, "warn"w, "error"w, "trace"w])
			console.defineData(level, logMethod(level));
		console.defineData("assert"w, hostNative(vm, "assert"w, 1,
				delegate Value(NativeContext c, Value receiver, Value[] args) {
				return args.length && truthy(args[0]) ? Value.undefinedValue
				: log("error"w, args.length > 1 ? args[1 .. $] : []);
			}));
		vm.bind("console", Value.object(console));
	}

	void close() nothrow
	{
		vm = null;
	}
}
