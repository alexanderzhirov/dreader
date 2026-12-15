// The engine-facing views contain no FreeType ABI types. The glyph buffer is
// borrowed until another glyph/size load or face destruction, not copied.
module pbengine.typography.freetype_views;

import pbengine.typography.freetype_c;

struct GlyphView {
	const(ubyte)* buffer;
	uint width, rows;
	int pitch, left, top, advance64;
	uint pixelMode, numGrays;
}

static assert(GlyphView.sizeof == (void*).sizeof + 32);

/// Current hinted metrics in 26.6 pixels. Descent is positive below the
/// baseline. Zero xHeight explicitly denotes an unavailable glyph metric.
struct FontMetrics {
	int ascent64, descent64, lineHeight64, xHeight64;
pure nothrow @nogc @safe:
	@property double ascent() const
	{
		return ascent64 / 64.0;
	}

	@property double descent() const
	{
		return descent64 / 64.0;
	}

	@property double lineHeight() const
	{
		return lineHeight64 / 64.0;
	}

	@property double xHeight() const
	{
		return xHeight64 / 64.0;
	}
}

static assert(FontMetrics.sizeof == 16);

package(pbengine):

// Font.glyph/glyphByIndex initialize their public out value. A ref here
// avoids a second clearing of that view on each successful glyph load.
bool readGlyphView(scope const(FtFace)* face, ref GlyphView result) nothrow @nogc
{
	if (face is null || face.glyph is null)
		return false;
	const slot = face.glyph;
	static if (FtPos.sizeof > int.sizeof) {
		// Engine coordinates are signed 32-bit; reject an unrepresentable
		// advance rather than narrowing a host FT_Pos silently.
		if (slot.advance.x < int.min || slot.advance.x > int.max)
			return false;
	}
	with (slot.bitmap) {
		result = GlyphView(buffer, width, rows, pitch, slot.bitmapLeft,
				slot.bitmapTop, cast(int) slot.advance.x, pixelMode, numGrays);
	}
	return true;
}

bool readFontMetrics(FtFace* face, ref FontMetrics result) nothrow @nogc
{
	if (face is null || face.size is null)
		return false;
	const ref m = face.size.metrics;
	if (m.ascender < 0 || m.ascender > int.max || m.descender > 0
			|| m.descender < -int.max || m.height < 0 || m.height > int.max
			|| (!m.ascender && !m.descender))
		return false;
	result = FontMetrics(cast(int) m.ascender, cast(int)-m.descender, cast(int) m.height, 0);
	// An absent Latin x is not the .notdef glyph. Loading it uses the
	// existing slot: callers cache this once per configured pixel size.
	if (FT_Get_Char_Index(face, 'x') && FT_Load_Char(face, 'x',
			ftLoadDefault) == 0 && face.glyph !is null) {
		const bearing = face.glyph.metrics.horiBearingY;
		if (bearing > 0 && bearing <= int.max)
			result.xHeight64 = cast(int) bearing;
	}
	return true;
}
