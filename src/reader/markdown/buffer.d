/// Bounded GC-owned UTF-8 scratch buffer. Value semantics keep temporary
/// parser state compact while the backing slice is traced by Druntime.
module reader.markdown.buffer;

import std.algorithm.comparison : min, max;
import core.exception : OutOfMemoryError;

package(reader.markdown):
nothrow:

enum size_t maxHtmlBytes = 32 * 1024 * 1024;

struct TextBuffer {
nothrow:
	private char[] storage;
	private size_t used;
	bool failed;
	@disable this(this);

	@property size_t length() const pure
	{
		return used;
	}

	@property const(char)[] bytes() const pure
	{
		return storage[0 .. used];
	}

	@property bool empty() const pure
	{
		return used == 0;
	}

	void reset()
	{
		used = 0;
		failed = false;
		if (storage.length)
			storage[0] = 0;
	}

	void dispose()
	{
		storage = null;
		used = 0;
		failed = false;
	}

	bool reserve(size_t n)
	{
		if (failed || n > maxHtmlBytes - used) {
			failed = true;
			return false;
		}
		const needed = used + n + 1;
		if (needed <= storage.length)
			return true;
		size_t next = max(cast(size_t) 256, storage.length);
		while (next < needed)
			next = min(next * 2, maxHtmlBytes + 1);
		try
			storage.length = next;
		catch (OutOfMemoryError) {
			failed = true;
			return false;
		}
		storage[used] = 0;
		return true;
	}

	void put(const(char)[] slice)
	{
		if (!reserve(slice.length))
			return;
		storage[used .. used + slice.length] = slice;
		used += slice.length;
		storage[used] = 0;
	}

	void put(char c)
	{
		if (!reserve(1))
			return;
		storage[used++] = c;
		storage[used] = 0;
	}

	void number(size_t value)
	{
		char[32] digits;
		size_t i = digits.length;
		do {
			digits[--i] = cast(char)('0' + value % 10);
			value /= 10;
		}
		while (value != 0);
		put(digits[i .. $]);
	}

	/// Transfer the backing to a string; no mutable aliases survive.
	string release()
	{
		if (!reserve(0))
			return null;
		auto result = cast(string) storage[0 .. used];
		storage = null;
		used = 0;
		return result;
	}
}
