/// UTF-8 conversion and bounded exception diagnostics with D scoped cleanup.
module pbengine.quickjs.text;

import pbengine.quickjs.abi;
import pbengine.quickjs.values : ValueHandle, freeValue;
import core.stdc.stdlib : malloc;
import core.stdc.string : memcpy;
import std.algorithm.comparison : min;

package(pbengine):
@nogc nothrow:

// One malloc-owned result copy is needed because JsResult can outlive the
// VM. The pointer returned by QuickJS itself must remain inside that VM.
int copyText(JSContext* ctx, JSValue value, size_t limit, out char* result, out size_t length)
{
	size_t size;
	auto utf8 = JS_ToCStringLen2(ctx, &size, value, 0);
	if (utf8 is null)
		return -1;
	scope (exit)
		JS_FreeCString(ctx, utf8);
	if (size > limit || size == size_t.max)
		return -2;
	result = cast(char*) malloc(size + 1);
	if (result is null)
		return -3;
	if (size)
		memcpy(result, utf8, size);
	result[size] = 0;
	length = size;
	return 1;
}

// Arbitrary JS values may throw again or run JS during ToString. The VM
// operation's deadline still applies, and a secondary exception is consumed.
bool describe(JSContext* ctx, JSValue value, char[] output)
{
	if (!output.length)
		return false;
	output[0] = 0;
	size_t size;
	auto utf8 = JS_ToCStringLen2(ctx, &size, value, 0);
	if (utf8 is null) {
		if (JS_HasException(ctx))
			freeValue(ctx, JS_GetException(ctx));
		return false;
	}
	scope (exit)
		JS_FreeCString(ctx, utf8);
	size_t length = min(size, output.length - 1);
	while (length < size && length && (cast(ubyte) utf8[length] & 0xc0) == 0x80)
		--length;
	foreach (i, ch; utf8[0 .. length])
		output[i] = ch ? ch : '?';
	output[length] = 0;
	return true;
}

bool takeException(JSContext* ctx, char[] output)
{
	if (output.length)
		output[0] = 0;
	if (!JS_HasException(ctx))
		return false;
	auto exception = ValueHandle(ctx, JS_GetException(ctx));
	return describe(ctx, exception.value, output);
}
