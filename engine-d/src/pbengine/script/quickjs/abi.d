/// Pinned QuickJS 2026-06-04 public ABI, with the scalar ARM32 NaN-box
/// representation and 64-bit host struct return. The engine is unchanged.
module pbengine.script.quickjs.abi;
package(pbengine.script.quickjs):
extern (C) struct JSRuntime;
extern (C) struct JSContext;
extern (C) struct JSModuleDef;
extern (C) struct JSPropertyEnum;
alias JSAtom = uint;
static if ((void*).sizeof == 4) {
	alias JSValue = ulong;
	static assert(JSValue.sizeof == 8);
} else {
	extern (C) union JSValueUnion {
		ulong bits;
		double number;
		void* pointer;
	}

	extern (C) struct JSValue {
		JSValueUnion payload;
		long tag;
	}

	static assert(JSValue.sizeof == 16 && JSValue.alignof == 8 && JSValue.tag.offsetof == 8);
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

enum int propConfigurable = 1, propWritable = 2, propEnumerable = 4, propThrow = 1 << 14;
enum int evalGlobal = 0, evalModule = 1, evalCompileOnly = 1 << 5;
enum int writeObjBytecode = 1, readObjBytecode = 1;
enum int gpnStringAndSymbol = 3, cfuncGenericMagic = 1, cfuncConstructorOrFuncMagic = 5;
extern (C) alias ModuleLoader = JSModuleDef* function(JSContext*, const(char)*, void*, JSValue) nothrow;
extern (C) @nogc nothrow {
	alias InterruptHandler = int function(JSRuntime*, void*);
	alias ModuleNormalizer = char* function(JSContext*, const(char)*, const(char)*, void*);
	alias ImportAttributes = int function(JSContext*, void*, JSValue);
	alias CFunction = JSValue function(JSContext*, JSValue, int, JSValue*);
	alias JobFunction = JSValue function(JSContext*, int, JSValue*);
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
	int JS_EnqueueJob(JSContext*, JobFunction, int, JSValue*);
	void __JS_FreeValue(JSContext*, JSValue);
	JSValue JS_GetGlobalObject(JSContext*);
	JSValue JS_NewCFunction2(JSContext*, CFunction, const(char)*, int, int, int);
	JSValue JS_NewObjectProto(JSContext*, JSValue);
	JSValue JS_NewArray(JSContext*);
	int JS_SetPrototype(JSContext*, JSValue, JSValue);
	int JS_DefinePropertyValueStr(JSContext*, JSValue, const(char)*, JSValue, int);
	int JS_DefinePropertyGetSet(JSContext*, JSValue, JSAtom, JSValue, JSValue, int);
	JSValue JS_GetPropertyStr(JSContext*, JSValue, const(char)*);
	JSValue JS_GetPropertyUint32(JSContext*, JSValue, uint);
	int JS_SetPropertyStr(JSContext*, JSValue, const(char)*, JSValue);
	int JS_SetPropertyUint32(JSContext*, JSValue, uint, JSValue);
	int JS_GetOwnPropertyNames(JSContext*, JSPropertyEnum**, uint*, JSValue, int);
	void JS_FreePropertyEnum(JSContext*, JSPropertyEnum*, uint);
	int JS_IsFunction(JSContext*, JSValue);
	JSAtom JS_NewAtom(JSContext*, const(char)*);
	void JS_FreeAtom(JSContext*, JSAtom);
	int JS_DeleteProperty(JSContext*, JSValue, JSAtom, int);
	JSValue JS_Call(JSContext*, JSValue, JSValue, int, JSValue*);
	int JS_PromiseState(JSContext*, JSValue);
	JSValue JS_PromiseResult(JSContext*, JSValue);
	JSValue JS_NewStringLen(JSContext*, const(char)*, size_t);
	const(char)* JS_ToCStringLen2(JSContext*, size_t*, JSValue, int);
	void JS_FreeCString(JSContext*, const(char)*);
	int JS_ToBool(JSContext*, JSValue);
	int JS_ToFloat64(JSContext*, double*, JSValue);
	int JS_StrictEq(JSContext*, JSValue, JSValue);
	int JS_HasException(JSContext*);
	JSValue JS_GetException(JSContext*);
	JSValue JS_ThrowSyntaxError(JSContext*, const(char)*, ...);
	JSValue JS_ThrowTypeError(JSContext*, const(char)*, ...);
	JSValue JS_ThrowReferenceError(JSContext*, const(char)*, ...);
	JSValue JS_ThrowRangeError(JSContext*, const(char)*, ...);
	JSValue JS_ThrowOutOfMemory(JSContext*);
	void JS_RunGC(JSRuntime*);
	ubyte* JS_WriteObject(JSContext*, size_t*, JSValue, int);
	JSValue JS_ReadObject(JSContext*, const(ubyte)*, size_t, int);
	void js_free(JSContext*, void*);
}
