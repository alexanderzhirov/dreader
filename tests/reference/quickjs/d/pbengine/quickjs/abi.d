/*
 * Narrow C ABI of the vendored QuickJS 2026-06-04 (quickjs.h, MIT).
 * No libc/OS bindings of QuickJS are included. This representation never
 * escapes the reader's JS adapter. Validate against the C header on each
 * target; changing the pinned version requires rerunning the ABI probe.
 */
module pbengine.quickjs.abi;

static assert((void*).sizeof == 4 || (void*).sizeof == 8);

package(pbengine):
extern (C) struct JSRuntime;
extern (C) struct JSContext;
extern (C) struct JSModuleDef;
extern (C) struct JSPropertyEnum;
alias JSAtom = uint;

// Match the C calling convention as well as the size/layout. In particular,
// NaN boxing is a scalar uint64_t on ARM32, not an eight-byte struct return.
static if ((void*).sizeof == 4) {
	alias JSValue = ulong;
	static assert(JSValue.sizeof == 8);
} else {
	extern (C) union JSValueUnion {
		ulong bits;
		double float64;
		void* pointer;
		long shortBigInt;
	}

	extern (C) struct JSValue {
		JSValueUnion payload;
		long tag;
	}

	static assert(JSValue.sizeof == 16);
	static assert(JSValue.alignof == 8);
	static assert(JSValue.tag.offsetof == 8);
}

enum Tag : int {
	first = -9,
	bigInt = -9,
	symbol = -8,
	stringValue = -7,
	stringRope = -6,
	moduleValue = -3,
	functionBytecode = -2,
	object = -1,
	integer = 0,
	boolean = 1,
	nullValue = 2,
	undefinedValue = 3,
	exception = 6,
	shortBigInt = 7,
	float64 = 8
}

enum int propConfigurable = 1;
enum int propThrow = 1 << 14;
enum int evalGlobal = 0;
enum int evalModule = 1;
enum int evalCompileOnly = 1 << 5;
enum int gpnStringAndSymbol = 3;
enum int cfuncGenericMagic = 1;

// JSValueConst is JSValue (by value), even on 64-bit hosts.
extern (C) @nogc nothrow {
	alias InterruptHandler = int function(JSRuntime*, void*);
	alias ModuleNormalizer = char* function(JSContext*, const(char)*, const(char)*, void*);
	alias ModuleLoader = JSModuleDef* function(JSContext*, const(char)*, void*, JSValue);
	alias ImportAttributes = int function(JSContext*, void*, JSValue);
	alias CFunction = JSValue function(JSContext*, JSValue, int, JSValue*);
	alias MagicFunction = JSValue function(JSContext*, JSValue, int, JSValue*, int);

	JSRuntime* JS_NewRuntime();
	void JS_FreeRuntime(JSRuntime*);
	void JS_SetMemoryLimit(JSRuntime*, size_t);
	void JS_SetMaxStackSize(JSRuntime*, size_t);
	void JS_SetCanBlock(JSRuntime*, int);
	void JS_SetInterruptHandler(JSRuntime*, InterruptHandler, void*);
	void JS_SetModuleLoaderFunc2(JSRuntime*, ModuleNormalizer, ModuleLoader,
			ImportAttributes, void*);

	JSContext* JS_NewContext(JSRuntime*);
	void JS_FreeContext(JSContext*);
	void* JS_GetContextOpaque(JSContext*);
	void JS_SetContextOpaque(JSContext*, void*);

	JSValue JS_Eval(JSContext*, const(char)*, size_t, const(char)*, int);
	JSValue JS_LoadModule(JSContext*, const(char)*, const(char)*);
	int JS_IsJobPending(JSRuntime*);
	int JS_ExecutePendingJob(JSRuntime*, JSContext**);

	// The public header supplies an inline decrement; only the slow
	// destruction path is an exported function.
	void __JS_FreeValue(JSContext*, JSValue);
	JSValue JS_GetGlobalObject(JSContext*);
	JSValue JS_NewCFunction2(JSContext*, CFunction, const(char)*, int, int, int);
	int JS_DefinePropertyValueStr(JSContext*, JSValue, const(char)*, JSValue, int);
	JSValue JS_GetPropertyStr(JSContext*, JSValue, const(char)*);
	int JS_GetOwnPropertyNames(JSContext*, JSPropertyEnum**, uint*, JSValue, int);
	void JS_FreePropertyEnum(JSContext*, JSPropertyEnum*, uint);
	int JS_IsFunction(JSContext*, JSValue);
	JSAtom JS_NewAtom(JSContext*, const(char)*);
	void JS_FreeAtom(JSContext*, JSAtom);
	int JS_DeleteProperty(JSContext*, JSValue, JSAtom, int);
	JSValue JS_Call(JSContext*, JSValue, JSValue, int, JSValue*);
	// The C enum uses the same int-sized ABI and -1 denotes a non-Promise.
	int JS_PromiseState(JSContext*, JSValue);
	JSValue JS_PromiseResult(JSContext*, JSValue);

	JSValue JS_NewStringLen(JSContext*, const(char)*, size_t);
	const(char)* JS_ToCStringLen2(JSContext*, size_t*, JSValue, int);
	void JS_FreeCString(JSContext*, const(char)*);
	int JS_HasException(JSContext*);
	JSValue JS_GetException(JSContext*);
	JSValue JS_ThrowTypeError(JSContext*, const(char)*, ...);
	JSValue JS_ThrowReferenceError(JSContext*, const(char)*, ...);
	JSValue JS_ThrowRangeError(JSContext*, const(char)*, ...);
}
