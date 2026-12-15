/// QuickJS inline ownership/tag operations, kept in one ABI-specific module.
module pbengine.script.quickjs.owned;
import pbengine.script.quickjs.abi;

package(pbengine.script.quickjs):
int rawTag(JSValue value) pure nothrow @nogc
{
	static if ((void*).sizeof == 4)
		return cast(int)(value >> 32);
	else
		return cast(int) value.tag;
}

int normalizedTag(JSValue value) pure nothrow @nogc
{
	const tag = rawTag(value);
	static if ((void*).sizeof == 4) {
		if (cast(uint)(tag - Tag.first) >= Tag.float64 - Tag.first)
			return Tag.float64;
	}
	return tag;
}

JSValue immediate(Tag tag, uint data = 0) pure nothrow @nogc
{
	static if ((void*).sizeof == 4)
		return (cast(ulong) cast(int) tag << 32) | data;
	else {
		JSValue value;
		value.tag = cast(long) tag;
		value.payload.bits = data;
		return value;
	}
}

enum undefinedRaw = immediate(Tag.undefinedValue), exceptionRaw = immediate(Tag.exception);
bool isException(JSValue value) pure nothrow @nogc
{
	return rawTag(value) == Tag.exception;
}

bool reference(JSValue value) pure nothrow @nogc
{
	return cast(uint) rawTag(value) >= cast(uint) Tag.first;
}

void* pointer(JSValue value) pure nothrow @nogc
{
	static if ((void*).sizeof == 4)
		return cast(void*) cast(uint) value;
	else
		return value.payload.pointer;
}

JSValue dupRaw(JSValue value) nothrow @nogc
{
	if (reference(value))
		++*(cast(int*) pointer(value) - 1);
	return value;
}

void freeRaw(JSContext* ctx, JSValue value) nothrow @nogc
{
	if (reference(value) && --*(cast(int*) pointer(value) - 1) <= 0)
		__JS_FreeValue(ctx, value);
}

JSValue numberRaw(double n) pure nothrow @nogc
{
	// Preserve -0 and normalize NaN to the single boxed NaN representation.
	if (n >= int.min && n <= int.max && cast(double) cast(int) n == n && !(n == 0 && (1.0 / n) < 0))
		return immediate(Tag.integer, cast(uint) cast(int) n);
	union Bits {
		double number;
		ulong bits;
	}

	Bits data;
	data.number = n;
	static if ((void*).sizeof == 4) {
		enum ulong offset = cast(ulong)(0x7ff80000L - Tag.first + 1) << 32;
		if (n != n)
			data.bits = 0x7ff80000_00000000UL;
		return data.bits - offset;
	} else {
		JSValue value;
		value.tag = Tag.float64;
		value.payload.bits = data.bits;
		return value;
	}
}

struct Owned {
	private JSContext* ctx;
	private JSValue raw = undefinedRaw;
	@disable this(this);
	this(JSContext* ctx, JSValue raw) nothrow @nogc
	{
		this.ctx = ctx;
		this.raw = raw;
	}

	~this() nothrow @nogc
	{
		if (ctx !is null)
			freeRaw(ctx, raw);
	}

	@property JSValue value() const nothrow @nogc
	{
		return raw;
	}

	JSValue release() nothrow @nogc
	{
		auto result = raw;
		raw = undefinedRaw;
		return result;
	}
}
