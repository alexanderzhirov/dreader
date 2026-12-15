/// QuickJS script realm facade. DOM, Canvas and render sessions import only
/// this package; the QuickJS ABI stays inside `pbengine.script.quickjs`.
module pbengine.script;

public import pbengine.script.quickjs.realm : Interpreter, NativeContext;
public import pbengine.script.quickjs.values : Value, ValueKind, JsObject, JsCallable,
	NativeFunction, PropertyDescriptor, NativeMethod, NativeStaticMethod, JsThrown, truthy;
public import pbengine.script.quickjs.types;

enum scriptEngine = "quickjs";
void closeScriptRealm(Interpreter vm)
{
	if (vm !is null)
		vm.close();
}

void retainScriptValue(Interpreter vm, Value value)
{
	vm.retain(value);
}

void releaseScriptValue(Interpreter vm, Value value)
{
	vm.release(value);
}

bool sameScriptObject(Value a, Value b)
{
	return a.asObject.same(b.asObject);
}

void queueScriptMicrotask(Interpreter vm, Value callback)
{
	vm.enqueue(callback);
}
/// Compiled pack modules are cached as QuickJS bytecode under `path`;
/// bytecode shipped with a pack is looked up read-only after it.
public import pbengine.script.quickjs.bytecode_cache : useBytecodeDirectory,
	useBundledBytecode, precompileModules, ModuleCacheStats, moduleCacheStats;

/// UTF-8 text of a script string (throws `UTFException` for an unpaired
/// surrogate) and a script string from UTF-8, without UTF-16 round trips.
string scriptUtf8(Value value)
{
	return value.asUtf8;
}

Value scriptText(string utf8)
{
	return Value.utf8(utf8);
}

/// Stable names for rendering-library embedding code.
alias ScriptRealm = Interpreter;
alias ScriptProgram = Program;
alias ScriptLimits = ExecutionLimits;
alias ScriptValue = Value;
alias ScriptFailure = JsError;

/// Validate the renderer-facing surface of the realm. Deliberately test
/// expressions rather than inheriting an OO VM base class: the QuickJS ABI
/// stays hidden.
template isScriptRealm(R) {
	enum bool isScriptRealm = __traits(compiles, {
			R realm;
			Value value;
			realm.registerModule("module.js", "export const n=1;");
			value = realm.executeModule("module.js");
			value = realm.get(value, "n"w);
			realm.bind("n", value);
			value = realm.execute(parse("n+1"));
			realm.unbindHost("n");
			value = realm.call(value, Value.undefinedValue, []);
			value = realm.newArray([value]);
			auto object = realm.prototypeFor(ValueKind.object);
			value = realm.newObject(object);
			auto n = realm.number(value);
			auto t = realm.text(value);
			closeScriptRealm(realm);
		});
}

static assert(isScriptRealm!ScriptRealm, "incomplete renderer scripting backend");

/// Subdirectory holding compiled pack modules, both in a worker's result
/// cache and, read-only, next to a shipped pack.
enum bytecodeSubdirectory = "qjs-bytecode";

/// A render worker keeps compiled pack modules in `qjs-bytecode` inside its
/// own result cache directory. With `packPath`, the `qjs-bytecode` directory
/// shipped next to that pack serves modules the cache does not hold yet.
/// True when this engine uses either.
bool useBytecodeCacheIn(const(char)* cacheDirectory, const(char)* packPath = null) nothrow
{
	import core.stdc.string : strlen;

	char[4096] path;
	enum suffix = "/" ~ bytecodeSubdirectory;
	// `base/qjs-bytecode` in `path`, or null when it does not fit.
	const(char)[] under(const(char)[] base)
	{
		if (base.length + suffix.length >= path.length)
			return null;
		path[0 .. base.length] = base[];
		path[base.length .. base.length + suffix.length] = suffix[];
		return path[0 .. base.length + suffix.length];
	}

	bool cached, shipped;
	if (cacheDirectory !is null) {
		const dir = under(cacheDirectory[0 .. strlen(cacheDirectory)]);
		cached = dir.length && useBytecodeDirectory(dir);
	}
	if (packPath !is null) {
		auto pack = packPath[0 .. strlen(packPath)];
		size_t slash = pack.length;
		while (slash && pack[slash - 1] != '/')
			--slash;
		const dir = slash > 1 ? under(pack[0 .. slash - 1]) : null;
		shipped = dir.length && useBundledBytecode(dir);
	}
	return cached || shipped;
}
