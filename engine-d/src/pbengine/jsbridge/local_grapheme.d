/// The renderer's real Unicode grapheme cursor, exposed to the existing
/// local Intl.Segmenter script wrapper. UTF-16 slices stay exact.
module pbengine.jsbridge.local_grapheme;

import pbengine.script;
import pbengine.webplatform.grapheme.segment : GraphemeCursor, Grapheme;
import std.array : appender;
import std.conv : to;

// Local WTF-8 bridge: preserve an isolated UTF-16 surrogate exactly as the
// renderer's grapheme cursor expects. No file or network access.
private string wtf8(wstring units)
{
	auto output = appender!string;
	for (size_t i; i < units.length;) {
		uint cp = units[i++];
		if (cp >= 0xd800 && cp <= 0xdbff && i < units.length
				&& units[i] >= 0xdc00 && units[i] <= 0xdfff)
			cp = 0x10000 + ((cp - 0xd800) << 10) + (units[i++] - 0xdc00);
		if (cp < 0x80)
			output.put(cast(char) cp);
		else if (cp < 0x800) {
			output.put(cast(char)(0xc0 | (cp >> 6)));
			output.put(cast(char)(0x80 | (cp & 63)));
		} else if (cp < 0x10000) {
			output.put(cast(char)(0xe0 | (cp >> 12)));
			output.put(cast(char)(0x80 | ((cp >> 6) & 63)));
			output.put(cast(char)(0x80 | (cp & 63)));
		} else {
			output.put(cast(char)(0xf0 | (cp >> 18)));
			output.put(cast(char)(0x80 | ((cp >> 12) & 63)));
			output.put(cast(char)(0x80 | ((cp >> 6) & 63)));
			output.put(cast(char)(0x80 | (cp & 63)));
		}
	}
	return output.data;
}

void installLocalGrapheme(Interpreter vm)
{
	vm.bind("__pbGraphemeBoundaries", (Value[] args) {
		if (args.length != 1 || args[0].kind != ValueKind.text)
			throw new JsError(ErrorKind.type, Span.init, "grapheme boundary input must be text");
		const input = args[0].asText;
		if (input.length > vm.stringLimit)
			throw new JsError(ErrorKind.resourceLimit, Span.init, "grapheme input limit");
		vm.allocate(Span.init, input.length * 3);
		auto cursor = GraphemeCursor(wtf8(input));
		Grapheme g;
		auto output = appender!wstring;
		size_t count;
		while (cursor.next(g)) {
			vm.tick();
			if (count++ >= vm.arrayLimit)
				throw new JsError(ErrorKind.resourceLimit, Span.init, "grapheme count limit");
			if (output.data.length)
				output.put(cast(wchar) ',');
			output.put(g.utf16End.to!wstring);
		}
		if (cursor.failed)
			throw new JsError(ErrorKind.type, Span.init, "invalid grapheme input");
		vm.allocate(Span.init, output.data.length * 2);
		return Value.text(output.data);
	});
	scope (exit)
		vm.unbindHost("__pbGraphemeBoundaries");
	vm.execute(parse(import("pbengine/webplatform/grapheme/segmenter.js")));
}
