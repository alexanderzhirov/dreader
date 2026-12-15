/// Public, representation-independent result and host-call types.
module pbengine.quickjs.kinds;

enum JsKind : int {
	undefinedValue = 0,
	nullValue = 1,
	boolean = 2,
	number = 3,
	stringValue = 4,
	bigInt = 5,
	symbol = 6,
	object = 7,
	promise = 8,
}

/// Synchronous host calls see only bounded, length-bearing UTF-8 arguments.
/// Successful registration transfers the opaque state to the VM; release
/// runs exactly once after the runtime is destroyed.
extern (C) {
	alias JsHostCall = int function(void*, size_t, const(char*)*,
			const(size_t)*, const(char)**, size_t*) nothrow;
	alias JsHostRelease = void function(void*) @nogc nothrow;
}
