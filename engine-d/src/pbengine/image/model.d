// Local bounded image formats and intrinsic metadata.
module pbengine.image.model;

import pbengine.svg : SvgResult;

enum ImageKind : ubyte {
	unknown,
	png,
	jpeg,
	svg
}

enum ImageError : ubyte {
	none,
	needMore,
	invalid,
	unsupported,
	limit,
	allocation,
	decode
}

enum size_t maxImageFileBytes = 16 * 1024 * 1024;
enum size_t maxImageProbeBytes = 512 * 1024;
enum size_t maxSvgImageBytes = 4 * 1024 * 1024;
enum size_t maxRasterPixels = 8 * 1024 * 1024;
enum uint maxRasterDimension = 4096;
enum uint maxSvgIntrinsicDimension = 16384;

struct ImageInfo {
	ImageKind kind;
	uint width, height;
}

struct ImageReport {
	ImageInfo info;
	ImageError error;
	bool partial;
	SvgResult svg;
}

package pure nothrow @nogc @safe bool validRaster(uint width, uint height)
{
	return width && height && width <= maxRasterDimension
		&& height <= maxRasterDimension && cast(ulong) width * height <= maxRasterPixels;
}

package pure nothrow @nogc @safe uint big32(const(ubyte)[] bytes, size_t at)
{
	return (cast(uint) bytes[at] << 24) | (cast(uint) bytes[at + 1] << 16) | (
			cast(uint) bytes[at + 2] << 8) | bytes[at + 3];
}

package pure nothrow @nogc @safe uint big16(const(ubyte)[] bytes, size_t at)
{
	return (cast(uint) bytes[at] << 8) | bytes[at + 1];
}
