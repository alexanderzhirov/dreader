// Honest source-only placeholder and viewport-clipped bitmap composition.
module dreader.media.paint;

import pbengine.surface : GraySurface;
import pbengine.font : Font, drawText, TextMetrics;
import pbengine.layout : LayoutObjectBox;
import core.stdc.string : memcpy;
import std.algorithm.comparison : min, max;

private const(char)[] snippet(const(char)[] text) pure nothrow @nogc @safe
{
	const limit = min(text.length, cast(size_t) 480);
	size_t end = 0, lines = 0;
	while (end < limit) {
		if (text[end++] == '\n' && ++lines == 7)
			break;
	}
	// Stop at a complete UTF-8 scalar when byte limit bisects a character.
	while (end < text.length && end && (cast(ubyte) text[end] & 0xc0) == 0x80)
		--end;
	return text[0 .. end];
}

bool placeholder(ref GraySurface block, ref Font regular, Font* mono,
		const(char)[] label, const(char)[] source) nothrow @nogc
{
	block.clear(247);
	const int w = cast(int) block.width, h = cast(int) block.height;
	block.fillRect(0, 0, w, 2, 130);
	block.fillRect(0, h - 2, w, 2, 130);
	block.fillRect(0, 0, 2, h, 130);
	block.fillRect(w - 2, 0, 2, h, 130);
	const old = regular.pixelSize;
	scope (exit)
		regular.setSize(old);
	const pad = w >= 100 ? 24 : 6;
	if (!regular.setSize(30))
		return false;
	TextMetrics labelMetrics;
	if (!drawText(block, regular, label, pad, 52, w - pad, 50, labelMetrics))
		return false;
	if (!source.length || mono is null)
		return true;
	const oldMono = mono.pixelSize;
	scope (exit)
		mono.setSize(oldMono);
	if (!mono.setSize(24))
		return false;
	TextMetrics sourceMetrics;
	const baseline = max(102, labelMetrics.finalBaseline + 44);
	block.fillRect(pad, baseline - 34, w - 2 * pad, 1, 200);
	if (!drawText(block, *mono, snippet(source), pad, baseline, w - pad, 90, sourceMetrics))
		return false;
	if (source.length > snippet(source).length && sourceMetrics.finalBaseline + 36 < h - 12) {
		TextMetrics skipped;
		if (!drawText(block, *mono, "…", pad,
				sourceMetrics.finalBaseline + 36, w - pad, 90, skipped))
			return false;
	}
	return true;
}

// Copy only rows intersecting the viewport and the allocated block; no
// drawing can leak into the text around the object.
bool compositePixels(const(ubyte)[] pixels, uint width, uint height,
		const ref LayoutObjectBox box, ref GraySurface surface) nothrow @nogc
{
	if (cast(ulong) width * height != pixels.length)
		return false;
	return compositePixelsChunk(0, pixels, width, height, box, surface);
}

/// Copy a contiguous portion of the logical tightly-packed grayscale
/// raster into the visible page. Inflate chunk boundaries may bisect rows.
bool compositePixelsChunk(size_t offset, scope const(ubyte)[] pixels, uint width,
		uint height, const ref LayoutObjectBox box, ref GraySurface surface) nothrow @nogc
{
	const ulong total = cast(ulong) width * height;
	if (!width || !height || total > size_t.max || offset > total
			|| pixels.length > total - offset || box.x < 0
			|| cast(uint) box.x > surface.width
			|| box.width > surface.width - cast(uint) box.x || box.width != width
			|| box.height != height || box.visibleTop > surface.height
			|| box.visibleHeight > surface.height - box.visibleTop)
		return false;
	const long sourceTop = cast(long) box.visibleTop - box.y;
	if (sourceTop < 0 || sourceTop > height || box.visibleHeight > height - sourceTop)
		return false;
	const visibleBegin = cast(size_t) sourceTop * width;
	const visibleEnd = visibleBegin + cast(size_t) box.visibleHeight * width;
	const begin = max(offset, visibleBegin);
	const end = min(offset + pixels.length, visibleEnd);
	if (begin >= end)
		return true;
	const row = (begin - visibleBegin) / width;
	size_t column = (begin - visibleBegin) % width;
	auto src = pixels.ptr + (begin - offset);
	auto dst = surface.pixels.ptr + (
			cast(size_t) box.visibleTop + row) * surface.width + cast(size_t) box.x + column;
	size_t remaining = end - begin;
	// Compute division/remainder once per inflate chunk, not per row.
	// After the first (possibly partial) row, move by framebuffer stride.
	while (remaining) {
		const count = min(width - column, remaining);
		memcpy(dst, src, count);
		remaining -= count;
		if (!remaining)
			break;
		src += count;
		dst += surface.width - column;
		column = 0;
	}
	return true;
}

bool composite(const ref GraySurface block, const ref LayoutObjectBox box, ref GraySurface surface) nothrow @nogc
{
	return compositePixels(block.pixels, block.width, block.height, box, surface);
}
