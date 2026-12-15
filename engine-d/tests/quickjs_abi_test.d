/// Test against the actual C ABI, not just D-side roundtrips.
module pbengine.quickjs.abi_test;

import pbengine.quickjs.abi;
import pbengine.quickjs.values;
import core.stdc.stdio : printf;

private extern (C) @nogc nothrow {
	size_t qjs_probe_value_size();
	size_t qjs_probe_value_align();
	size_t qjs_probe_tag_offset();
	JSValue qjs_probe_value(uint);
	int qjs_probe_tag(JSValue);
	int qjs_probe_normalized_tag(JSValue);
	int qjs_probe_equal(JSValue, JSValue);
	int qjs_probe_callback(MagicFunction);
	JSValue qjs_probe_dup(JSContext*, JSValue);
	void* qjs_probe_pointer(JSValue);
	int qjs_probe_refcount(JSValue);
}

private extern (C) @nogc nothrow JSValue probeCallback(JSContext* ctx,
		JSValue receiver, int argc, JSValue* argv, int magic)
{
	if (ctx !is null || argc != 2 || magic != 12345 || !qjs_probe_equal(receiver,
			immediate(Tag.nullValue)) || !qjs_probe_equal(argv[0],
			immediate(Tag.integer, cast(uint)-123))
			|| !qjs_probe_equal(argv[1], uintValue(uint.max)))
		return exceptionValue;
	return uintValue(uint.max);
}

private @nogc nothrow bool check(bool ok, const(char)* label)
{
	if (!ok)
		printf("FAIL QuickJS ABI: %s\n", label);
	return ok;
}

int main()
{
	static if ((void*).sizeof == 4)
		enum tagOffset = 4;
	else
		enum tagOffset = JSValue.tag.offsetof;
	if (!check(JSValue.sizeof == qjs_probe_value_size() && JSValue.alignof == qjs_probe_value_align()
			&& tagOffset == qjs_probe_tag_offset(), "size/alignment/tag offset"))
		return 1;

	immutable Tag[11] expected = [
		Tag.undefinedValue, Tag.nullValue, Tag.boolean, Tag.integer,
		Tag.float64, Tag.float64, Tag.float64, Tag.float64, Tag.shortBigInt,
		Tag.integer, Tag.exception
	];
	foreach (i, tag; expected) {
		auto value = qjs_probe_value(cast(uint) i);
		if (!check(rawTag(value) == qjs_probe_tag(value) && normalizedTag(value) == qjs_probe_normalized_tag(value)
				&& normalizedTag(value) == tag, "raw and normalized tags"))
			return 2;
	}
	if (!check(qjs_probe_equal(undefinedValue, qjs_probe_value(0))
			&& qjs_probe_equal(immediate(Tag.nullValue), qjs_probe_value(1))
			&& qjs_probe_equal(immediate(Tag.boolean, 1),
			qjs_probe_value(2)) && qjs_probe_equal(immediate(Tag.integer, cast(uint)-123),
			qjs_probe_value(3)) && qjs_probe_equal(uintValue(uint.max), qjs_probe_value(4))
			&& qjs_probe_equal(uintValue(int.max), qjs_probe_value(9))
			&& qjs_probe_equal(exceptionValue, qjs_probe_value(10)), "constructed values"))
		return 3;
	if (!check(qjs_probe_callback(&probeCallback) != 0, "C to D callback arguments and return"))
		return 4;

	auto rt = JS_NewRuntime();
	if (!check(rt !is null, "runtime"))
		return 5;
	scope (exit)
		JS_FreeRuntime(rt);
	auto ctx = JS_NewContext(rt);
	if (!check(ctx !is null, "context"))
		return 6;
	scope (exit)
		JS_FreeContext(ctx);
	auto stringValue = ValueHandle(ctx, JS_NewStringLen(ctx, "reader-reference-probe", 22));
	if (!check(!stringValue.failed && isString(stringValue.value)
			&& valuePointer(stringValue.value) == qjs_probe_pointer(stringValue.value),
			"real reference-counted string pointer"))
		return 7;
	const before = qjs_probe_refcount(stringValue.value);
	{
		auto second = ValueHandle(ctx, qjs_probe_dup(ctx, stringValue.value));
		if (!check(qjs_probe_refcount(second.value) == before + 1, "duplicate ownership"))
			return 8;
	}
	if (!check(qjs_probe_refcount(stringValue.value) == before, "scoped release"))
		return 9;
	// Moving ownership out does not decrement until the next owner releases.
	{
		auto moved = ValueHandle(ctx, stringValue.release());
		if (!check(qjs_probe_refcount(moved.value) == before
				&& isUndefined(stringValue.value), "move ownership"))
			return 10;
	}

	printf("QUICKJS_ABI_TEST PASS value=%zu align=%zu tag_offset=%zu C_callback=1 scope=1\n",
			JSValue.sizeof, JSValue.alignof, cast(size_t) tagOffset);
	return 0;
}
