// JPEG metadata is read in D without decompressing image pixels. The
// independent libjpeg decoder is accessed through a tiny grayscale C ABI.
module pbengine.image.jpeg;

import pbengine.image.model;
import pbengine.surface : GraySurface;

extern (C) nothrow @nogc private int pbimage_jpeg_decode(const(ubyte)* input,
		size_t inputBytes, ubyte* output, uint width, uint height);

private bool fail(out ImageError error, ImageError value) pure nothrow @nogc @safe
{
	error = value;
	return false;
}

private bool sof(ubyte marker) pure nothrow @nogc @safe
{
	// Start-of-frame marker family, excluding Huffman table/JPG extension/
	// arithmetic conditioning table markers.
	return marker >= 0xc0 && marker <= 0xcf && marker != 0xc4 && marker != 0xc8 && marker != 0xcc;
}

package bool probeJpeg(const(ubyte)[] data, out ImageInfo info, out ImageError error) pure nothrow @nogc @safe
{
	if (data.length < 2)
		return fail(error, ImageError.needMore);
	if (data[0] != 0xff || data[1] != 0xd8)
		return fail(error, ImageError.invalid);
	size_t at = 2;
	while (at < data.length) {
		if (data[at++] != 0xff)
			return fail(error, ImageError.invalid);
		while (at < data.length && data[at] == 0xff)
			++at;
		if (at == data.length)
			return fail(error, ImageError.needMore);
		const marker = data[at++];
		if (!marker || marker == 0xd8 || marker == 0xd9 || marker == 0xda
				|| (marker >= 0xd0 && marker <= 0xd7))
			return fail(error, ImageError.invalid);
		if (marker == 0x01)
			continue; // TEM standalone
		if (data.length - at < 2)
			return fail(error, ImageError.needMore);
		const length = big16(data, at);
		if (length < 2)
			return fail(error, ImageError.invalid);
		if (sof(marker)) {
			if (length < 8)
				return fail(error, ImageError.invalid);
			if (length > data.length - at)
				return fail(error, ImageError.needMore);
			const precision = data[at + 2], components = data[at + 7];
			const height = big16(data, at + 3), width = big16(data, at + 5);
			if (length != 8 + 3 * cast(uint) components || !width || !height)
				return fail(error, ImageError.invalid);
			// Baseline/extended sequential and progressive Huffman JPEG;
			// 8-bit gray or RGB/YCbCr. CMYK/arithmetic/lossless unsupported.
			if ((marker != 0xc0 && marker != 0xc1 && marker != 0xc2)
					|| precision != 8 || (components != 1 && components != 3))
				return fail(error, ImageError.unsupported);
			if (!validRaster(width, height))
				return fail(error, ImageError.limit);
			info = ImageInfo(ImageKind.jpeg, width, height);
			return true;
		}
		if (length > data.length - at)
			return fail(error, ImageError.needMore);
		at += length;
	}
	return fail(error, ImageError.needMore);
}

package bool decodeJpeg(const(ubyte)[] data, ref GraySurface output, out ImageError error) nothrow @nogc
{
	output.dispose();
	if (data.length > maxImageFileBytes)
		return fail(error, ImageError.limit);
	ImageInfo info;
	if (!probeJpeg(data, info, error))
		return false;
	if (!output.create(info.width, info.height))
		return fail(error, ImageError.allocation);
	if (!pbimage_jpeg_decode(data.ptr, data.length, output.pixels.ptr, info.width, info.height)) {
		output.dispose();
		return fail(error, ImageError.decode);
	}
	return true;
}
