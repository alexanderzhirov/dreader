/// One QuickJS runtime/context owned by a single render session. Native
/// handles have deterministic ownership; the D registry only roots native
/// host objects, explicit retained values and callbacks until close().
module pbengine.script.quickjs.realm;
import pbengine.script.quickjs.abi;
import pbengine.script.quickjs.owned;
import pbengine.script.quickjs.types;
import pbengine.script.quickjs.values;
import pbengine.script.quickjs.modules;
import pbengine.script.quickjs.text;
import core.memory : GC;
import core.exception : OutOfMemoryError;
import core.time : MonoTime, dur;
import std.conv : to;
import std.string : toStringz, fromStringz;
import std.algorithm.comparison : min;
import std.utf : UTFException;

alias NativeContext = Interpreter;

final class Interpreter {
	package JSContext* ctx;
	private JSRuntime* runtime;
	package ModuleRegistry modules;
	private ExecutionLimits limits;
	private MonoTime deadline;
	private bool active;
	private size_t nativeInstructions, nativeAllocation;
	private JSValue[] temporary;
	// Explicitly owned raw values are independent from the D GC. Registered
	// host instances use pointer identity and are retired with the Realm.
	private JsObject[void* ] hostObjects;
	private JSValue[] persistent;
	private size_t[JsObject] retained;
	private NativeFunction[] functions;
	private bool delegate() localTaskPump;
	private string origin, abortReason;
	private uint executedJobs;

	this(ExecutionLimits limits = ExecutionLimits.init)
	{
		this.limits = limits;
		modules = new ModuleRegistry(limits);
		auto maxMemory = limits.memoryLimit ? limits.memoryLimit
			: min(256 * 1024 * 1024, limits.allocationBytes);
		if (!maxMemory || !limits.stackLimit || !limits.deadlineSeconds)
			throw new JsError(ErrorKind.resourceLimit, Span.init, "invalid script limits");
		runtime = JS_NewRuntime();
		if (runtime is null)
			throw new JsError(ErrorKind.resourceLimit, Span.init,
					"cannot create local QuickJS runtime");
		scope (failure)
			close();
		JS_SetMemoryLimit(runtime, maxMemory);
		JS_SetMaxStackSize(runtime, limits.stackLimit);
		JS_SetCanBlock(runtime, 0);
		deadline = MonoTime.currTime + dur!"seconds"(limits.deadlineSeconds);
		JS_SetInterruptHandler(runtime, &interruptBridge, cast(void*) this);
		JS_SetModuleLoaderFunc2(runtime, null, &loadLocalModule,
				&checkImportAttributes, cast(void*) this);
		ctx = JS_NewContext(runtime);
		if (ctx is null)
			throw new JsError(ErrorKind.resourceLimit, Span.init,
					"cannot create local QuickJS context");
		// C holds a raw pointer to the D owner. Keep it traced until explicit
		// shutdown, even when callbacks are the only current native caller.
		GC.addRoot(cast(void*) this);
		active = true;
		JS_SetContextOpaque(ctx, cast(void*) this);
		evaluateStart("<platform>");
		// QuickJS has no Intl here; the local polyfills expose only the APIs
		// actually used by pinned libraries, without loading any host module.
		auto result = Owned(ctx, JS_Eval(ctx, import("pbengine/script/quickjs/numberformat.js").toStringz,
				import("pbengine/script/quickjs/numberformat.js").length,
				"<local-intl>", evalGlobal));
		requireRaw(result.value);
		auto legacy = Owned(ctx, JS_Eval(ctx, import("pbengine/script/quickjs/regexp-legacy.js").toStringz,
				import("pbengine/script/quickjs/regexp-legacy.js").length,
				"<local-regexp>", evalGlobal));
		requireRaw(legacy.value);
	}

	void close()
	{
		if (runtime is null)
			return;
		if (ctx !is null) {
			truncateTemporary(0);
			foreach (object, count; retained)
				foreach (i; 0 .. count)
					freeRaw(ctx, object.handle);
			retained = null;
			foreach_reverse (raw; persistent)
				freeRaw(ctx, raw);
			persistent = null;
			hostObjects = null;
			JS_SetContextOpaque(ctx, null);
			JS_FreeContext(ctx);
			ctx = null;
		}
		// Runtime owns its loaded modules and any remaining cyclic JS graph.
		JS_FreeRuntime(runtime);
		runtime = null;
		localTaskPump = null;
		functions = null;
		modules = null;
		if (active) {
			active = false;
			GC.removeRoot(cast(void*) this);
		}
	}

