/// A typed owner for bounded parser scratch storage. Work budgets and growth
/// policy belong to its callers, not the allocator.
module reader.markdown.native.pod_storage;

import core.exception : OutOfMemoryError;
import core.memory : GC;
import std.traits : hasIndirections;

package(reader.markdown):

/// Capacity is a slice, not a pointer plus a separately maintained byte count.
/// Only POD elements may be overwritten or relocated without construction.
struct PodStorage(T) {
nothrow:
	static assert(__traits(isPOD, T));
	private T[] storage;
	// Thread-local, bounded cache for common geometric capacities. This
	// eliminates per-paragraph GC growth without sharing parser data across
	// workers. Slots are exact sizes so callers' work quotas remain valid.
	private static T[][4] recycled;
	private static size_t recycledBytes;
	private enum size_t maxCached = 64 * 1024;

	private static T[] take(size_t wanted)
	{
		foreach (ref slot; recycled) {
			if (slot.length != wanted)
				continue;
			auto result = slot;
			slot = null;
			recycledBytes -= wanted * T.sizeof;
			return result;
		}
		return null;
	}

	private static void recycle(T[] buffer)
	{
		if (!buffer.length || buffer.length > maxCached / T.sizeof
				|| buffer.length * T.sizeof > maxCached - recycledBytes)
			return;
		foreach (ref slot; recycled) {
			if (slot.length)
				continue;
			// Don't retain documents through stale pointer-bearing records.
			static if (hasIndirections!T)
				buffer[] = T.init;
			slot = buffer;
			recycledBytes += buffer.length * T.sizeof;
			return;
		}
	}

	@disable this(this);
	~this()
	{
		clear();
	}

	@property size_t capacity() const pure @safe
	{
		return storage.length;
	}

	/// Borrowed until the next grow/clear. Callers manage borrow lifetime.
	@property inout(T)[] elements() inout pure
	{
		return storage;
	}

	/// On failure the original capacity and contents remain unchanged.
	bool grow(size_t wanted)
	{
		if (wanted <= capacity)
			return true;
		if (wanted > size_t.max / T.sizeof)
			return false;

		if (storage is null) {
			storage = take(wanted);
			if (storage !is null)
				return true;
		}
		try {
			// Let Druntime extend the existing GC allocation in place when
			// possible. The caller already uses geometric capacity growth.
			storage.length = wanted;
		} catch (OutOfMemoryError) {
			return false;
		}
		return true;
	}

	void clear()
	{
		recycle(storage);
		storage = null;
	}
}

nothrow unittest {
	PodStorage!uint scalars;
	assert(scalars.grow(4));
	scalars.elements[0] = 42;
	assert(scalars.grow(128));
	assert(scalars.capacity == 128 && scalars.elements[0] == 42);
	assert(!scalars.grow(size_t.max));
	assert(scalars.capacity == 128 && scalars.elements[0] == 42);
	scalars.clear();
	assert(scalars.capacity == 0 && scalars.grow(2));

	struct Borrowed {
		const(char)[] text;
	}

	PodStorage!Borrowed records;
	assert(records.grow(3));
	records.elements[0] = Borrowed("local");
	assert(records.grow(64));
	assert(records.elements[0].text == "local");
	records.clear();
	assert(records.capacity == 0);
}

unittest {
	// Full D caller: the only intentional owner of a dynamically allocated
	// string after populate returns is a GC-traced scratch record.
	struct Borrowed {
		const(char)[] text;
	}

	PodStorage!Borrowed records;
	assert(records.grow(3));
	static void populate(ref PodStorage!Borrowed storage)
	{
		char[] text = new char[128];
		text[] = 'x';
		storage.elements[0] = Borrowed(text);
	}

	populate(records);
	GC.collect();
	assert(records.elements[0].text.length == 128);
	assert(records.elements[0].text[0] == 'x');
	assert(records.grow(64));
	GC.collect();
	assert(records.elements[0].text[127] == 'x');
	records.clear();
}
