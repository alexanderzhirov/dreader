// Test uses the narrow internal package API, including the face borrowed by
// HarfBuzz. The C oracle is compiled with the real target headers.
module pbengine.freetype_abi_test;

import core.stdc.config : c_long, c_ulong;
import core.stdc.stdio : printf, puts;
import pbengine.font : Font, GlyphView, FontMetrics;
import pbengine.typography.freetype_c;

private extern (C) nothrow @nogc {
	const(size_t)* pb740_ft_header_layout(size_t*);
	int pb740_ft_header_glyph(void*, size_t*);
	int pb740_ft_header_metrics(void*, int*);
}

private bool layoutMatches()
{
	static immutable size_t[] local = [
		c_long.sizeof, c_ulong.sizeof, FtPos.sizeof, FtFixed.sizeof,
		int.sizeof, uint.sizeof, short.sizeof, ushort.sizeof, uint.sizeof,
		FtGeneric.sizeof, FtGeneric.alignof, FtGeneric.data.offsetof,
		FtGeneric.finalizer.offsetof, FtVector.sizeof, FtVector.alignof,
		FtVector.y.offsetof, FtBox.sizeof, FtBox.alignof, FtBox.yMax.offsetof,
		FtBitmap.sizeof, FtBitmap.alignof, FtBitmap.rows.offsetof,
		FtBitmap.width.offsetof, FtBitmap.pitch.offsetof, FtBitmap.buffer.offsetof,
		FtBitmap.numGrays.offsetof, FtBitmap.pixelMode.offsetof,
		FtBitmap.paletteMode.offsetof, FtBitmap.palette.offsetof,
		FtGlyphMetrics.sizeof, FtGlyphMetrics.alignof,
		FtGlyphMetrics.horiBearingY.offsetof, FtSizeMetrics.sizeof,
		FtSizeMetrics.alignof, FtSizeMetrics.xPpem.offsetof,
		FtSizeMetrics.yPpem.offsetof, FtSizeMetrics.xScale.offsetof,
		FtSizeMetrics.yScale.offsetof, FtSizeMetrics.ascender.offsetof,
		FtSizeMetrics.descender.offsetof, FtSizeMetrics.height.offsetof,
		FtSizeMetrics.maxAdvance.offsetof, FtFace.sizeof, FtFace.alignof,
		FtFace.familyName.offsetof, FtFace.styleName.offsetof,
		FtFace.numFixedSizes.offsetof, FtFace.availableSizes.offsetof,
		FtFace.numCharmaps.offsetof, FtFace.charmaps.offsetof,
		FtFace.generic.offsetof, FtFace.bbox.offsetof, FtFace.unitsPerEm.offsetof,
		FtFace.glyph.offsetof, FtFace.size.offsetof, FtGlyphSlot.sizeof,
		FtGlyphSlot.alignof, FtGlyphSlot.glyphIndex.offsetof,
		FtGlyphSlot.generic.offsetof, FtGlyphSlot.metrics.offsetof,
		FtGlyphSlot.linearHoriAdvance.offsetof,
		FtGlyphSlot.linearVertAdvance.offsetof, FtGlyphSlot.advance.offsetof,
		FtGlyphSlot.format.offsetof, FtGlyphSlot.bitmap.offsetof,
		FtGlyphSlot.bitmapLeft.offsetof, FtGlyphSlot.bitmapTop.offsetof,
		FtSize.sizeof, FtSize.alignof, FtSize.generic.offsetof,
		FtSize.metrics.offsetof, ftLoadDefault, ftLoadRender
	];
	size_t count;
	auto header = pb740_ft_header_layout(&count);
	if (!header || count != local.length)
		return false;
	foreach (i, value; local) {
		if (value != header[i]) {
			printf("FAIL FreeType ABI check %zu D=%zu C=%zu\n", i, value, header[i]);
			return false;
		}
	}
	printf("PASS FreeType header ABI checks=%zu pointer=%zu FT_Pos=%zu\n",
			count, (void*).sizeof, FtPos.sizeof);
	return true;
}

private bool glyphMatches(ref Font font, ref const GlyphView view)
{
	size_t[9] expected;
	if (!pb740_ft_header_glyph(font.nativeFace, expected.ptr))
		return false;
	const size_t[9] actual = [
		cast(size_t) view.buffer, view.width, view.rows, cast(size_t) view.pitch,
		cast(size_t) view.left, cast(size_t) view.top,
		cast(size_t) view.advance64, view.pixelMode, view.numGrays
	];
	foreach (i, value; actual) {
		if (value != expected[i]) {
			printf("FAIL FreeType glyph field %zu D=%zu C=%zu\n", i, value, expected[i]);
			return false;
		}
	}
	return true;
}

private bool exercise(const(char)* path, ref uint glyphChecks, ref uint metricChecks)
{
	Font font;
	if (!font.open(path, 30))
		return false;
	static immutable uint[] sizes = [1, 13, 30, 64, 512];
	static immutable dchar[] points = ['A', 'x', 'ж', ' ', 0x3001, 0x1F642];
	foreach (size; sizes) {
		FontMetrics metrics;
		int[4] expected;
		if (!font.setSize(size) || !font.metrics(metrics)
				|| !pb740_ft_header_metrics(font.nativeFace, expected.ptr))
			return false;
		if (metrics.ascent64 != expected[0] || metrics.descent64 != expected[1]
				|| metrics.lineHeight64 != expected[2] || metrics.xHeight64 != expected[3]) {
			printf("FAIL FreeType size metrics size=%u\n", size);
			return false;
		}
		++metricChecks;
		foreach (cp; points) {
			GlyphView view;
			if (!font.glyph(cp, view) || !glyphMatches(font, view))
				return false;
			++glyphChecks;
			if (!font.glyphByIndex(font.glyphIndex(cp), view) || !glyphMatches(font, view))
				return false;
			++glyphChecks;
		}
	}
	font.close();
	GlyphView view;
	FontMetrics metrics;
	return !font.glyph('A', view) && !font.metrics(metrics) && !font.setSize(12);
}

private int run(int argc, char** argv)
{
	if (argc != 3) {
		puts("usage: freetype_abi_test REGULAR.ttf MONO.ttf");
		return 2;
	}
	uint glyphChecks, metricChecks;
	if (!layoutMatches() || !exercise(argv[1], glyphChecks, metricChecks)
			|| !exercise(argv[2], glyphChecks, metricChecks)) {
		puts("FAIL FreeType ABI and live glyph/metric views");
		return 1;
	}
	printf("PASS FreeType live glyph views=%u font metrics=%u (two fonts, five sizes)\n",
			glyphChecks, metricChecks);
	return 0;
}

int main(string[] args)
{
	import std.string : toStringz;

	auto argv = new char*[args.length + 1];
	foreach (i, arg; args)
		argv[i] = cast(char*) arg.toStringz();
	return run(cast(int) args.length, argv.ptr);
}
