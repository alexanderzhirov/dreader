/// Converts scalars and shaped glyphs into bounded layout tokens using the
/// exact rasterizer metrics of the selected font.
module pbengine.layout.glyph_measure;

package(pbengine.layout):

mixin template GlyphMeasuring() {
	import pbengine.font : GlyphMetrics;
	import pbengine.surface : maxSurfaceDimension;
	import pbengine.typography : ShapedGlyph;
	import pbengine.layout.types : LayoutError;
	import pbengine.layout.style : Style;
	import pbengine.layout.text : pixelCeil;
	import pbengine.layout.tokens : GlyphToken;
	import std.algorithm.comparison : max;

nothrow:
	/// Shifts a glyph's baseline (superscript/subscript) and widens the
	/// line extent it needs, so raised glyphs are not clipped.
	void raiseToken(ref GlyphToken token, int raise)
	{
		token.offsetY64 += raise * 64;
		if (raise > 0)
			token.ascent += raise;
		else
			token.descent -= raise;
	}

	bool measure(dchar cp, Style style, out GlyphToken token)
	{
		auto font = choose(style);
		GlyphMetrics g;
		if (!font.measureGlyph(cp, style.size, g, options.cacheGlyphMetrics)
				|| g.advance64 < 0 || g.advance64 > int.max - 32
				|| g.rows > maxSurfaceDimension || g.width > maxSurfaceDimension
				|| g.top < -16384 || g.top > 16384)
			return fail(LayoutError.font);
		if (!g.supportedBitmap)
			return fail(LayoutError.font);
		const upper = max(cast(int) style.size, g.top);
		const lower = max(cast(int) style.size / 4 + 2, cast(int) g.rows - g.top);
		token = GlyphToken(cp, font, style.size, style.shade,
				((g.advance64 + 32) / 64) * 64, upper, lower);
		token.fallback = activeFallback;
		token.linkNode = activeLink;
		token.bold = style.bold;
		token.italic = style.italic;
		token.strike = style.strike;
		token.underline = style.underline;
		if (style.raise)
			raiseToken(token, style.raise);
		return true;
	}

	bool measureShaped(ShapedGlyph glyph, dchar representative, Style style, out GlyphToken token)
	{
		auto font = choose(style);
		GlyphMetrics g;
		enum int maxPosition = cast(int) maxSurfaceDimension * 64;
		if (!font.measureGlyphByIndex(glyph.glyph, style.size, g,
				options.cacheGlyphMetrics) || glyph.advanceY64 != 0
				|| glyph.advanceX64 < -maxPosition || glyph.advanceX64 > maxPosition
				|| glyph.offsetX64 < -maxPosition || glyph.offsetX64 > maxPosition || glyph.offsetY64 < -maxPosition
				|| glyph.offsetY64 > maxPosition || g.rows > maxSurfaceDimension
				|| g.width > maxSurfaceDimension || g.top < -16384
				|| g.top > 16384 || !g.supportedBitmap)
			return fail(LayoutError.font);
		const upper = max(cast(int) style.size, pixelCeil(cast(long) g.top * 64 + glyph.offsetY64));
		const lower = max(cast(int) style.size / 4 + 2,
				pixelCeil((cast(long) g.rows - g.top) * 64 - glyph.offsetY64));
		token = GlyphToken(representative, font, style.size, style.shade,
				glyph.advanceX64, upper, lower);
		token.glyphIndex = glyph.glyph;
		token.indexed = true;
		token.offsetX64 = glyph.offsetX64;
		token.offsetY64 = glyph.offsetY64;
		token.unsafeBreak = glyph.unsafeToBreak;
		token.fallback = activeFallback;
		token.linkNode = activeLink;
		token.bold = style.bold;
		token.italic = style.italic;
		token.strike = style.strike;
		token.underline = style.underline;
		if (style.raise)
			raiseToken(token, style.raise);
		return true;
	}
}
