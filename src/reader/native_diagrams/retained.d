/// Bounded retention queue for verified cache records. Filesystem validation
/// and the disposition of displaced entries remain the caller's job.
module reader.native_diagrams.retained;

import core.stdc.stdlib : malloc, free;

version (D_BetterC) {
} else {
	import core.exception : OutOfMemoryError;
	import std.container.binaryheap : BinaryHeap;
}

package:
@nogc nothrow:

/// T is a fixed-size candidate with an already validated size in bytes.
/// The caller supplies a strict ordering (oldest first, including ties).
/// Once full, or after the directory scan, pop/replace the oldest entry;
/// no more appends may follow. Capacity never depends on directory size.
struct RecentSet(T, alias older) {
	static assert(__traits(isPOD, T));
	private T[] records;
	private size_t used;
	private ulong totalBytes;
	@disable this(this);

	version (D_BetterC) {
		private size_t preparedIndex;
	} else {
		// A min-heap by timestamp using Phobos' max-heap convention.
		private static bool newer(const ref T a, const ref T b)
		{
			return older(b, a);
		}

		private BinaryHeap!(T[], newer) heap;
		private bool heapReady;
	}

	~this()
	{
		version (D_BetterC) {
		} else {
			heap.clear();
		}
		free(records.ptr);
	}

	bool configure(size_t capacity)
	{
		assert(records.length == 0 && used == 0);
		if (!capacity)
			return true;
		if (capacity > size_t.max / T.sizeof)
			return false;
		auto ptr = cast(T*) malloc(capacity * T.sizeof);
		if (ptr is null)
			return false;
		records = ptr[0 .. capacity];
		return true;
	}

	@property bool empty() const pure @safe
	{
		return used == 0;
	}

	bool append(T item)
	{
		if (used == records.length)
			return false;
		// The fixed-size backing slice cannot trigger unbounded array growth.
		version (D_BetterC) {
		} else {
			assert(!heapReady);
		}
		records[used++] = item;
		totalBytes += item.size;
		return true;
	}

	/// Lazily establish the priority queue after collecting the initial
	/// records. In full D, this is a linear heapify of a bounded slice.
	bool prepareOldest()
	{
		assert(!empty);
		version (D_BetterC) {
			preparedIndex = oldestIndex();
		} else {
			if (!heapReady) {
				try {
					heap.acquire(records[0 .. used]);
				} catch (OutOfMemoryError) {
					return false;
				}
				heapReady = true;
			}
		}
		return true;
	}

	version (D_BetterC) {
		private size_t oldestIndex() const
		{
			assert(!empty);
			size_t oldest;
			foreach (i; 1 .. used)
				if (older(records[i], records[oldest]))
					oldest = i;
			return oldest;
		}
	}

	T oldest()
	{
		assert(!empty);
		version (D_BetterC) {
			return records[preparedIndex];
		} else {
			assert(heapReady);
			return heap.front;
		}
	}

	void replaceOldest(T item)
	{
		version (D_BetterC) {
			totalBytes -= records[preparedIndex].size;
			records[preparedIndex] = item;
		} else {
			totalBytes -= heap.front.size;
			heap.replaceFront(item);
		}
		totalBytes += item.size;
	}

	void removeOldest()
	{
		version (D_BetterC) {
			totalBytes -= records[preparedIndex].size;
			records[preparedIndex] = records[--used];
		} else {
			totalBytes -= heap.front.size;
			heap.removeFront();
			--used;
		}
	}

	bool fits(ulong protectedBytes, ulong limit) const pure @safe
	{
		return protectedBytes <= limit && totalBytes <= limit - protectedBytes;
	}
}

@nogc nothrow unittest {
	struct Item {
		ulong size;
		uint age;
	}

	static bool older(const ref Item a, const ref Item b)
	{
		return a.age < b.age;
	}

	RecentSet!(Item, older) retained;
	assert(retained.configure(3));
	assert(retained.append(Item(13, 9)));
	assert(retained.append(Item(11, 2)));
	assert(retained.append(Item(9, 5)));
	assert(!retained.append(Item(7, 3)));
	assert(retained.prepareOldest() && retained.oldest.age == 2);
	assert(!retained.fits(10, 32) && retained.fits(10, 43));
	retained.replaceOldest(Item(2, 6));
	assert(retained.prepareOldest() && retained.oldest.age == 5 && retained.fits(10, 34));
	retained.removeOldest();
	assert(retained.prepareOldest() && retained.oldest.age == 6 && retained.fits(10, 25));
	retained.removeOldest();
	assert(retained.prepareOldest() && retained.oldest.age == 9);
	retained.removeOldest();
	assert(retained.empty && retained.fits(10, 10));
}
