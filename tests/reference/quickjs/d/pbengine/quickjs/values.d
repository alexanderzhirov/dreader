/// Exact JSValue macros translated from the pinned public QuickJS header.
/// Own values on the D stack instead of allocating previous C handle objects.
module pbengine.quickjs.values;

import pbengine.quickjs.abi;
import pbengine.quickjs.kinds : JsKind;

package(pbengine):

pure nothrow @nogc @safe {
	int rawTag(JSValue value)
	{
		static if ((void*).sizeof == 4)
			return cast(int)(value >> 32);
		else
			return cast(int) value.tag;
	}

	int normalizedTag(JSValue value)
	{
		const tag = rawTag(value);
		static if ((void*).sizeof == 4) {
			// Equivalent to the header's JS_TAG_IS_FLOAT64 (NaN boxing).
			if (cast(uint)(tag - Tag.first) >= Tag.float64 - Tag.first)
				return Tag.float64;
		}
		return tag;
	}

	JSValue immediate(Tag tag, uint bits = 0)
	{
		static if ((void*).sizeof == 4)
			return (cast(ulong) cast(int) tag << 32) | bits;
		else {
			JSValue value;
			value.tag = cast(long) tag;
			value.payload.bits = bits;
			return value;
		}
	}

	enum undefinedValue = immediate(Tag.undefinedValue);
	enum exceptionValue = immediate(Tag.exception);

	bool isException(JSValue value)
	{
		return rawTag(value) == Tag.exception;
	}

	bool isUndefined(JSValue value)
	{
		return rawTag(value) == Tag.undefinedValue;
	}

	bool isString(JSValue value)
	{
		const tag = rawTag(value);
		return tag == Tag.stringValue || tag == Tag.stringRope;
	}

	bool hasRefCount(JSValue value)
	{
		return cast(uint) rawTag(value) >= cast(uint) Tag.first;
	}

	// The sole numeric value constructed by the reader is a uint task id.
	JSValue uintValue(uint id) @trusted
	{
		if (id <= int.max)
			return immediate(Tag.integer, id);
		union DoubleBits {
			double number;
			ulong bits;
		}

		DoubleBits raw;
		raw.number = cast(double) id;
		static if ((void*).sizeof == 4) {
			enum ulong addend = cast(ulong)(0x7ff80000L - Tag.first + 1) << 32;
			return raw.bits - addend;
		} else {
			JSValue value;
			value.tag = Tag.float64;
			value.payload.bits = raw.bits;
			return value;
		}
	}

}

// Raw pointers and reference counts are deliberately confined to this module.
pure nothrow @nogc void* valuePointer(JSValue value) @system
{
	static if ((void*).sizeof == 4)
		return cast(void*) cast(uint) value;
	else
		return value.payload.pointer;
}

nothrow @nogc @system:
void freeValue(JSContext* context, JSValue value)
{
	if (hasRefCount(value)) {
		// __js_rc in the pinned quickjs.h: int reference count immediately
		// before the pointer (inside the library's malloc block header).
		auto count = cast(int*) valuePointer(value) - 1;
		if (--*count <= 0)
			__JS_FreeValue(context, value);
	}
}

struct ValueHandle {
	private JSContext* context;
	private JSValue owned = undefinedValue;
	@disable this(this);

@nogc nothrow @system:
	this(JSContext* ctx, JSValue value)
	{
		context = ctx;
		owned = value;
	}

	~this()
	{
		if (context !is null)
			freeValue(context, owned);
	}

	@property JSValue value() const
	{
		return owned;
	}

	@property bool failed() const
	{
		return isException(owned);
	}

	void reset(JSValue replacement)
	{
		if (context !is null)
			freeValue(context, owned);
		owned = replacement;
	}

	JSValue release()
	{
		const result = owned;
		owned = undefinedValue;
		return result;
	}
}

JsKind valueKind(JSContext* context, JSValue value)
{
	switch (normalizedTag(value)) {
	case Tag.undefinedValue:
		return JsKind.undefinedValue;
	case Tag.nullValue:
		return JsKind.nullValue;
	case Tag.boolean:
		return JsKind.boolean;
	case Tag.integer:
	case Tag.float64:
		return JsKind.number;
	case Tag.stringValue:
	case Tag.stringRope:
		return JsKind.stringValue;
	case Tag.bigInt:
	case Tag.shortBigInt:
		return JsKind.bigInt;
	case Tag.symbol:
		return JsKind.symbol;
	default:
		return JS_PromiseState(context, value) >= 0 ? JsKind.promise : JsKind.object;
	}
}
