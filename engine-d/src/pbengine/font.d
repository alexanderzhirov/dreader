// D-owned FreeType font lifecycle and UTF-8 range. First horizontal text
// rasterizer, not full bidi/shaping/line breaking or CSS.
module pbengine.font;
import pbengine.surface : GraySurface;
import core.stdc.config : c_ulong;
public import pbengine.typography.metrics : GlyphMetrics, GlyphCacheStats;
import pbengine.typography.metrics : GlyphMetricCache;
import pbengine.typography.bitmaps : GlyphBitmapCache;

import pbengine.typography.freetype_c;
import pbengine.typography.freetype_views : readGlyphView, readFontMetrics;
public import pbengine.typography.freetype_views : GlyphView, FontMetrics;

package(pbengine) struct Utf8Range {
	const(char)[] remaining;
pure nothrow @nogc @safe:
	bool empty() const
	{
		return remaining.length == 0;
	}

	private size_t width() const
	{
		if (empty)
			return 0;
		const a = cast(ubyte) remaining[0];
		if (a < 0x80)
			return 1;
		size_t n = a >= 0xc2 && a <= 0xdf ? 2 : a >= 0xe0 && a <= 0xef ? 3 : a >= 0xf0
			&& a <= 0xf4 ? 4 : 1;
		if (remaining.length < n)
			return 1;
		foreach (c; remaining[1 .. n])
			if ((cast(ubyte) c & 0xc0) != 0x80)
				return 1;
		if (n == 3 && ((a == 0xe0 && cast(ubyte) remaining[1] < 0xa0) || (a == 0xed
				&& cast(ubyte) remaining[1] >= 0xa0)))
			return 1;
		if (n == 4 && ((a == 0xf0 && cast(ubyte) remaining[1] < 0x90) || (a == 0xf4
				&& cast(ubyte) remaining[1] >= 0x90)))
			return 1;
		return n;
	}

	dchar front() const
	{
		const n = width;
		if (n == 0)
			return 0;
		const a = cast(ubyte) remaining[0];
		if (n == 1)
			return a < 128 ? cast(dchar) a : cast(dchar) 0xfffd;
		uint value = a & (0x7f >> n);
		foreach (c; remaining[1 .. n])
			value = (value << 6) | (cast(ubyte) c & 0x3f);
		return cast(dchar) value;
	}

	void popFront()
	{
		remaining = remaining[width .. $];
	}
}

struct Font {
	private FtLibrary* library;
	private FtFace* face;
	private struct SizedMetrics {
		uint size;
		FontMetrics metrics;
	}

	private SizedMetrics[8] sizedMetrics; // size 0: empty slot
	private uint nextMetrics;
	private GlyphMetricCache glyphMetricsCache;
	private GlyphBitmapCache glyphBitmaps;
	/// Requested size. The face itself is resized lazily (`applySize`):
	/// for TrueType every FT_Set_Pixel_Sizes runs the font's hinting
	/// program, while cached metrics and glyph masks need no face at all.
	uint pixelSize;
	private uint faceSize;
	@disable this(this);
	~this() nothrow @nogc
	{
		close();
	}

nothrow @nogc:
	bool open(const(char)* path, uint size)
	{
		close();
		if (path is null || !size || size > 512)
			return false;
		if (FT_Init_FreeType(&library) != 0) {
			library = null;
			return false;
		}
		if (FT_New_Face(library, path, 0, &face) != 0) {
			close();
			return false;
		}
		if (FT_Set_Pixel_Sizes(face, 0, size) != 0) {
			close();
			return false;
		}
		pixelSize = faceSize = size;
		return true;
	}

	bool setSize(uint size)
	{
		if (face is null || !size || size > 512)
			return false;
		pixelSize = size;
		return true;
	}

	private bool applySize()
	{
		if (face is null || !pixelSize)
			return false;
		if (faceSize == pixelSize)
			return true;
		if (FT_Set_Pixel_Sizes(face, 0, pixelSize) != 0)
			return false;
		faceSize = pixelSize;
		return true;
	}
	/// Computes metrics once per pixel size (a few recent sizes are kept).
	/// A miss reuses the font's glyph slot for x-height; borrowed
	/// GlyphViews become invalid.
	bool metrics(out FontMetrics result)
	{
		if (face is null || !pixelSize)
			return false;
		foreach (ref known; sizedMetrics)
			if (known.size == pixelSize) {
				result = known.metrics;
				return true;
			}
		if (!applySize() || !readFontMetrics(face, result))
			return false;
		sizedMetrics[nextMetrics++ % sizedMetrics.length] = SizedMetrics(pixelSize, result);
		return true;
	}

	void close()
	{
		glyphMetricsCache.dispose();
		glyphBitmaps.dispose();
		if (face !is null)
			FT_Done_Face(face);
		if (library !is null)
			FT_Done_FreeType(library);
		face = null;
		library = null;
		pixelSize = faceSize = 0;
		sizedMetrics = typeof(sizedMetrics).init;
		nextMetrics = 0;
	}

