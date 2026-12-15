module pbengine.webplatform.grapheme.binding;
import pbengine.js : JsVm, JsResult;
import pbengine.webplatform.grapheme.segment : GraphemeCursor, Grapheme;
import core.stdc.stdlib : malloc, realloc, free;
import std.algorithm.comparison : min, max;

private enum maxInputBytes = 256 * 1024;
private enum maxOutputBytes = maxInputBytes * 7 + 1;
private immutable char[] glue = import("pbengine/webplatform/grapheme/segmenter.js");

private struct State {
	char* bytes;
	size_t used, capacity;
nothrow @nogc:
	bool put(char c)
	{
		if (used >= maxOutputBytes)
			return false;
		if (used == capacity) {
			const next = min(cast(size_t) maxOutputBytes, max(cast(size_t) 128, capacity * 2));
			auto p = cast(char*) realloc(bytes, next);
			if (p is null)
				return false;
			bytes = p;
			capacity = next;
		}
		bytes[used++] = c;
		return true;
	}

	bool boundary(uint end)
	{
		if (used && !put(','))
			return false;
		char[10] digits;
		size_t count;
		do {
			digits[count++] = cast(char)('0' + end % 10);
			end /= 10;
		}
		while (end);
		while (count)
			if (!put(digits[--count]))
				return false;
		return true;
	}
}

private extern (C) void releaseState(void* p) @nogc nothrow
{
	auto s = cast(State*) p;
	free(s.bytes);
	free(s);
}

private int fail(const(char)[] message, const(char)** output, size_t* size) @nogc nothrow
{
	*output = message.ptr;
	*size = message.length;
	return 0;
}

private extern (C) int host(void* p, size_t argc, const(char*)* argv,
		const(size_t)* sizes, const(char)** output, size_t* size) @nogc nothrow
{
	if (argc != 1)
		return fail("Expected one grapheme input", output, size);
	if (sizes[0] > maxInputBytes)
		return fail("Grapheme input exceeds 256 KiB", output, size);
	auto s = cast(State*) p;
	s.used = 0;
	GraphemeCursor cursor;
	cursor.input = argv[0][0 .. sizes[0]];
	Grapheme cluster;
	while (cursor.next(cluster))
		if (!s.boundary(cluster.utf16End))
			return fail("Grapheme boundary allocation or output limit", output, size);
	if (cursor.failed)
		return fail("Malformed grapheme input", output, size);
	*output = s.bytes;
	*size = s.used;
	return 1;
}

bool bindGraphemeSegmenter(JsVm vm) @nogc nothrow
{
	auto s = cast(State*) malloc(State.sizeof);
	if (s is null)
		return false;
	*s = State.init;
	if (!vm.registerHost("__pbGraphemeBoundaries", s, &host, &releaseState)) {
		free(s);
		return false;
	}
	JsResult result;
	return vm.eval(glue, result);
}
