// Per-face cache of rendered 8-bit glyph masks. Keys are the actual font
// glyph index and hinted pixel size; the pixels are an owned top-down copy
// of the FreeType FT_LOAD_RENDER result, so painting from the cache is
// pixel-identical to loading the glyph again. A zoomed diagram repeats the
// same few dozen glyphs: hinting each occurrence dominated its repaint.
module pbengine.typography.bitmaps;

import pbengine.typography.freetype_views : GlyphView;
import pbengine.typography.metrics : GlyphCacheStats;
import core.stdc.stdlib : calloc, malloc, free;
import core.stdc.string : memcpy;

package(pbengine) struct GlyphBitmapCache {
	enum size_t ways = 4, sets = 256;
	/// Owned pixel bytes in all entries. Reaching it empties the cache,
	/// which keeps the bound exact without per-entry bookkeeping.
	enum size_t budget = 4 * 1024 * 1024;
	/// A single larger mask (very high zoom) is painted uncached.
	enum size_t maxEntryBytes = budget / 16;

	private struct Entry {
		uint glyph, size; // size 0: empty slot
		uint width, rows;
		int left, top, advance64;
		ubyte* pixels;
	}

	private struct Set {
		Entry[ways] entries;
		uint next;
	}

	private Set* table;
	private GlyphCacheStats counters;
	@disable this(this);
nothrow @nogc:
	 ~this()
	{
		dispose();
	}

	void dispose()
	{
		clear();
		free(table);
		table = null;
		counters = GlyphCacheStats.init;
	}

	@property GlyphCacheStats stats() const
	{
		return counters;
	}

	/// A cached mask; the view borrows cache memory until the next `store`.
	bool lookup(uint glyph, uint size, out GlyphView view)
	{
		if (table !is null) {
			foreach (ref e; (table + slot(glyph, size)).entries) {
				if (e.size == size && e.glyph == glyph) {
					view = GlyphView(e.pixels, e.width, e.rows,
							cast(int) e.width, e.left, e.top, e.advance64, 2, 256);
					++counters.hits;
					return true;
				}
			}
		}
		++counters.misses;
		return false;
	}

	/// Copies a FreeType 8-bit gray mask. Unsupported or oversized masks
	/// and allocation failures only skip caching: the caller still paints
	/// from the FreeType view it already has.
	void store(uint glyph, uint size, const ref GlyphView source)
	{
		if (!size || source.pixelMode != 2 || source.numGrays != 256 || source.pitch == int.min)
			return;
		const pitch = cast(size_t)(source.pitch < 0 ? -source.pitch : source.pitch);
		const bytes = cast(size_t) source.width * source.rows;
		if (bytes > maxEntryBytes || (bytes && (source.buffer is null || pitch < source.width)))
			return;
		if (counters.bytes + bytes > budget)
			clear();
		if (table is null) {
			table = cast(Set*) calloc(sets, Set.sizeof);
			if (table is null)
				return;
		}
		ubyte* pixels;
		if (bytes) {
			pixels = cast(ubyte*) malloc(bytes);
			if (pixels is null)
				return;
			// Rows in visual order: a negative pitch stores them bottom-up.
			foreach (row; 0 .. source.rows) {
				const from = source.pitch < 0 ? source.rows - 1 - row : row;
				memcpy(pixels + cast(size_t) row * source.width,
						source.buffer + from * pitch, source.width);
			}
		}
		auto set = table + slot(glyph, size);
		Entry* target;
		foreach (ref e; set.entries)
			if (!e.size) {
				target = &e;
				break;
			}
		if (target is null) {
			target = &set.entries[(set.next++) & (ways - 1)];
			release(*target);
			++counters.evictions;
		}
		*target = Entry(glyph, size, source.width, source.rows, source.left,
				source.top, source.advance64, pixels);
		counters.bytes += bytes;
	}

	private void release(ref Entry e)
	{
		counters.bytes -= cast(size_t) e.width * e.rows;
		free(e.pixels);
		e = Entry.init;
	}

	private void clear()
	{
		if (table is null)
			return;
		foreach (ref set; table[0 .. sets])
			foreach (ref e; set.entries)
				if (e.size)
					release(e);
		counters.bytes = 0;
	}

	private static size_t slot(uint glyph, uint size) pure @safe
	{
		const h = (glyph * 0x9e3779b1u) ^ (size * 0x85ebca6bu);
		return (h ^ (h >> 16)) & (sets - 1);
	}
}

unittest {
	ubyte[6] up = [1, 2, 3, 4, 5, 6]; // 3x2, memory rows bottom-up
	GlyphBitmapCache cache;
	GlyphView view;
	assert(!cache.lookup(7, 20, view));
	auto source = GlyphView(up.ptr, 3, 2, -3, 1, 9, 640, 2, 256);
	cache.store(7, 20, source);
	assert(cache.lookup(7, 20, view) && view.pitch == 3 && view.left == 1 && view.advance64 == 640);
	assert(view.buffer[0 .. 6] == [4, 5, 6, 1, 2, 3]);
	assert(!cache.lookup(7, 21, view) && cache.stats.bytes == 6);
	auto mono = GlyphView(up.ptr, 3, 2, 3, 0, 0, 0, 1, 2);
	cache.store(8, 20, mono);
	assert(!cache.lookup(8, 20, view));
	cache.dispose();
	assert(!cache.lookup(7, 20, view) && cache.stats.bytes == 0);
}
