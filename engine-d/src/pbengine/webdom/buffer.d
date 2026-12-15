// Explicitly owned bounded UTF-8 host result buffer.
module pbengine.webdom.buffer;

import core.stdc.stdlib : realloc, free;
import core.stdc.string : memcpy;
import core.stdc.stdio : snprintf;
import std.algorithm.comparison : min, max;

package struct DomBuffer {
	private char* storage;
	private size_t used, capacity;
	enum size_t limit = 8 * 1024 * 1024;
	@disable this(this);
nothrow @nogc:
	const(char)[] text() const
	{
		return storage is null ? null : storage[0 .. used];
	}

	void clear()
	{
		used = 0;
	}

	void dispose()
	{
		free(storage);
		storage = null;
		used = capacity = 0;
	}

	bool append(const(char)[] value)
	{
		if (value.length > limit - used)
			return false;
		const required = used + value.length;
		if (required > capacity) {
			auto target = max(capacity, cast(size_t) 128);
			while (target < required)
				target += min(target / 2, limit - target);
			auto allocation = realloc(storage, target);
			if (allocation is null)
				return false;
			storage = cast(char*) allocation;
			capacity = target;
		}
		if (value.length)
			memcpy(storage + used, value.ptr, value.length);
		used = required;
		return true;
	}

	bool put(char c)
	{
		return append((&c)[0 .. 1]);
	}

	bool number(uint value)
	{
		char[16] temporary;
		const n = snprintf(temporary.ptr, temporary.length, "%u", value);
		return n >= 0 && n < temporary.length && append(temporary[0 .. cast(size_t) n]);
	}

	bool realNumber(double value)
	{
		char[64] temporary;
		const n = snprintf(temporary.ptr, temporary.length, "%.17g", value);
		return n >= 0 && n < temporary.length && append(temporary[0 .. cast(size_t) n]);
	}
}
