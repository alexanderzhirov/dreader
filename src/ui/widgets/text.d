/// Bounded UI text measurement and grayscale FreeType glyph painting.
/// No browser or layout dependency; screen controls use clipped native text.
module ui.widgets.text;

import pbengine.font : Font, GlyphMetrics, GlyphView, FontMetrics;
import pbengine.surface : GraySurface;
import ui.widgets.geometry : Rect;
import std.algorithm.comparison : min, max;
import std.utf : decode, UTFException;

enum TextAlign {
	left,
	center,
	right
}

private dchar nextScalar(scope const(char)[] text, ref size_t cursor)
{
	immutable start = cursor;
	try {
		return decode(text, cursor);
	} catch (UTFException) {
		cursor = start + 1;
		return '\uFFFD';
	}
}

private int advance(ref Font font, dchar cp) nothrow
{
	GlyphMetrics metrics;
	if (!font.measureGlyph(cp, font.pixelSize, metrics))
		return max(1, cast(int) font.pixelSize / 2);
	return max(0, (metrics.advance64 + 32) / 64);
}

private void paintGlyph(ref GraySurface surface, ref Font font, dchar cp, int pen,
		int baseline, Rect clip, ubyte shade, bool bold) nothrow
{
	GlyphView glyph;
	if (!font.glyph(cp, glyph) || glyph.pixelMode != 2 || glyph.numGrays != 256
			|| glyph.buffer is null || glyph.pitch == 0 || glyph.pitch == int.min)
		return;
	immutable stride = cast(uint)(glyph.pitch < 0 ? -glyph.pitch : glyph.pitch);
	if (stride < glyph.width)
		return;
	const bitmap = Rect(pen + glyph.left, baseline - glyph.top,
			cast(int) glyph.width, cast(int) glyph.rows);
	const visible = bitmap.intersect(clip);
	for (int y = visible.y; y < visible.bottom; ++y) {
		immutable uint row = cast(uint)(y - bitmap.y);
		immutable srcY = glyph.pitch < 0 ? glyph.rows - 1 - row : row;
		const buffer = glyph.buffer + cast(size_t) srcY * stride;
		for (int x = visible.x; x < visible.right; ++x) {
			immutable alpha = buffer[x - bitmap.x];
			if (alpha) {
				surface.blend(x, y, shade, alpha);
				if (bold && x + 1 < clip.right)
					surface.blend(x + 1, y, shade, alpha);
			}
		}
	}
}

private struct Line {
	dchar[] glyphs;
	int width;
}

private Line fitLine(ref Font font, scope const(char)[] text, int available,
		bool ellipsis, bool skipWhitespace = false)
{
	Line line;
	if (available <= 0)
		return line;
	size_t cursor;
	// Even an adversarial filename must not walk an unbounded run of
	// zero-advance combining marks while painting one line.
	while (cursor < text.length && line.glyphs.length < 4096) {
		const cp = nextScalar(text, cursor);
		if (cp == '\r')
			continue;
		if (cp == '\n') {
			cursor = text.length;
			break;
		}
		if (skipWhitespace && !line.glyphs.length && cp == ' ')
			continue;
		const step = advance(font, cp);
		if (step > available - line.width) {
			if (ellipsis) {
				const ellipsisWidth = advance(font, '…');
				while (line.glyphs.length && line.width + ellipsisWidth > available) {
					line.width -= advance(font, line.glyphs[$ - 1]);
					line.glyphs.length--;
				}
				if (ellipsisWidth <= available) {
					line.glyphs ~= '…';
					line.width += ellipsisWidth;
				}
			}
			break;
		}
		line.glyphs ~= cp;
		line.width += step;
	}
	return line;
}

private int lineBaseline(ref Font font, Rect box) nothrow
{
	FontMetrics metrics;
	if (font.metrics(metrics)) {
		const line = cast(int)((metrics.ascent64 + metrics.descent64 + 63) / 64);
		return box.y + max(0, (box.h - line) / 2) + cast(int)((metrics.ascent64 + 63) / 64);
	}
	return box.y + cast(int) font.pixelSize;
}

int textWidth(ref Font font, scope const(char)[] text)
{
	return fitLine(font, text, int.max / 2, false).width;
}

/// Single-line clipped drawing with explicit horizontal alignment.
void drawLine(ref GraySurface surface, ref Font font, Rect box,
		scope const(char)[] text, ubyte shade = 0,
		TextAlign alignment = TextAlign.left, bool bold = false, bool ellipsis = true)
{
	box = box.intersect(Rect(0, 0, cast(int) surface.width, cast(int) surface.height));
	if (box.empty || !text.length || !font.pixelSize)
		return;
	auto line = fitLine(font, text, box.w, ellipsis);
	int x = box.x;
	if (alignment == TextAlign.center)
		x += max(0, (box.w - line.width) / 2);
	else if (alignment == TextAlign.right)
		x += max(0, box.w - line.width);
	const baseline = lineBaseline(font, box);
	foreach (cp; line.glyphs) {
		paintGlyph(surface, font, cp, x, baseline, box, shade, bold);
		x += advance(font, cp);
	}
}

/// Wrap by Unicode scalar at most, with bounded rows, and return the number
/// of source bytes consumed so a code view can continue on a later viewport.
size_t drawWrapped(ref GraySurface surface, ref Font font, Rect box,
		scope const(char)[] text, int lineHeight, ubyte shade = 0, bool bold = false)
{
	if (box.empty || !font.pixelSize || lineHeight <= 0)
		return 0;
	size_t start, cursor, lastSpace;
	int lineWidth;
	int y = box.y;
	size_t scalars;
	while (cursor < text.length && y + lineHeight <= box.bottom) {
		const before = cursor;
		const cp = nextScalar(text, cursor);
		if (cp == '\r')
			continue;
		if (cp == '\n') {
			drawLine(surface, font, Rect(box.x, y, box.w, lineHeight),
					text[start .. before], shade, TextAlign.left, bold, false);
			start = cursor;
			lastSpace = 0;
			lineWidth = 0;
			scalars = 0;
			y += lineHeight;
			continue;
		}
		const width = advance(font, cp);
		if ((lineWidth && lineWidth + width > box.w) || scalars >= 4096) {
			size_t split = lastSpace > start ? lastSpace : before;
			if (split == start)
				split = cursor;
			drawLine(surface, font, Rect(box.x, y, box.w, lineHeight),
					text[start .. split], shade, TextAlign.left, bold, false);
			y += lineHeight;
			start = cursor = split;
			while (cursor < text.length && text[cursor] == ' ')
				++cursor;
			start = cursor;
			lineWidth = 0;
			lastSpace = 0;
			scalars = 0;
			continue;
		}
		if (cp == ' ')
			lastSpace = cursor;
		lineWidth += width;
		++scalars;
	}
	if (y + lineHeight <= box.bottom && cursor > start) {
		drawLine(surface, font, Rect(box.x, y, box.w, lineHeight),
				text[start .. cursor], shade, TextAlign.left, bold, true);
		return cursor;
	}
	return start;
}
