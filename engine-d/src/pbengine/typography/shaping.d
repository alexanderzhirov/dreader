// Single-owner reusable HarfBuzz buffer and referenced FreeType font.
// Real horizontal LTR shaping: glyph index, source cluster, 26.6 metrics.
module pbengine.typography.shaping;
import pbengine.font : Font;
import pbengine.typography.harfbuzz_c;

alias Script = uint;
private enum uint tag(char a, char b, char c, char d) = (cast(uint) a << 24) | (
			cast(uint) b << 16) | (cast(uint) c << 8) | cast(uint) d;
enum Script scriptLatin = tag!('L', 'a', 't', 'n'), scriptCyrillic = tag!('C',
			'y', 'r', 'l'), scriptCommon = tag!('Z', 'y', 'y', 'y'),
		scriptInherited = tag!('Z', 'i', 'n', 'h'), scriptUnknown = tag!('Z', 'z', 'z', 'z');
enum size_t maxShapingInput = 8192, maxShapingGlyphs = 32768, maxShapingBytes = 32768;

Script scriptOf(dchar codepoint) nothrow @nogc
{
	return hb_unicode_script(hb_unicode_funcs_get_default(), cast(uint) codepoint);
}

bool neutralScript(Script script) pure nothrow @nogc @safe
{
	return !script || script == scriptCommon || script == scriptInherited || script == scriptUnknown;
}

bool rightToLeftScript(Script script) nothrow @nogc
{
	return hb_script_get_horizontal_direction(script) == hbDirectionRtl;
}

struct ShapingScalar {
	dchar codepoint;
	uint cluster;
}

struct ShapedGlyph {
	uint glyph, cluster;
	int advanceX64, advanceY64, offsetX64, offsetY64;
	bool unsafeToBreak;
}
/// Borrowed view valid until the next operation/disposal of its TextShaper.
struct ShapedRun {
	private const(HbGlyphInfo)* infos;
	private const(HbGlyphPosition)* positions;
	private uint count;
nothrow @nogc:
	@property size_t length() const
	{
		return count;
	}

	ShapedGlyph opIndex(size_t index) const
	{
		assert(index < count);
		auto i = infos + index;
		auto p = positions + index;
		return ShapedGlyph(i.codepoint, i.cluster, p.xAdvance, p.yAdvance,
				p.xOffset, p.yOffset, (hb_glyph_info_get_glyph_flags(i) & hbUnsafeBreak) != 0);
	}
}

struct TextShaper {
	private HbBuffer* buffer;
	private HbFont* hbFont;
	private void* ftFace;
	private uint size;
	@disable this(this);
	~this() nothrow @nogc
	{
		dispose();
	}

nothrow @nogc:
	void dispose()
	{
		if (hbFont !is null)
			hb_font_destroy(hbFont);
		if (buffer !is null)
			hb_buffer_destroy(buffer);
		hbFont = null;
		buffer = null;
		ftFace = null;
		size = 0;
	}

	private bool prepare(ref Font font, Script script)
	{
		if (!font.pixelSize || font.nativeFace is null || rightToLeftScript(script))
			return false;
		if (buffer is null)
			buffer = hb_buffer_create();
		if (buffer is null || !hb_buffer_allocation_successful(buffer))
			return false;
		if (ftFace != font.nativeFace || hbFont is null) {
			if (hbFont !is null)
				hb_font_destroy(hbFont);
			hbFont = null;
			ftFace = null;
			size = 0;
			auto p = hb_ft_font_create_referenced(font.nativeFace);
			if (p is null || p == hb_font_get_empty())
				return false;
			hbFont = p;
			ftFace = font.nativeFace;
			hb_ft_font_set_load_flags(hbFont, 0); // FT_LOAD_DEFAULT, as glyph rasterization
		}
		if (size != font.pixelSize) {
			hb_ft_font_changed(hbFont);
			size = font.pixelSize;
		}
		hb_buffer_reset(buffer);
		hb_buffer_set_content_type(buffer, hbContentUnicode);
		hb_buffer_set_direction(buffer, hbDirectionLtr);
		hb_buffer_set_script(buffer, script ? script : scriptCommon);
		hb_buffer_set_language(buffer, hb_language_from_string("und", -1));
		hb_buffer_set_cluster_level(buffer, hbMonotoneGraphemes);
		hb_buffer_set_flags(buffer, hbBeginningEnd);
		return hb_buffer_allocation_successful(buffer) != 0;
	}

	private bool finish(out ShapedRun run)
	{
		if (!hb_buffer_allocation_successful(buffer))
			return false;
		hb_shape(hbFont, buffer, null, 0); // default OpenType features (kern, liga, mark, etc.)
		if (!hb_buffer_allocation_successful(buffer))
			return false;
		uint count, positionCount;
		auto info = hb_buffer_get_glyph_infos(buffer, &count);
		auto position = hb_buffer_get_glyph_positions(buffer, &positionCount);
		if (count != positionCount || count > maxShapingGlyphs || (count && (!info || !position)))
			return false;
		run = ShapedRun(info, position, count);
		return true;
	}
	/// Custom monotone logical source indices, e.g. UTF-8 byte offsets or
	/// the layout's scalar indices for the current text node.
	bool shape(ref Font font, const(ShapingScalar)[] input, Script script, out ShapedRun run)
	{
		if (!input.length || input.length > maxShapingInput || !prepare(font, script))
			return false;
		uint previous;
		foreach (i, s; input) {
			if (s.codepoint > 0x10FFFF || (s.codepoint >= 0xD800
					&& s.codepoint <= 0xDFFF) || (i && s.cluster <= previous))
				return false;
			previous = s.cluster;
			hb_buffer_add(buffer, cast(uint) s.codepoint, s.cluster);
		}
		return finish(run);
	}
	/// UTF-8 byte clusters from HB's UTF-8 input path. Intended for the
	/// native layout/test caller's already validated UTF-8 text.
	bool shapeUtf8(ref Font font, const(char)[] input, Script script, out ShapedRun run)
	{
		if (!input.length || input.length > maxShapingBytes || !prepare(font, script))
			return false;
		hb_buffer_add_utf8(buffer, input.ptr, cast(int) input.length, 0, cast(int) input.length);
		return finish(run);
	}
}
