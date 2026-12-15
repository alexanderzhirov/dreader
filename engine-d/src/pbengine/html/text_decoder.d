/// Normalizes text and attribute values: CR/CRLF to LF and optional
/// character-reference decoding into a reusable GC buffer.
module pbengine.html.text_decoder;

import pbengine.html.diagnostics : HtmlDiagnostic;
import pbengine.html.entities : parseEntity, writeScalar;
import std.algorithm.comparison : min, max;

package(pbengine.html):

/// The returned slices alias the decoder's buffer until the next call.
struct TextDecoder {
	private char[] scratch;
	private size_t inputLimit;

	this(size_t maxInputBytes) pure nothrow @safe @nogc
	{
		inputLimit = maxInputBytes;
	}

	/// `value` is `input` itself when nothing needs rewriting.
	const(char)[] normalize(const(char)[] input, bool entities, ref HtmlDiagnostic diag) nothrow @safe
	{
		bool transform = false;
		foreach (c; input) {
			if (c == '\r' || (entities && c == '&')) {
				transform = true;
				break;
			}
		}
		if (!transform)
			return input;
		// Every accepted character reference is longer than or equal to its
		// UTF-8 result. Scratch cannot grow beyond the input size.
		reserve(input.length);
		size_t used = 0;
		for (size_t i = 0; i < input.length;) {
			const c = input[i];
			if (c == '\r') {
				scratch[used++] = '\n';
				++i;
				if (i < input.length && input[i] == '\n')
					++i;
			} else if (entities && c == '&') {
				uint scalar;
				if (parseEntity(input, i, scalar, diag))
					writeScalar(scalar, scratch, used);
				else {
					scratch[used++] = '&';
					++i;
				}
			} else {
				scratch[used++] = c;
				++i;
			}
		}
		assert(used <= input.length);
		return scratch[0 .. used];
	}

	/// Geometric growth bounded by the configured input limit.
	private void reserve(size_t required) nothrow @safe
	{
		if (required <= scratch.length)
			return;
		size_t capacity = max(scratch.length, min(inputLimit, cast(size_t) 256));
		while (capacity < required)
			capacity += min(max(capacity / 2, cast(size_t) 1), inputLimit - capacity);
		scratch.length = capacity;
	}
}

unittest {
	auto decoder = TextDecoder(1024);
	HtmlDiagnostic d;
	assert(decoder.normalize("plain", true, d) == "plain");
	assert(decoder.normalize("a\r\nb&lt;c", true, d) == "a\nb<c");
	assert(decoder.normalize("x&lt;", false, d) == "x&lt;");
}
