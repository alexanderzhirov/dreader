/// Explicit allocation and shared work budget for BetterC inline parsing.
/// Slices/indices are stable semantically across realloc; no per-token GC.
module reader.markdown.native.inline_storage;

import reader.markdown.native.pod_storage : PodStorage;

package(reader.markdown):
nothrow:

struct Work {
nothrow:
	size_t steps, memory;
	bool failed;
	enum maxMemory = 32 * 1024 * 1024;
	bool spend(size_t n = 1)
	{
		if (failed || n > steps) {
			failed = true;
			return false;
		}
		steps -= n;
		return true;
	}

	bool reserve(size_t additional)
	{
		if (failed || additional > maxMemory - memory) {
			failed = true;
			return false;
		}
		memory += additional;
		return true;
	}
}
/// Used only for POD parser tables. Each invocation releases its bounded
/// storage before returning, including when a nested label parse fails.
struct InlineArray(T) {
nothrow:
	private PodStorage!T storage;
	private size_t used;
	@disable this(this);
	@property size_t length() const
	{
		return used;
	}

	ref T opIndex(size_t i)
	{
		return storage.elements[0 .. used][i];
	}

	bool push(T item, ref Work work)
	{
		const capacity = storage.capacity;
		if (used == capacity) {
			auto next = capacity ? capacity * 2 : cast(size_t) 32;
			if (next < capacity || next > Work.maxMemory / T.sizeof) {
				work.failed = true;
				return false;
			}
			const extra = (next - capacity) * T.sizeof;
			if (!work.reserve(extra))
				return false;
			if (!storage.grow(next)) {
				work.memory -= extra;
				work.failed = true;
				return false;
			}
		}
		storage.elements[used++] = item;
		return true;
	}

	void dispose(ref Work work)
	{
		work.memory -= storage.capacity * T.sizeof;
		storage.clear();
		used = 0;
	}
}
