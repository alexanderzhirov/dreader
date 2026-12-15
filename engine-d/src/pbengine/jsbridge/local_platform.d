/// Synchronous local Web platform for static documentation rendering.
/// Real clocks, bounded timers and local CSS/encoding/clone/grapheme APIs.
module pbengine.jsbridge.local_platform;

import pbengine.script;
import pbengine.script : JsCallable;
import pbengine.script : NativeContext;
import pbengine.jsbridge.canvas_binding : hostNative;
import pbengine.jsbridge.local_timers : LocalTimers;
import pbengine.jsbridge.local_console : LocalConsoleHost;
import pbengine.jsbridge.local_grapheme : installLocalGrapheme;
import pbengine.webplatform.cssom : cssOmGlue;
import pbengine.css.local : collectCssRules, LocalCssReport;
import pbengine.css.model : CssDiagnostic;
import core.stdc.stdlib : free;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_REALTIME;
import core.time : MonoTime;
import std.conv : to;
import std.string : fromStringz;

final class LocalPlatformHost {
	private Interpreter vm;
	private LocalTimers timers;
	private MonoTime origin;
	private LocalConsoleHost console;
	long timersUs, graphemeUs;

	this(Interpreter vm)
	{
		this.vm = vm;
		origin = MonoTime.currTime;
	}

	private void publish(string name)
	{
		auto value = vm.get(vm.intrinsic("globalThis"), name.to!wstring);
		if (value.kind == ValueKind.undefined)
			throw new JsError(ErrorKind.type, Span.init, "local platform did not expose " ~ name);
		vm.bind(name, value);
	}

	private Value cssRules(Value[] args)
	{
		if (vm is null || args.length != 2 || args[0].kind != ValueKind.text
				|| args[1].kind != ValueKind.text)
			throw new JsError(ErrorKind.type, Span.init, "invalid local CSS rule request");
		auto mode = args[0].asText;
		if (mode != "1"w && mode != "0"w)
			throw new JsError(ErrorKind.type, Span.init, "invalid CSS rule mode");
		auto source = args[1].asText.to!string;
		char* bytes;
		size_t length;
		CssDiagnostic error;
		LocalCssReport report;
		scope (exit)
			free(bytes);
		if (!collectCssRules(source, mode == "1"w, bytes, length, error, report))
			throw new JsError(ErrorKind.syntax, Span.init, error.message is null
					? "invalid local CSS rule" : error.message.fromStringz.idup);
		vm.allocate(Span.init, length * 2);
		return Value.text(bytes[0 .. length].to!wstring);
	}

	void install()
	{
		auto perf = new JsObject(vm.prototypeFor(ValueKind.object));
		timespec wall;
		if (clock_gettime(CLOCK_REALTIME, &wall) != 0)
			throw new JsError(ErrorKind.unsupported, Span.init, "local clock unavailable");
		perf.defineData("timeOrigin"w,
				Value.number(cast(double) wall.tv_sec * 1000 + wall.tv_nsec / 1_000_000.0),
				false, false, true);
		perf.defineData("now"w, hostNative(vm, "now"w, 0,
				delegate Value(NativeContext c, Value receiver, Value[] args) {
				return Value.number((MonoTime.currTime - origin).total!"usecs" / 1000.0);
			}), false, false, true);
		vm.bind("performance", Value.object(perf));
		console = new LocalConsoleHost(vm);
		console.install();
		vm.bind("queueMicrotask", (Value[] args) {
			if (!args.length || args[0].kind != ValueKind.object
				|| cast(JsCallable) args[0].asObject is null)
				throw new JsError(ErrorKind.type, Span.init,
					"microtask callback must be callable");
			queueScriptMicrotask(vm, args[0]);
			return Value.undefinedValue;
		});
		auto begin = MonoTime.currTime;
		timers = new LocalTimers(vm);
		timersUs = (MonoTime.currTime - begin).total!"usecs";
		vm.execute(parse(import("pbengine/webplatform/encoding.js")));
		foreach (name; ["TextEncoder", "TextDecoder", "btoa", "atob", "CSS"])
			publish(name);
		vm.execute(parse(import("pbengine/webplatform/clone.js")));
		publish("structuredClone");
		vm.bind("__pbCssOM", &cssRules);
		scope (failure)
			vm.unbindHost("__pbCssOM");
		vm.execute(parse(cssOmGlue));
		vm.unbindHost("__pbCssOM");
		publish("CSSStyleSheet");
		begin = MonoTime.currTime;
		installLocalGrapheme(vm);
		graphemeUs = (MonoTime.currTime - begin).total!"usecs";
	}

	@property size_t pendingTasks() const nothrow @nogc
	{
		return timers is null ? 0 : timers.pendingCount;
	}

	void close()
	{
		if (vm is null)
			return;
		if (timers !is null)
			timers.close();
		timers = null;
		if (console !is null)
			console.close();
		console = null;
		vm = null;
	}
}
