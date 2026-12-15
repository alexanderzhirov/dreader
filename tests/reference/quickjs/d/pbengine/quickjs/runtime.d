/// One-context callback registry and local ES-module loader (no host I/O).
module pbengine.quickjs.runtime;

import pbengine.quickjs.abi;
import pbengine.quickjs.kinds : JsHostCall, JsHostRelease;
import pbengine.quickjs.values : exceptionValue, isException, isString,
	isUndefined, valuePointer, ValueHandle, undefinedValue;
import std.algorithm.comparison : min;

package(pbengine):
nothrow:

alias InterruptCallback = int function(void*) @nogc nothrow;
alias ModuleLookup = int function(void*, const(char)*, const(char)**, size_t*) @nogc nothrow;

private enum hostSlots = 8;
private enum hostArgs = 16;
private enum size_t hostByteLimit = 8 * 1024 * 1024;

private struct HostEntry {
	void* opaque;
	JsHostCall call;
	JsHostRelease release;
}

// Embedded in the address-stable malloc-owned D VM State. There is no second
// heap allocation for a separate C callback registry.
struct RuntimeCallbacks {
	private void* opaque;
	private InterruptCallback interrupt;
	private ModuleLookup lookup;
	private HostEntry[hostSlots] hosts;
	private size_t hostCount;
}

@nogc private extern (C) int interruptBridge(JSRuntime*, void* opaque)
{
	auto state = cast(RuntimeCallbacks*) opaque;
	return state.interrupt !is null ? state.interrupt(state.opaque) : 0;
}

// Reject even genuinely supported JSON imports: only the local source
// module registry is exposed. No path/URL/native-extension loader.
@nogc private extern (C) int referenceImportAttributes(JSContext* ctx, void*, JSValue attributes)
{
	if (isUndefined(attributes))
		return 0;
	JSPropertyEnum* properties;
	uint length;
	if (JS_GetOwnPropertyNames(ctx, &properties, &length, attributes, gpnStringAndSymbol) < 0)
		return -1;
	scope (exit)
		JS_FreePropertyEnum(ctx, properties, length);
	if (!length)
		return 0;
	JS_ThrowTypeError(ctx, "Import attributes are not supported by the local module registry");
	return -1;
}

@nogc private extern (C) JSModuleDef* moduleBridge(JSContext* ctx,
		const(char)* name, void* opaque, JSValue attributes)
{
	auto state = cast(RuntimeCallbacks*) opaque;
	if (referenceImportAttributes(ctx, opaque, attributes) < 0)
		return null;
	const(char)* source;
	size_t length;
	if (state.lookup is null || !state.lookup(state.opaque, name, &source, &length)) {
		JS_ThrowReferenceError(ctx, "Module is not registered in the local in-memory registry");
		return null;
	}
	auto compiled = ValueHandle(ctx, JS_Eval(ctx, source, length, name,
			evalModule | evalCompileOnly));
	if (compiled.failed)
		return null;
	// The module table retains the module itself, so releasing the compiled
	// JSValue on return is exactly the ownership contract of QuickJS.
	return cast(JSModuleDef*) valuePointer(compiled.value);
}

@nogc JSRuntime* createRuntime(ref RuntimeCallbacks callbacks, size_t memoryLimit,
		size_t stackLimit, void* opaque, InterruptCallback interrupt, ModuleLookup lookup)
{
	callbacks.opaque = opaque;
	callbacks.interrupt = interrupt;
	callbacks.lookup = lookup;
	auto rt = JS_NewRuntime();
	if (rt is null)
		return null;
	JS_SetMemoryLimit(rt, memoryLimit);
	JS_SetMaxStackSize(rt, stackLimit);
	JS_SetCanBlock(rt, 0);
	JS_SetInterruptHandler(rt, &interruptBridge, &callbacks);
	JS_SetModuleLoaderFunc2(rt, null, &moduleBridge, &referenceImportAttributes, &callbacks);
	return rt;
}

@nogc JSContext* createContext(JSRuntime* rt, ref RuntimeCallbacks callbacks)
{
	auto ctx = JS_NewContext(rt);
	if (ctx !is null)
		JS_SetContextOpaque(ctx, &callbacks);
	return ctx;
}

