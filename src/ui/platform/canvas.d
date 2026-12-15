/// Verify the vendor's screen blit against InkView's public icanvas
/// descriptor. Access is restricted to the default, full, 8-bit canvas
/// obtained by the caller after SetCanvas(null).
module ui.platform.canvas;

import ui.platform.abi : InkCanvas;
import core.stdc.string : memcmp, memcpy;

enum canvasUnavailable = -2;
enum canvasExact = -1;

package(ui.platform) bool fullGrayCanvas(const(InkCanvas)* c, const(ubyte)[] frame, uint w, uint h) @nogc nothrow
{
	// Dimensions and row count are deliberately bounded independently of
	// the SDK descriptor; a malformed geometry cannot produce an oversized
	// write. The mapping itself is owned by InkView, not DReader.
	if (c is null || cast(size_t) c < 4096 || !w || !h || w > 8192 || h > 8192
			|| cast(ulong) w * h != frame.length || c.width != w || c.height != h
			|| c.depth != 8 || c.scanline < cast(int) w
			|| c.scanline > cast(int) w + 4096 || c.clipx1 != 0 || c.clipy1 != 0
			|| c.clipx2 != cast(int) w - 1 || c.clipy2 != cast(int) h - 1
			|| c.addr is null || cast(size_t) c.addr < 4096)
		return false;
	const bytes = cast(ulong) c.scanline * h;
	return bytes <= 64 * 1024 * 1024 && cast(size_t) c.addr <= size_t.max - cast(size_t) bytes;
}

/// Return the first differing logical scanline, canvasExact if all
/// match, canvasUnavailable for unsafe/nonmatching descriptors.
/// Ignore physical padding between rows.
package(ui.platform) int firstCanvasMismatch(const(InkCanvas)* c, const(ubyte)[] frame,
		uint w, uint h) @nogc nothrow
{
	if (!fullGrayCanvas(c, frame, w, h))
		return canvasUnavailable;
	foreach (uint y; 0 .. h) {
		if (memcmp(c.addr + cast(size_t) y * c.scanline, frame.ptr + cast(size_t) y * w, w) != 0)
			return cast(int) y;
	}
	return canvasExact;
}

/// A narrowly scoped fallback for a demonstrably wrong DrawBitmap
/// result. Only called on the current default 8-bit canvas in the
/// absence of a firmware panel offset. Leave padding untouched.
package(ui.platform) bool repairCanvas(InkCanvas* c, const(ubyte)[] frame, uint w, uint h) @nogc nothrow
{
	if (!fullGrayCanvas(c, frame, w, h))
		return false;
	foreach (uint y; 0 .. h) {
		memcpy(c.addr + cast(size_t) y * c.scanline, frame.ptr + cast(size_t) y * w, w);
	}
	return firstCanvasMismatch(c, frame, w, h) == canvasExact;
}

unittest {
	enum uint w = 5, h = 3, stride = 8;
	ubyte[15] frame = [17, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 42];
	ubyte[stride * h + 2] guarded;
	guarded[] = 0xA5;
	InkCanvas c = InkCanvas(w, h, stride, 8, 0, w - 1, 0, h - 1, guarded.ptr + 1);
	assert(firstCanvasMismatch(&c, frame, w, h) == 0);
	assert(repairCanvas(&c, frame, w, h));
	assert(firstCanvasMismatch(&c, frame, w, h) == canvasExact);
	assert(guarded[0] == 0xA5 && guarded[$ - 1] == 0xA5);
	static immutable ubyte[3] padding = [0xA5, 0xA5, 0xA5];
	foreach (y; 0 .. h)
		assert(guarded[1 + y * stride + w .. 1 + (y + 1) * stride] == padding);
	guarded[1 + 2 * stride] = 123;
	assert(firstCanvasMismatch(&c, frame, w, h) == 2);
	c.clipy2 = 1;
	assert(!repairCanvas(&c, frame, w, h)); // restricted clip
	c.clipy2 = h - 1;
	c.depth = 4;
	assert(firstCanvasMismatch(&c, frame, w, h) == canvasUnavailable);
	c.depth = 8;
	c.scanline = 4;
	assert(!repairCanvas(&c, frame, w, h));
	c.scanline = stride;
	assert(!repairCanvas(&c, frame, h, w)); // orientation not yet applied
	c.addr = null;
	assert(!repairCanvas(&c, frame, w, h));
}
