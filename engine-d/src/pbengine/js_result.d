/// Owned UTF-8 result of an isolated local JavaScript rendering session.
/// The immutable D slice remains valid independently of the VM lifecycle.
module pbengine.js_result;

enum JsKind : ubyte {
	undefinedValue,
	nullValue,
	boolean,
	number,
	stringValue,
	bigInt,
	symbol,
	object,
	promise
}

struct JsResult {
	private string bytes;
	JsKind kind;

	string text() const @safe pure nothrow @nogc
	{
		return bytes;
	}

	void setText(string value, JsKind kind = JsKind.stringValue) @safe pure nothrow @nogc
	{
		bytes = value;
		this.kind = kind;
	}

	void clear() @safe pure nothrow @nogc
	{
		this = JsResult.init;
	}
}