@nogc void destroyRuntime(JSRuntime* rt, ref RuntimeCallbacks callbacks)
{
	if (rt !is null)
		JS_FreeRuntime(rt);
	// Callback state/registry outlive the context and runtime, as before.
	foreach (ref entry; callbacks.hosts[0 .. callbacks.hostCount])
		if (entry.release !is null)
			entry.release(entry.opaque);
	callbacks = RuntimeCallbacks.init;
}

private extern (C) JSValue hostBridge(JSContext* ctx, JSValue, int argc, JSValue* argv, int magic)
{
	// One context per VM; read its own opaque pointer without querying the
	// runtime and then its opaque pointer on every DOM/Canvas call.
	auto callbacks = cast(RuntimeCallbacks*) JS_GetContextOpaque(ctx);
	if (callbacks is null || argc < 0 || argc > hostArgs || magic < 0
			|| cast(size_t) magic >= callbacks.hostCount)
		return JS_ThrowTypeError(ctx, "Invalid native host invocation");

	const(char)*[hostArgs] args;
	size_t[hostArgs] sizes;
	size_t converted;
	size_t total;
	scope (exit)
		foreach (p; args[0 .. converted])
			JS_FreeCString(ctx, p);

	foreach (i, arg; argv[0 .. cast(size_t) argc]) {
		if (!isString(arg))
			return JS_ThrowTypeError(ctx, "Native host arguments must be strings");
		args[i] = JS_ToCStringLen2(ctx, &sizes[i], arg, 0);
		if (args[i] is null)
			return exceptionValue;
		++converted;
		if (sizes[i] > hostByteLimit - total)
			return JS_ThrowRangeError(ctx, "Native host input exceeds byte limit");
		total += sizes[i];
	}

	const(char)* output;
	size_t length;
	auto entry = &callbacks.hosts[magic];
	const ok = entry.call(entry.opaque, cast(size_t) argc, args.ptr,
			sizes.ptr, &output, &length);
	if (ok && length <= hostByteLimit && (output !is null || !length))
		return JS_NewStringLen(ctx, output !is null ? output : "", length);
	return JS_ThrowTypeError(ctx, "%.*s", output !is null ? cast(int) min(length,
			512) : 32, output !is null ? output : "Native host operation failed");
}

@nogc bool installHost(JSContext* ctx, ref RuntimeCallbacks callbacks,
		const(char)* name, void* opaque, JsHostCall call, JsHostRelease release)
{
	if (call is null || name is null || !name[0] || callbacks.hostCount >= callbacks.hosts.length)
		return false;
	auto global = ValueHandle(ctx, JS_GetGlobalObject(ctx));
	const id = cast(int) callbacks.hostCount;
	// QuickJS's JS_NewCFunctionMagic inline uses this same callback union
	// reinterpretation and passes the generic_magic discriminator.
	const callable = JS_NewCFunction2(ctx, cast(CFunction)&hostBridge, name,
			0, cfuncGenericMagic, id);
	if (isException(callable))
		return false;
	// JS_DefinePropertyValueStr takes ownership even on failure.
	if (JS_DefinePropertyValueStr(ctx, global.value, name, callable, propConfigurable) <= 0)
		return false;
	callbacks.hosts[callbacks.hostCount++] = HostEntry(opaque, call, release);
	return true;
}

@nogc JSValue captureDispatcher(JSContext* ctx, const(char)* name)
{
	auto global = ValueHandle(ctx, JS_GetGlobalObject(ctx));
	auto callable = ValueHandle(ctx, JS_GetPropertyStr(ctx, global.value, name));
	if (!JS_IsFunction(ctx, callable.value)) {
		if (!callable.failed)
			JS_ThrowTypeError(ctx, "Local task dispatcher must be a function");
		return exceptionValue;
	}
	const atom = JS_NewAtom(ctx, name);
	if (!atom)
		return exceptionValue;
	scope (exit)
		JS_FreeAtom(ctx, atom);
	if (JS_DeleteProperty(ctx, global.value, atom, propThrow) <= 0)
		return exceptionValue;
	return callable.release();
}
