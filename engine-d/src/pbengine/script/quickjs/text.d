/// QuickJS CESU-8 is used only to preserve ECMAScript UTF-16 code units
/// crossing the host boundary, not to silently replace unpaired surrogates.
module pbengine.script.quickjs.text;
import pbengine.script.quickjs.abi;
import pbengine.script.quickjs.types;
import pbengine.script.quickjs.values : Value;
import pbengine.script.quickjs.realm : Interpreter;

package(pbengine.script.quickjs):
/// CESU-8 without surrogate sequences (lead 0xED, second byte >= 0xA0)
/// is already valid UTF-8: the common case needs no transcoding.
private bool plainUtf8(const(ubyte)[] input) pure nothrow @nogc @safe
{
	foreach (i, b; input)
		if (b == 0xed && i + 1 < input.length && input[i + 1] >= 0xa0)
			return false;
	return true;
}

/// Script text as a host value: UTF-8 backed when possible.
Value readTextValue(Interpreter vm, JSValue raw)
{
	size_t bytes;
	auto text = JS_ToCStringLen2(vm.ctx, &bytes, raw, 1);
	if (text is null)
		vm.throwException();
	scope (exit)
		JS_FreeCString(vm.ctx, text);
	if (bytes > vm.stringLimit * 3)
		throw new JsError(ErrorKind.resourceLimit, Span.init, "local script text limit");
	auto input = cast(const(ubyte)[]) text[0 .. bytes];
	if (plainUtf8(input)) {
		// At most one UTF-16 unit per byte: within the unit limit whenever
		// the byte count is; otherwise count the actual units.
		if (bytes > vm.stringLimit) {
			size_t units;
			foreach (b; input)
				if ((b & 0xc0) != 0x80)
					units += b >= 0xf0 ? 2 : 1;
			if (units > vm.stringLimit)
				throw new JsError(ErrorKind.resourceLimit, Span.init, "local script text limit");
		}
		return Value.utf8((cast(const(char)[]) input).idup);
	}
	return Value.text(decodeCesu(vm, input));
}

wstring readText(Interpreter vm, JSValue raw)
{
	size_t bytes;
	auto text = JS_ToCStringLen2(vm.ctx, &bytes, raw, 1);
	if (text is null)
		vm.throwException();
	scope (exit)
		JS_FreeCString(vm.ctx, text);
	if (bytes > vm.stringLimit * 3)
		throw new JsError(ErrorKind.resourceLimit, Span.init, "local script text limit");
	return decodeCesu(vm, cast(const(ubyte)[]) text[0 .. bytes]);
}

private wstring decodeCesu(Interpreter vm, const(ubyte)[] input)
{
	// CESU-8 emits each UTF-16 unit in at most 3 bytes.
	auto units = new wchar[input.length];
	size_t at, count;
	while (at < input.length) {
		uint lead = input[at++];
		if (lead < 128) {
			units[count++] = cast(wchar) lead;
			continue;
		}
		uint needed = lead < 0xe0 ? 1 : lead < 0xf0 ? 2 : 0;
		if (lead < 0xc2 || !needed || input.length - at < needed)
			throw new JsError(ErrorKind.type, Span.init, "invalid CESU-8 script text");
		uint cp = lead & (needed == 1 ? 31 : 15);
		foreach (i; 0 .. needed) {
			uint next = input[at++];
			if ((next & 0xc0) != 0x80)
				throw new JsError(ErrorKind.type, Span.init, "invalid CESU-8 script text");
			cp = (cp << 6) | (next & 63);
		}
		units[count++] = cast(wchar) cp;
	}
	if (count > vm.stringLimit)
		throw new JsError(ErrorKind.resourceLimit, Span.init, "local script text limit");
	return cast(wstring) units[0 .. count];
}
