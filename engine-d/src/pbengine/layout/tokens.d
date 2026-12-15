/// Measured glyph/inline tokens and the bounded buffers lines and words are
/// assembled in. Tokens are compact values; the buffers are shared by the
/// flows of one layout pass (table cells borrow them sequentially).
module pbengine.layout.tokens;

import pbengine.dom : NodeId;
import pbengine.font : Font;
import std.algorithm.comparison : min, max;

package(pbengine.layout):

/// Inline element rendered through its ordinary source text.
struct InlineFallback {
	NodeId node;
	uint fontPx, availableWidth;
}

/// One positioned glyph (or atomic inline replacement) of a source cluster.
struct GlyphToken {
	dchar cp; // representative scalar of a source cluster
	Font* font;
	uint size;
	ubyte shade;
	int advance64, ascent, descent;
	NodeId inlineNode;
	InlineFallback fallback;
	NodeId textNode;
	size_t byteOffset, byteEnd;
	uint glyphIndex;
	int offsetX64, offsetY64;
	bool indexed, clusterContinue, unsafeBreak;
	bool bold, italic, strike, underline; // synthetic emphasis applied when painted
	NodeId linkNode;

	@property bool isInline() const pure nothrow @safe @nogc
	{
		return inlineNode != NodeId.init;
	}
}

/// Growable token sequence with a hard capacity. Storage is GC-owned and
/// reused between lines, so steady-state packing does not allocate.
final class TokenBuffer {
	private GlyphToken[] storage;
	private size_t used;
	private immutable size_t capacity;

	this(size_t capacity) pure nothrow @safe
	{
		this.capacity = capacity;
	}

nothrow:
	@property size_t length() const pure @safe @nogc
	{
		return used;
	}

	@property bool full() const pure @safe @nogc
	{
		return used >= capacity;
	}

	@property bool empty() const pure @safe @nogc
	{
		return used == 0;
	}

	void clear() pure @safe @nogc
	{
		used = 0;
	}
	/// Keeps the first `length` tokens.
	void shrink(size_t length) pure @safe @nogc
	{
		if (length < used)
			used = length;
	}

	/// Appends within the capacity; false when the buffer is full.
	bool put(GlyphToken token) pure @safe
	{
		if (full)
			return false;
		if (used == storage.length)
			storage.length = min(capacity, max(64, storage.length * 2));
		storage[used++] = token;
		return true;
	}

	inout(GlyphToken)[] opSlice() inout pure @safe @nogc
	{
		return storage[0 .. used];
	}

	inout(GlyphToken)[] opSlice(size_t a, size_t b) inout pure @safe @nogc
	{
		return storage[0 .. used][a .. b];
	}

	ref inout(GlyphToken) opIndex(size_t i) inout pure @safe @nogc
	{
		return storage[0 .. used][i];
	}

	size_t opDollar() const pure @safe @nogc
	{
		return used;
	}
}

unittest {
	auto buffer = new TokenBuffer(2);
	assert(buffer.empty && buffer.put(GlyphToken('a')) && buffer.put(GlyphToken('b')));
	assert(buffer.full && !buffer.put(GlyphToken('c')) && buffer[1].cp == 'b' && buffer[].length
			== 2);
	buffer.clear();
	assert(buffer.empty && buffer[].length == 0);
}