	private void checkOpen()
	{
		if (ctx is null)
			throw new JsError(ErrorKind.type, Span.init, "script realm closed");
	}

	package void requireRaw(JSValue raw)
	{
		if (isException(raw))
			throwException();
	}

	package void checkStatus(int status)
	{
		if (status < 0)
			throwException();
	}

	package noreturn throwException()
	{
		auto exception = Owned(ctx, JS_GetException(ctx));
		throw rejected(exception.value);
	}

	private JsError rejected(JSValue raw)
	{
		if (abortReason.length) {
			auto error = new JsError(ErrorKind.resourceLimit, Span.init, abortReason);
			error.sourceModule = origin;
			return error;
		}
		// Error conversion is finite and preserves ownership on nested errors.
		size_t len;
		auto message = JS_ToCStringLen2(ctx, &len, raw, 0);
		string detail = "QuickJS exception";
		if (message !is null) {
			scope (exit)
				JS_FreeCString(ctx, message);
			detail = message[0 .. min(len, cast(size_t) 4096)].idup;
		} else if (JS_HasException(ctx))
			freeRaw(ctx, JS_GetException(ctx));
		auto error = new JsError(MonoTime.currTime >= deadline
				? ErrorKind.resourceLimit : ErrorKind.type, Span.init, detail);
		error.sourceModule = origin;
		error.engineException = true;
		return error;
	}

	private void truncateTemporary(size_t mark) nothrow @nogc
	{
		foreach_reverse (raw; temporary[mark .. $])
			freeRaw(ctx, raw);
		temporary = temporary[0 .. mark];
	}
	// Borrowed handles only survive the immediate callback. If the native
	// timer or canvas needs one later it must explicitly retain that value.
	package Value fromBorrowed(JSValue raw)
	{
		requireRaw(raw);
		switch (normalizedTag(raw)) {
		case Tag.undefinedValue:
			return Value.undefinedValue;
		case Tag.nullValue:
			return Value.nullValue;
		case Tag.boolean:
			return Value.boolean(JS_ToBool(ctx, raw) > 0);
		case Tag.integer:
		case Tag.float64:
			double result;
			checkStatus(JS_ToFloat64(ctx, &result, raw));
			return Value.number(result);
		case Tag.stringValue:
		case Tag.stringRope:
			return readTextValue(this, raw);
		case Tag.object:
			if (auto known = pointer(raw) in hostObjects)
				return Value.object(*known);
			return Value.object(JS_IsFunction(ctx, raw)
					? cast(JsObject) new JsCallable(this, raw) : new JsObject(this, raw));
		case Tag.symbol:
			return Value.symbol(new JsObject(this, raw));
		default:
			throw new JsError(ErrorKind.unsupported, Span.init,
					"unsupported script host value type");
		}
	}

	private Value fromOwned(JSValue raw)
	{
		auto owner = Owned(ctx, raw);
		auto value = fromBorrowed(raw);
		if (value.kind == ValueKind.object || value.kind == ValueKind.symbol) {
			temporary ~= raw;
			owner.release();
		}
		return value;
	}

	package JSValue toRaw(Value value)
	{
		final switch (value.kind) {
		case ValueKind.undefined:
			return undefinedRaw;
		case ValueKind.nullValue:
			return immediate(Tag.nullValue);
		case ValueKind.boolean:
			return immediate(Tag.boolean, cast(uint) value.asBoolean);
		case ValueKind.number:
			return numberRaw(value.asNumber);
		case ValueKind.text:
			string source;
			if (value.hasUtf8) {
				source = value.asUtf8;
				if (source.length > limits.stringLength) { // count UTF-16 units only when needed
					size_t units;
					foreach (char c; source)
						if ((c & 0xc0) != 0x80)
							units += cast(ubyte) c >= 0xf0 ? 2 : 1;
					if (units > limits.stringLength)
						throw new JsError(ErrorKind.resourceLimit, Span.init, "script text limit");
				}
			} else {
				auto units = value.asText;
				if (units.length > limits.stringLength)
					throw new JsError(ErrorKind.resourceLimit, Span.init, "script text limit");
				try
					source = units.to!string;
				catch (UTFException)
					throw new JsError(ErrorKind.unsupported, Span.init,
							"unpaired UTF-16 surrogate at host boundary");
			}
			auto raw = JS_NewStringLen(ctx, source.length ? source.ptr : "", source.length);
			requireRaw(raw);
			return raw;
		case ValueKind.object:
		case ValueKind.symbol:
			auto object = value.rawObject;
			ensureObject(object);
			return dupRaw(object.handle);
		}
	}

