/// Shared production embedding boundary: only settled QuickJS values
/// cross into the local renderer; exception diagnostics own their text.
module pbengine.jsbridge.session_support;

import pbengine.script : Interpreter, Value, ValueKind, JsError, ErrorKind, Span, scriptUtf8;
import pbengine.js_result : JsResult, JsKind;
import std.conv : to;
import std.algorithm.comparison : min;

Value settledResult(Value value)
{
	if (value.kind == ValueKind.object)
		return value.asObject.settled();
	return value;
}

void storeText(Value value, ref JsResult result, size_t maxBytes = 4 * 1024 * 1024)
{
	value = settledResult(value);
	if (value.kind != ValueKind.text)
		throw new JsError(ErrorKind.type, Span.init, "Expected text from local rendering library");
	auto text = scriptUtf8(value);
	if (text.length > maxBytes)
		throw new JsError(ErrorKind.resourceLimit, Span.init,
				"Local rendering result exceeds byte limit");
	result.setText(text, JsKind.stringValue);
}

private string describe(Interpreter vm, Exception failure)
{
	if (auto js = cast(JsError) failure) {
		auto message = js.engineException ? js.msg : js.kind.to!string ~ ": " ~ js.msg;
		if (js.sourceModule.length)
			message ~= " [" ~ js.sourceModule ~ "]";
		return message;
	}
	return failure.msg;
}

struct SessionDiagnostic {
	private string message;
	void clear() nothrow
	{
		message = null;
	}

	void set(string reason) nothrow
	{
		message = reason ~ '\0';
	}

	void capture(Interpreter vm, Exception failure) nothrow
	{
		try {
			auto text = describe(vm, failure);
			set(text[0 .. min(text.length, cast(size_t) 4096)]);
		} catch (Exception)
			set("Local script evaluation failure");
	}

	const(char)* errorCString() const nothrow
	{
		return message.length ? message.ptr : "";
	}
}
