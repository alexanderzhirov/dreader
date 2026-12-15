/// Compact bounded GC-owned arena allocation for value nodes and CSS records.
module pbengine.arena;

import core.exception : OutOfMemoryError;
import std.algorithm.comparison : min, max;

package enum ArenaFailure : ubyte {
	none,
	limit,
	allocation
}

/// Preserve previous allocation on failure. Growth publishes a new slice,
/// so borrowed slices keep their previous backing allocation alive under GC.
package ArenaFailure growArena(T)(ref T[] storage, size_t required, size_t limit,
		size_t minimumCapacity = 32) nothrow
{
	if (required > limit || required > size_t.max / T.sizeof)
		return ArenaFailure.limit;
	if (required <= storage.length)
		return ArenaFailure.none;
	size_t capacity = max(min(limit, minimumCapacity), storage.length);
	while (capacity < required)
		capacity += min(max(capacity / 2, 1), limit - capacity);
	if (capacity > size_t.max / T.sizeof)
		return ArenaFailure.limit;
	try {
		auto next = new T[capacity];
		next[0 .. storage.length] = storage[];
		storage = next;
	} catch (OutOfMemoryError) {
		return ArenaFailure.allocation;
	}
	return ArenaFailure.none;
}
