// Narrow, independent stable HarfBuzz C ABI (10.2.0 pinned static build).
// No C++ implementation or language runtime is exposed to the D engine.
module pbengine.typography.harfbuzz_c;
package:
struct HbFont;
struct HbBuffer;
struct HbUnicode;
struct HbGlyphInfo {
	uint codepoint, mask, cluster, var1, var2;
}

struct HbGlyphPosition {
	int xAdvance, yAdvance, xOffset, yOffset;
	uint reserved;
}

static assert(HbGlyphInfo.sizeof == 20 && HbGlyphPosition.sizeof == 20);
enum int hbDirectionLtr = 4, hbDirectionRtl = 5, hbContentUnicode = 1;
enum uint hbMonotoneGraphemes = 0, hbBeginningEnd = 3, hbUnsafeBreak = 1;
extern (C) nothrow @nogc {
	HbBuffer* hb_buffer_create();
	void hb_buffer_destroy(HbBuffer*);
	void hb_buffer_reset(HbBuffer*);
	int hb_buffer_allocation_successful(const(HbBuffer)*);
	void hb_buffer_set_content_type(HbBuffer*, int);
	void hb_buffer_set_direction(HbBuffer*, int);
	void hb_buffer_set_script(HbBuffer*, uint);
	void hb_buffer_set_language(HbBuffer*, const(void)*);
	void hb_buffer_set_cluster_level(HbBuffer*, uint);
	void hb_buffer_set_flags(HbBuffer*, uint);
	void hb_buffer_add(HbBuffer*, uint codepoint, uint cluster);
	void hb_buffer_add_utf8(HbBuffer*, const(char)*, int, uint, int);
	const(HbGlyphInfo)* hb_buffer_get_glyph_infos(HbBuffer*, uint*);
	const(HbGlyphPosition)* hb_buffer_get_glyph_positions(HbBuffer*, uint*);
	uint hb_glyph_info_get_glyph_flags(const(HbGlyphInfo)*);
	HbFont* hb_ft_font_create_referenced(void* ftFace);
	void hb_ft_font_changed(HbFont*);
	void hb_ft_font_set_load_flags(HbFont*, int);
	HbFont* hb_font_get_empty();
	void hb_font_destroy(HbFont*);
	void hb_shape(HbFont*, HbBuffer*, const(void)* features, uint featureCount);
	const(void)* hb_language_from_string(const(char)*, int);
	HbUnicode* hb_unicode_funcs_get_default();
	uint hb_unicode_script(HbUnicode*, uint);
	int hb_script_get_horizontal_direction(uint);
}