	package void attachObject(JsObject object, JSValue prototype)
	{
		auto raw = Owned(ctx, JS_NewObjectProto(ctx, prototype));
		requireRaw(raw.value);
		registerObject(object, raw.value);
		raw.release();
	}

	private void registerObject(JsObject object, JSValue raw)
	{
		if (hostObjects.length >= limits.objectProperties * 8)
			throw new JsError(ErrorKind.resourceLimit, Span.init, "local host object limit");
		persistent ~= raw;
		scope (failure)
			persistent = persistent[0 .. $ - 1];
		hostObjects[pointer(raw)] = object;
		object.realm = this;
		object.handle = raw;
		object.registered = true;
	}

	package void ensureObject(JsObject object)
	{
		if (object is null)
			throw new JsError(ErrorKind.type, Span.init, "missing host object");
		if (object.realm is this)
			return;
		if (object.realm !is null)
			throw new JsError(ErrorKind.type, Span.init, "foreign script object");
		auto host = cast(NativeFunction) object;
		if (host is null || functions.length >= min(limits.bindings, cast(size_t) 32767))
			throw new JsError(ErrorKind.resourceLimit, Span.init, "local host callback limit");
		int id = cast(int) functions.length;
		auto raw = Owned(ctx, JS_NewCFunction2(ctx, cast(CFunction)&hostBridge, "", 0,
				host.constructible ? cfuncConstructorOrFuncMagic : cfuncGenericMagic, id));
		requireRaw(raw.value);
		functions ~= host;
		scope (failure)
			functions = functions[0 .. $ - 1];
		registerObject(object, raw.value);
		raw.release();
	}

	void retain(Value value)
	{
		if (value.kind != ValueKind.object && value.kind != ValueKind.symbol)
			return;
		auto object = value.rawObject;
		ensureObject(object);
		if (!object.registered) {
			++retained[object];
			dupRaw(object.handle);
		}
	}

	void release(Value value)
	{
		if (value.kind != ValueKind.object && value.kind != ValueKind.symbol)
			return;
		auto object = value.rawObject;
		if (auto count = object in retained) {
			freeRaw(ctx, object.handle);
			if (--*count == 0)
				retained.remove(object);
		}
	}

	private void evaluateStart(string name)
	{
		checkOpen();
		truncateTemporary(0);
		origin = name;
		deadline = MonoTime.currTime + dur!"seconds"(limits.deadlineSeconds);
		nativeInstructions = 0;
		nativeAllocation = 0;
		executedJobs = 0;
		abortReason = null;
	}

	void registerModule(string name, string source)
	{
		checkOpen();
		modules.register(name, source);
	}

	Value executeModule(string name)
	{
		evaluateStart(name);
		if (!modules.lookup(name).length)
			throw new JsError(ErrorKind.reference, Span.init, "module is not registered");
		auto result = fromOwned(JS_LoadModule(ctx, "", name.toStringz));
		runJobs();
		return settled(result);
	}

	Value execute(Program program)
	{
		evaluateStart("<script>");
		if (!program.source.length)
			throw new JsError(ErrorKind.type, Span.init, "empty script program");
		auto result = fromOwned(JS_Eval(ctx, program.source.toStringz,
				program.source.length, "<script>", evalGlobal));
		runJobs();
		return result;
	}

	Value settled(Value value)
	{
		if (value.kind != ValueKind.object)
			return value;
		auto raw = value.rawObject.handle;
		auto state = JS_PromiseState(ctx, raw);
		if (state < 0)
			return value;
		if (state == 0)
			throw new JsError(ErrorKind.unsupported, Span.init,
					"Promise remains pending after bounded local jobs and tasks");
		if (state == 2) {
			auto reason = Owned(ctx, JS_PromiseResult(ctx, raw));
			throw rejected(reason.value);
		}
		return fromOwned(JS_PromiseResult(ctx, raw));
	}

	Value call(Value callee, Value receiver, Value[] args, Span span = Span.init)
	{
		if (args.length > limits.arguments)
			throw new JsError(ErrorKind.resourceLimit, span, "local call argument limit");
		auto fn = Owned(ctx, toRaw(callee));
		auto self = Owned(ctx, toRaw(receiver));
		auto raw = new JSValue[args.length];
		size_t converted;
		scope (exit)
			foreach (arg; raw[0 .. converted])
				freeRaw(ctx, arg);
		foreach (i, value; args) {
			raw[i] = toRaw(value);
			++converted;
		}
		return fromOwned(JS_Call(ctx, fn.value, self.value, cast(int) raw.length, raw.ptr));
	}

