/// Realm-local immutable ES-module registry. The C loader can only return
/// names already registered by the host, with no filesystem resolver.
module pbengine.script.quickjs.modules;
import pbengine.script.quickjs.abi;
import pbengine.script.quickjs.owned;
import pbengine.script.quickjs.types;
import pbengine.script.quickjs.realm : Interpreter;
import pbengine.script.quickjs.bytecode_cache : loadCompiledModule, storeCompiledModule;
import std.string : fromStringz, toStringz, indexOf;
import std.algorithm : canFind;
import std.array : split;

package(pbengine.script.quickjs):
final class ModuleRegistry {
	private string[string] sources;
	private size_t bytes;
	private ExecutionLimits limits;
	this(ExecutionLimits limits)
	{
		this.limits = limits;
	}

	void register(string name, string source)
	{
		if (!validName(name) || !source.length || name in sources)
			throw new JsError(ErrorKind.type, Span.init,
					"invalid or duplicate local script module");
		if (sources.length >= limits.maxModules || source.length > limits.maxModuleBytes - bytes)
			throw new JsError(ErrorKind.resourceLimit, Span.init, "local module registry limit");
		sources[name] = source;
		bytes += source.length;
	}

	string lookup(string name)
	{
		auto found = name in sources;
		return found is null ? null : *found;
	}

	private static bool validName(string name)
	{
		if (!name.length || name.length > 1024)
			return false;
		foreach (char ch; name)
			if (!(ch >= 'a' && ch <= 'z' || ch >= 'A' && ch <= 'Z' || ch >= '0'
					&& ch <= '9' || ch == '_' || ch == '-' || ch == '.' || ch == '@' || ch == '/'))
				return false;
		foreach (part; name.split('/'))
			if (!part.length || part == "." || part == "..")
				return false;
		return true;
	}
}

extern (C) int checkImportAttributes(JSContext* ctx, void*, JSValue attributes) nothrow @nogc
{
	if (rawTag(attributes) == Tag.undefinedValue)
		return 0;
	JSPropertyEnum* properties;
	uint count;
	if (JS_GetOwnPropertyNames(ctx, &properties, &count, attributes, gpnStringAndSymbol) < 0)
		return -1;
	scope (exit)
		JS_FreePropertyEnum(ctx, properties, count);
	if (!count)
		return 0;
	JS_ThrowTypeError(ctx, "Local script import attributes are not supported");
	return -1;
}

extern (C) JSModuleDef* loadLocalModule(JSContext* ctx, const(char)* filename,
		void* opaque, JSValue attributes) nothrow
{
	// The public module loader callback is a C ABI boundary. No D throwable
	// may propagate through it; allocated source buffers are GC-traced.
	try {
		if (checkImportAttributes(ctx, opaque, attributes) < 0)
			return null;
		auto vm = cast(Interpreter) opaque;
		auto name = filename.fromStringz.idup;
		auto source = vm.modules.lookup(name);
		if (!source.length) {
			JS_ThrowReferenceError(ctx, "Module is not in the local in-memory registry");
			return null;
		}
		// A previously compiled copy of exactly this module skips parsing.
		JSValue cached;
		if (loadCompiledModule(ctx, name, source, cached)) {
			auto restored = Owned(ctx, cached);
			return cast(JSModuleDef*) pointer(restored.value);
		}
		auto compiled = Owned(ctx, JS_Eval(ctx, source.toStringz,
				source.length, filename, evalModule | evalCompileOnly));
		if (isException(compiled.value))
			return null;
		storeCompiledModule(ctx, name, source, compiled.value);
		// Module table retains it; the temporary compiled reference is free.
		return cast(JSModuleDef*) pointer(compiled.value);
	} catch (Throwable failure) {
		JS_ThrowTypeError(ctx, "Local module registry failure");
		return null;
	}
}
