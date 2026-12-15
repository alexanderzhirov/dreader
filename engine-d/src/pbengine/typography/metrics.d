// Per-face measurement cache; no pixel storage or borrowed FreeType data.
// Keys use the actual font glyph index and hinted pixel size. A zero size
// marks an empty slot. Four-way sets bound both lookups and allocation.
module pbengine.typography.metrics;

import core.stdc.stdlib : calloc, free;

struct GlyphMetrics {
	uint width, rows;
	int left, top, advance64;
	bool supportedBitmap;
}

struct GlyphCacheStats {
	size_t hits, misses, evictions;
	size_t bytes;
}

package(pbengine) struct GlyphMetricCache {
	enum size_t ways = 4, sets = 256, capacity = ways * sets;
	private struct Entry {
		uint glyph, size;
		GlyphMetrics metrics;
	}

	private struct Set {
		Entry[ways] entries;
		uint next;
	}

	private Set* table;
	private GlyphCacheStats counters;
	@disable this(this);
nothrow @nogc:
	void dispose()
	{
		free(table);
		table = null;
		counters = GlyphCacheStats.init;
	}

	@property GlyphCacheStats stats() const
	{
		return counters;
	}

	bool lookup(uint glyph, uint size, out GlyphMetrics result)
	{
		if (table !is null) {
			auto set = table + slot(glyph, size);
			foreach (ref e; set.entries) {
				if (e.size == size && e.glyph == glyph) {
					result = e.metrics;
					++counters.hits;
					return true;
				}
			}
		}
		++counters.misses;
		return false;
	}
	// An allocation failure only disables this opportunistic cache entry;
	// the caller already has the real FreeType metrics.
	void store(uint glyph, uint size, GlyphMetrics value)
	{
		if (table is null) {
			table = cast(Set*) calloc(sets, Set.sizeof);
			if (table is null)
				return;
			counters.bytes = sets * Set.sizeof;
		}
		auto set = table + slot(glyph, size);
		foreach (ref e; set.entries) {
			if (!e.size) {
				e = Entry(glyph, size, value);
				return;
			}
		}
		set.entries[(set.next++) & (ways - 1)] = Entry(glyph, size, value);
		++counters.evictions;
	}

	private static size_t slot(uint glyph, uint size) pure @safe
	{
		const h = (glyph * 0x9e3779b1u) ^ (size * 0x85ebca6bu);
		return (h ^ (h >> 16)) & (sets - 1);
	}
}