	Value get(Value base, wstring key, Span span = Span.init)
	{
		auto raw = Owned(ctx, toRaw(base));
		return fromOwned(JS_GetPropertyStr(ctx, raw.value, key.to!string.toStringz));
	}

	void set(Value base, wstring key, Value value, Span span = Span.init)
	{
		auto raw = Owned(ctx, toRaw(base));
		checkStatus(JS_SetPropertyStr(ctx, raw.value, key.to!string.toStringz, toRaw(value)));
	}

	Value newObject(JsObject prototype)
	{
		return fromOwned(JS_NewObjectProto(ctx, prototype.handle));
	}

	Value newArray(Value[] items)
	{
		if (items.length > limits.arrayLength)
			throw new JsError(ErrorKind.resourceLimit, Span.init, "local script array limit");
		auto result = Owned(ctx, JS_NewArray(ctx));
		requireRaw(result.value);
		foreach (i, value; items)
			checkStatus(JS_SetPropertyUint32(ctx, result.value, cast(uint) i, toRaw(value)));
		return fromOwned(result.release());
	}

	Value[] iterate(Value value, Span span = Span.init)
	{
		// Use actual JS iterator semantics including custom iterables, but
		// cap the materialized result before native raster work begins.
		auto ctor = intrinsic("Array"), method = get(ctor, "from"w);
		auto result = call(method, ctor, [value]);
		auto length = get(result, "length"w).asNumber;
		if (length < 0 || length > limits.arrayLength)
			throw new JsError(ErrorKind.resourceLimit, span, "local script iterable limit");
		auto items = new Value[cast(size_t) length];
		foreach (i, ref item; items)
			item = fromOwned(JS_GetPropertyUint32(ctx, result.rawObject.handle, cast(uint) i));
		return items;
	}

	Value intrinsic(string name)
	{
		auto global = Owned(ctx, JS_GetGlobalObject(ctx));
		requireRaw(global.value);
		if (name == "globalThis")
			return fromOwned(global.release());
		return fromOwned(JS_GetPropertyStr(ctx, global.value, name.toStringz));
	}

	JsObject prototypeFor(ValueKind kind)
	{
		// The common renderer adapter creates only ordinary local objects.
		if (kind != ValueKind.object)
			throw new JsError(ErrorKind.unsupported, Span.init, "unsupported host prototype");
		return get(intrinsic("Object"), "prototype"w).asObject;
	}

	double number(Value value, Span span = Span.init)
	{
		if (value.kind == ValueKind.number)
			return value.asNumber;
		auto raw = Owned(ctx, toRaw(value));
		double result;
		checkStatus(JS_ToFloat64(ctx, &result, raw.value));
		return result;
	}

	wstring text(Value value, Span span = Span.init)
	{
		if (value.kind == ValueKind.text)
			return value.asText;
		auto raw = Owned(ctx, toRaw(value));
		return readText(this, raw.value);
	}

	void bind(string name, Value value)
	{
		auto global = Owned(ctx, JS_GetGlobalObject(ctx));
		requireRaw(global.value);
		auto next = Owned(ctx, toRaw(value));
		auto prior = Owned(ctx, JS_GetPropertyStr(ctx, global.value, name.toStringz));
		requireRaw(prior.value);
		if (JS_StrictEq(ctx, prior.value, next.value))
			return;
		checkStatus(JS_DefinePropertyValueStr(ctx, global.value, name.toStringz,
				next.release(), propConfigurable | propWritable | propThrow));
	}

	void bind(string name, Value delegate(Value[]) callback)
	{
		bind(name, Value.nativeFunction(callback));
	}

	void unbindHost(string name)
	{
		auto global = Owned(ctx, JS_GetGlobalObject(ctx));
		requireRaw(global.value);
		auto atom = JS_NewAtom(ctx, name.toStringz);
		if (!atom)
			throwException();
		scope (exit)
			JS_FreeAtom(ctx, atom);
		checkStatus(JS_DeleteProperty(ctx, global.value, atom, propThrow));
	}

	@property size_t stringLimit() const
	{
		return limits.stringLength;
	}

	@property size_t arrayLimit() const
	{
		return limits.arrayLength;
	}

	void tick(Span span = Span.init, size_t count = 1)
	{
		if (count > limits.instructions - nativeInstructions || MonoTime.currTime >= deadline)
			throw new JsError(ErrorKind.resourceLimit, span,
					"local host operation/deadline limit");
		nativeInstructions += count;
	}

