/// Encode an entire byte-per-pixel grayscale frame as an SDK ibitmap.
module ui.platform.bitmap;

import ui.platform.abi : InkBitmapHeader;

/// Reuses its backing allocation; pointer remains valid until the next
/// assignment to this object. InkView DrawBitmap consumes it synchronously.
final class BitmapStorage {
	private ubyte[] storage;

	const(InkBitmapHeader)* encode(const(ubyte)[] frame, uint w, uint h)
	{
		if (!w || !h || w > ushort.max || h > ushort.max
				|| cast(ulong) w * h != frame.length
				|| frame.length > size_t.max - InkBitmapHeader.sizeof)
			throw new Exception("Invalid InkView bitmap frame");
		const bytes = InkBitmapHeader.sizeof + frame.length;
		if (storage.length < bytes)
			storage.length = bytes;
		auto header = cast(InkBitmapHeader*) storage.ptr;
		// SDK NewBitmap8 uses the logical width as the source scanline.
		// InkView converts to the physical (potentially padded) framebuffer.
		*header = InkBitmapHeader(cast(ushort) w, cast(ushort) h, 8, cast(ushort) w);
		storage[InkBitmapHeader.sizeof .. bytes] = frame[];
		return header;
	}
}

unittest {
	ubyte[] frame = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14];
	auto bitmap = new BitmapStorage;
	auto h = bitmap.encode(frame, 5, 3);
	assert(h.width == 5 && h.height == 3 && h.depth == 8 && h.scanline == 5);
	auto payload = (cast(const(ubyte)*) h + InkBitmapHeader.sizeof)[0 .. frame.length];
	assert(payload == frame);
	// A bottom-row change must not move into the first row. Verify the
	// complete payload, including the odd scanline, on reuse.
	frame[13] = 42;
	h = bitmap.encode(frame, 5, 3);
	payload = (cast(const(ubyte)*) h + InkBitmapHeader.sizeof)[0 .. frame.length];
	assert(payload == frame && payload[0] == 0 && payload[13] == 42);
	// Rotation or a new geometry also updates the header.
	h = bitmap.encode(frame, 3, 5);
	assert(h.width == 3 && h.height == 5 && h.scanline == 3);
	assert((cast(const(ubyte)*) h + InkBitmapHeader.sizeof)[0 .. frame.length] == frame);
}