	bool hasGlyph(dchar codepoint)
	{
		return face !is null && FT_Get_Char_Index(face, cast(c_ulong) codepoint) != 0;
	}
	/// Borrowed FreeType face, sized to `pixelSize`, for the package's
	/// HarfBuzz adapter. Caller must release the referenced HB font before
	/// this Font is closed.
	package(pbengine) void* nativeFace()
	{
		return face is null || applySize() ? face : null;
	}

	uint glyphIndex(dchar codepoint)
	{
		return face is null ? 0 : FT_Get_Char_Index(face, cast(c_ulong) codepoint);
	}

	bool glyphByIndex(uint index, out GlyphView view)
	{
		return applySize() && FT_Load_Glyph(face, index, ftLoadRender) == 0
			&& readGlyphView(face, view);
	}
	/// Exact metrics from the first real FT_LOAD_RENDER for a glyph/size.
	/// Cache hits do not touch the face size or glyph slot. The rendered
	/// mask of a miss also fills the pixel cache used by `cachedGlyph`.
	bool measureGlyphByIndex(uint index, uint size, out GlyphMetrics result, bool cached = true)
	{
		if (face is null || !size || size > 512)
			return false;
		if (cached && glyphMetricsCache.lookup(index, size, result))
			return true;
		GlyphView view;
		if (!setSize(size) || !glyphByIndex(index, view))
			return false;
		result = GlyphMetrics(view.width, view.rows, view.left, view.top,
				view.advance64, !view.width || !view.rows
				|| (view.buffer !is null && view.pixelMode == 2 && view.numGrays == 256));
		if (cached) {
			glyphMetricsCache.store(index, size, result);
			glyphBitmaps.store(index, size, view);
		}
		return true;
	}

	bool measureGlyph(dchar cp, uint size, out GlyphMetrics result, bool cached = true)
	{
		return face !is null && measureGlyphByIndex(glyphIndex(cp), size, result, cached);
	}

	@property GlyphCacheStats glyphCacheStats() const
	{
		return glyphMetricsCache.stats;
	}

	@property GlyphCacheStats glyphBitmapStats() const
	{
		return glyphBitmaps.stats;
	}

	void clearGlyphCache()
	{
		glyphMetricsCache.dispose();
		glyphBitmaps.dispose();
	}

	bool glyph(dchar codepoint, out GlyphView view)
	{
		return applySize() && FT_Load_Char(face, cast(c_ulong) codepoint,
				ftLoadRender) == 0 && readGlyphView(face, view);
	}
	/// The same rendered glyph as `glyph` at the current size, kept in a
	/// bounded per-face pixel cache for repeated painting. The view borrows
	/// cache or FreeType memory until the next glyph call on this font.
	bool cachedGlyph(dchar codepoint, out GlyphView view)
	{
		if (face is null || !pixelSize)
			return false;
		const index = glyphIndex(codepoint);
		if (glyphBitmaps.lookup(index, pixelSize, view))
			return true;
		if (!glyphByIndex(index, view))
			return false;
		glyphBitmaps.store(index, pixelSize, view);
		return true;
	}
}

struct TextMetrics {
	int finalX, finalBaseline;
	uint lines, glyphs;
}

// Render UTF-8 horizontal text and explicit newlines, with simple glyph wrap.
// Future layout uses proper shaping and line breaks. Unsupported pixel modes
// are returned as failures rather than claiming they were rendered.
bool drawText(ref GraySurface surface, ref Font font, scope const(char)[] text, int x,
		int baseline, int right, ubyte shade, out TextMetrics result) nothrow @nogc
{
	if (!surface.valid || !font.pixelSize || x < 0 || baseline < 0 || right <= x
			|| right > cast(int) surface.width)
		return false;
	int pen = x, y = baseline;
	const lineHeight = cast(int)(font.pixelSize * 5 / 4);
	result.lines = 1;
	foreach (cp; Utf8Range(text)) {
		if (cp == '\r')
			continue;
		if (cp == '\n') {
			pen = x;
			if (y > int.max - lineHeight)
				return false;
			y += lineHeight;
			++result.lines;
			continue;
		}
		GlyphView g;
		if (!font.glyph(cp, g))
			return false;
		const advance = (g.advance64 + 32) / 64;
		if (advance < 0)
			return false;
		if (pen != x && cast(long) pen + advance > right) {
			pen = x;
			if (y > int.max - lineHeight)
				return false;
			y += lineHeight;
			++result.lines;
		}
		if (g.width && g.rows) {
			if (g.pixelMode != 2 || g.numGrays != 256
					|| !surface.blendMask(pen + g.left, y - g.top, g.width,
						g.rows, g.buffer, g.pitch, shade))
				return false;
		}
		pen += advance;
		++result.glyphs;
	}
	result.finalX = pen;
	result.finalBaseline = y;
	return true;
}
