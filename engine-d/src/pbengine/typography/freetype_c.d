// Narrow ABI for independent FreeType. Prefixes of its public, read-only
// records are borrowed, never created, copied, resized or freed here.
// Nothing depends on FreeType's private driver/size/slot fields.
module pbengine.typography.freetype_c;

import core.stdc.config : c_long, c_ulong;

package(pbengine):

alias FtPos = c_long;
alias FtFixed = c_long;

struct FtLibrary;
struct FtBitmapSize;
struct FtCharMap;

extern (C) alias FtFinalizer = void function(void*) nothrow @nogc;
struct FtGeneric {
	void* data;
	FtFinalizer finalizer;
}

struct FtVector {
	FtPos x, y;
}

struct FtBox {
	FtPos xMin, yMin, xMax, yMax;
}

struct FtBitmap {
	uint rows, width;
	int pitch;
	ubyte* buffer;
	ushort numGrays;
	ubyte pixelMode, paletteMode;
	void* palette;
}

struct FtGlyphMetrics {
	FtPos width, height, horiBearingX, horiBearingY, horiAdvance;
	FtPos vertBearingX, vertBearingY, vertAdvance;
}

struct FtSizeMetrics {
	ushort xPpem, yPpem;
	FtFixed xScale, yScale;
	FtPos ascender, descender, height, maxAdvance;
}

struct FtSize {
	FtFace* face;
	FtGeneric generic;
	FtSizeMetrics metrics;
	// End of public prefix (the following internal pointer is not used).
}

struct FtGlyphSlot {
	FtLibrary* library;
	FtFace* face;
	FtGlyphSlot* next;
	uint glyphIndex;
	FtGeneric generic;
	FtGlyphMetrics metrics;
	FtFixed linearHoriAdvance, linearVertAdvance;
	FtVector advance;
	uint format;
	FtBitmap bitmap;
	int bitmapLeft, bitmapTop;
	// Outline and the remaining slot fields are not read by the engine.
}

struct FtFace {
	c_long numFaces, faceIndex, faceFlags, styleFlags, numGlyphs;
	char* familyName;
	char* styleName;
	int numFixedSizes;
	FtBitmapSize* availableSizes;
	int numCharmaps;
	FtCharMap** charmaps;
	FtGeneric generic;
	FtBox bbox;
	ushort unitsPerEm;
	short ascender, descender, height, maxAdvanceWidth, maxAdvanceHeight;
	short underlinePosition, underlineThickness;
	FtGlyphSlot* glyph;
	FtSize* size;
	// Remaining public charmap field and private fields are not needed.
}

enum int ftLoadDefault = 0, ftLoadRender = 1 << 2;

extern (C) nothrow @nogc {
	int FT_Init_FreeType(FtLibrary**);
	int FT_Done_FreeType(FtLibrary*);
	int FT_New_Face(FtLibrary*, const(char)* path, c_long faceIndex, FtFace**);
	int FT_Done_Face(FtFace*);
	int FT_Set_Pixel_Sizes(FtFace*, uint pixelWidth, uint pixelHeight);
	int FT_Load_Char(FtFace*, c_ulong codepoint, int flags);
	int FT_Load_Glyph(FtFace*, uint glyphIndex, int flags);
	uint FT_Get_Char_Index(FtFace*, c_ulong codepoint);
}

// Verify the borrowed public prefixes for the only supported Linux ABIs.
// tests/freetype_abi_probe.c independently compares these offsets with the
// real headers used by the host and ARM SDK.
static assert(c_long.sizeof == (void*).sizeof && (c_long.sizeof == 4
		|| c_long.sizeof == 8), "Unsupported FreeType ABI (requires Linux ILP32 or LP64)");
static if (c_long.sizeof == 4) {
	static assert(FtFace.glyph.offsetof == 84 && FtFace.size.offsetof == 88 && FtFace.sizeof == 92);
	static assert(FtGlyphSlot.metrics.offsetof == 24 && FtGlyphSlot.advance.offsetof == 64
			&& FtGlyphSlot.bitmap.offsetof == 76 && FtGlyphSlot.bitmapLeft.offsetof == 100
			&& FtGlyphSlot.bitmapTop.offsetof == 104 && FtGlyphSlot.sizeof == 108);
	static assert(FtSize.metrics.offsetof == 12 && FtSize.sizeof == 40);
	static assert(FtBitmap.buffer.offsetof == 12 && FtBitmap.numGrays.offsetof == 16
			&& FtBitmap.pixelMode.offsetof == 18 && FtBitmap.sizeof == 24);
	static assert(FtSizeMetrics.ascender.offsetof == 12 && FtSizeMetrics.sizeof == 28);
} else {
	static assert(FtFace.glyph.offsetof == 152 && FtFace.size.offsetof == 160 && FtFace.sizeof
			== 168);
	static assert(FtGlyphSlot.metrics.offsetof == 48 && FtGlyphSlot.advance.offsetof == 128
			&& FtGlyphSlot.bitmap.offsetof == 152 && FtGlyphSlot.bitmapLeft.offsetof == 192
			&& FtGlyphSlot.bitmapTop.offsetof == 196 && FtGlyphSlot.sizeof == 200);
	static assert(FtSize.metrics.offsetof == 24 && FtSize.sizeof == 80);
	static assert(FtBitmap.buffer.offsetof == 16 && FtBitmap.numGrays.offsetof == 24
			&& FtBitmap.pixelMode.offsetof == 26 && FtBitmap.sizeof == 40);
	static assert(FtSizeMetrics.ascender.offsetof == 24 && FtSizeMetrics.sizeof == 56);
}