	void allocate(Span span, size_t bytes)
	{
		if (bytes > limits.allocationBytes - nativeAllocation)
			throw new JsError(ErrorKind.resourceLimit, span, "local host allocation limit");
		nativeAllocation += bytes;
	}

	void setLocalTaskPump(bool delegate() callback)
	{
		localTaskPump = callback;
	}

	void enqueue(Value callback)
	{
		auto raw = Owned(ctx, toRaw(callback));
		auto argument = raw.value;
		checkStatus(JS_EnqueueJob(ctx, &microtaskBridge, 1, &argument));
	}

	private void requireUnaborted()
	{
		if (abortReason.length)
			throw new JsError(ErrorKind.resourceLimit, Span.init, abortReason);
	}

	void runJobs()
	{
		requireUnaborted();
		for (;;) {
			while (JS_IsJobPending(runtime)) {
				if (executedJobs >= limits.maxJobs || MonoTime.currTime >= deadline)
					throw new JsError(ErrorKind.resourceLimit, Span.init,
							"local pending job limit");
				JSContext* owner;
				if (JS_ExecutePendingJob(runtime, &owner) < 0)
					throwException();
				requireUnaborted();
				++executedJobs;
			}
			if (localTaskPump is null || !localTaskPump())
				break;
			requireUnaborted();
		}
	}

	@property uint lastJobsExecuted() const nothrow
	{
		return executedJobs;
	}

	/// True while QuickJS still holds pending promise jobs.
	@property bool hasPendingJobs() const nothrow
	{
		return runtime !is null && JS_IsJobPending(cast(JSRuntime*) runtime) != 0;
	}

	string failedModule() const
	{
		return origin;
	}

	private static extern (C) int interruptBridge(JSRuntime*, void* opaque) nothrow @nogc
	{
		auto vm = cast(Interpreter) opaque;
		return vm.abortReason.length || MonoTime.currTime >= vm.deadline ? 1 : 0;
	}

	private static extern (C) JSValue microtaskBridge(JSContext* context, int argc, JSValue* args) nothrow @nogc
	{
		if (argc != 1)
			return JS_ThrowTypeError(context, "invalid local microtask");
		return JS_Call(context, args[0], undefinedRaw, 0, null);
	}

	private static extern (C) JSValue hostBridge(JSContext* context,
			JSValue receiver, int argc, JSValue* args, int magic) nothrow
	{
		auto vm = cast(Interpreter) JS_GetContextOpaque(context);
		if (vm is null || argc < 0 || cast(size_t) argc > vm.limits.arguments
				|| magic < 0 || cast(size_t) magic >= vm.functions.length)
			return JS_ThrowTypeError(context, "invalid local host call");
		auto mark = vm.temporary.length;
		scope (exit)
			vm.truncateTemporary(mark);
		try {
			vm.tick();
			auto values = new Value[argc];
			foreach (i, ref value; values)
				value = vm.fromBorrowed(args[i]);
			auto result = vm.functions[magic].callback(vm, vm.fromBorrowed(receiver), values);
			// Return an independent owned reference before clearing temporaries.
			return vm.toRaw(result);
		} catch (JsError error) {
			const length = cast(int) min(error.msg.length, cast(size_t) 1024);
			const message = error.msg.ptr;
			final switch (error.kind) {
			case ErrorKind.resourceLimit:
				// Host work/allocation budgets are fatal task failures, not
				// catchable JS type errors. Abort even if the library catches
				// the immediate exception and tries to return partial output.
				vm.abortReason = error.msg;
				return JS_ThrowRangeError(context, "%.*s", length, message);
			case ErrorKind.range:
				return JS_ThrowRangeError(context, "%.*s", length, message);
			case ErrorKind.syntax:
				return JS_ThrowSyntaxError(context, "%.*s", length, message);
			case ErrorKind.reference:
				return JS_ThrowReferenceError(context,
						"%.*s", length, message);
			case ErrorKind.type:
			case ErrorKind.uri:
			case ErrorKind.unsupported:
				return JS_ThrowTypeError(context, "%.*s", length, message);
			}
		} catch (OutOfMemoryError) {
			vm.abortReason = "local D host allocation limit";
			return JS_ThrowOutOfMemory(context);
		} catch (Throwable error) {
			return JS_ThrowTypeError(context, "%.*s",
					cast(int) min(error.msg.length, cast(size_t) 1024), error.msg.ptr);
		}
	}
}
