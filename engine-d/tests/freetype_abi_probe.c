/* Test oracle only, never linked into the reader or render worker.
 * Compare the D public prefixes with the headers of the actual FreeType
 * build on each ABI, and check live read-only views of library-owned data. */
#include <stddef.h>
#include <stdint.h>
#include <ft2build.h>
#include FT_FREETYPE_H

#define S(T) sizeof(T), _Alignof(T)
#define O(T,F) offsetof(T,F)

const size_t *pb740_ft_header_layout(size_t *count)
{
    static const size_t values[] = {
        sizeof(FT_Long), sizeof(FT_ULong), sizeof(FT_Pos), sizeof(FT_Fixed),
        sizeof(FT_Int), sizeof(FT_UInt), sizeof(FT_Short), sizeof(FT_UShort),
        sizeof(FT_Glyph_Format),
        S(FT_Generic), O(FT_Generic,data), O(FT_Generic,finalizer),
        S(FT_Vector), O(FT_Vector,y),
        S(FT_BBox), O(FT_BBox,yMax),
        S(FT_Bitmap), O(FT_Bitmap,rows), O(FT_Bitmap,width),
        O(FT_Bitmap,pitch), O(FT_Bitmap,buffer), O(FT_Bitmap,num_grays),
        O(FT_Bitmap,pixel_mode), O(FT_Bitmap,palette_mode), O(FT_Bitmap,palette),
        S(FT_Glyph_Metrics), O(FT_Glyph_Metrics,horiBearingY),
        S(FT_Size_Metrics), O(FT_Size_Metrics,x_ppem), O(FT_Size_Metrics,y_ppem),
        O(FT_Size_Metrics,x_scale), O(FT_Size_Metrics,y_scale),
        O(FT_Size_Metrics,ascender), O(FT_Size_Metrics,descender),
        O(FT_Size_Metrics,height), O(FT_Size_Metrics,max_advance),
        /* Prefix sizes match the next public/private field offset. */
        O(FT_FaceRec,charmap), _Alignof(FT_FaceRec),
        O(FT_FaceRec,family_name), O(FT_FaceRec,style_name),
        O(FT_FaceRec,num_fixed_sizes), O(FT_FaceRec,available_sizes),
        O(FT_FaceRec,num_charmaps), O(FT_FaceRec,charmaps),
        O(FT_FaceRec,generic), O(FT_FaceRec,bbox), O(FT_FaceRec,units_per_EM),
        O(FT_FaceRec,glyph), O(FT_FaceRec,size),
        O(FT_GlyphSlotRec,outline), _Alignof(FT_GlyphSlotRec),
        O(FT_GlyphSlotRec,glyph_index), O(FT_GlyphSlotRec,generic),
        O(FT_GlyphSlotRec,metrics), O(FT_GlyphSlotRec,linearHoriAdvance),
        O(FT_GlyphSlotRec,linearVertAdvance), O(FT_GlyphSlotRec,advance),
        O(FT_GlyphSlotRec,format), O(FT_GlyphSlotRec,bitmap),
        O(FT_GlyphSlotRec,bitmap_left), O(FT_GlyphSlotRec,bitmap_top),
        O(FT_SizeRec,internal), _Alignof(FT_SizeRec),
        O(FT_SizeRec,generic), O(FT_SizeRec,metrics),
        FT_LOAD_DEFAULT, FT_LOAD_RENDER
    };
    *count = sizeof(values) / sizeof(values[0]);
    return values;
}

int pb740_ft_header_glyph(FT_Face face, size_t result[9])
{
    if (!face || !face->glyph)
        return 0;
    FT_GlyphSlot slot = face->glyph;
    result[0] = (uintptr_t)slot->bitmap.buffer;
    result[1] = slot->bitmap.width;
    result[2] = slot->bitmap.rows;
    result[3] = (size_t)slot->bitmap.pitch;
    result[4] = (size_t)slot->bitmap_left;
    result[5] = (size_t)slot->bitmap_top;
    result[6] = (size_t)slot->advance.x;
    result[7] = slot->bitmap.pixel_mode;
    result[8] = slot->bitmap.num_grays;
    return 1;
}

int pb740_ft_header_metrics(FT_Face face, int result[4])
{
    if (!face || !face->size)
        return 0;
    FT_Size_Metrics m = face->size->metrics;
    result[0] = (int)m.ascender;
    result[1] = (int)-m.descender;
    result[2] = (int)m.height;
    result[3] = 0;
    if (FT_Get_Char_Index(face, 'x') &&
        !FT_Load_Char(face, 'x', FT_LOAD_DEFAULT) &&
        face->glyph && face->glyph->metrics.horiBearingY > 0 &&
        face->glyph->metrics.horiBearingY <= INT32_MAX)
        result[3] = (int)face->glyph->metrics.horiBearingY;
    return 1;
}
