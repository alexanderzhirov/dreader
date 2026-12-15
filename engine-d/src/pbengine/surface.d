// Independent grayscale CPU surface. No browser, graphics driver, or network.
module pbengine.surface;

import core.stdc.stdlib : malloc, free;
import core.stdc.stdio : FILE, fopen, fclose, fwrite;
import core.stdc.config : c_ulong;
import core.stdc.string : memcpy, memmove;
import std.algorithm.comparison : min, max;
import std.math : abs;

extern (C) nothrow @nogc {
	c_ulong compressBound(c_ulong sourceLen);
	int compress2(ubyte* dest, c_ulong* destLen, const(ubyte)* source, c_ulong sourceLen, int level);
	c_ulong crc32(c_ulong crc, const(ubyte)* buf, uint len);
}

enum maxSurfaceDimension = 4096u;

struct GraySurface {
	private ubyte* data;
	uint width, height;
	/// Canvas position of pixel (0, 0) for canvas-space rasterizers (paths,
	/// rectangles, SVG glyph masks). A window into a larger picture keeps
	/// all geometry in canvas coordinates and subtracts this integer origin
	/// last, so any window paints the same pixels for the same canvas area.
	/// Zero for an ordinary surface.
	int originX, originY;

	@disable this(this);
	~this() nothrow @nogc
	{
		dispose();
	}

nothrow @nogc:
	bool create(uint w, uint h)
	{
		dispose();
		if (!w || !h || w > maxSurfaceDimension || h > maxSurfaceDimension)
			return false;
		data = cast(ubyte*) malloc(cast(size_t) w * h);
		if (data is null)
			return false;
		width = w;
		height = h;
		originX = originY = 0;
		clear(255);
		return true;
	}

	void dispose()
	{
		free(data);
		data = null;
		width = height = 0;
	}

	bool valid() const
	{
		return data !is null;
	}

	ubyte[] pixels()
	{
		return data is null ? null : data[0 .. cast(size_t) width * height];
	}

	const(ubyte)[] pixels() const
	{
		return data is null ? null : data[0 .. cast(size_t) width * height];
	}

	void clear(ubyte shade = 255)
	{
		if (data !is null)
			foreach (ref pixel; pixels())
				pixel = shade;
	}
	/// Moves the picture by (dx, dy) pixels. The uncovered band keeps stale
	/// pixels for the caller to repaint; a shift of a whole side or more
	/// keeps nothing and changes nothing.
	void scroll(int dx, int dy)
	{
		if (data is null || (!dx && !dy) || abs(dx) >= cast(long) width
				|| abs(dy) >= cast(long) height)
			return;
		const kept = width - cast(uint) abs(dx);
		const from = dx < 0 ? cast(uint)-dx : 0u, to = dx > 0 ? cast(uint) dx : 0u;
		void move(uint row)
		{
			memmove(data + cast(size_t) row * width + to,
					data + cast(size_t)(cast(long) row - dy) * width + from, kept);
		}
		// Rows move away from the uncovered band, so walk toward it.
		if (dy > 0)
			foreach_reverse (row; cast(uint) dy .. height)
				move(row);
		else
					foreach (row; 0 .. height - cast(uint)-dy)
						move(row);
	}
	/// Copies `source` with its top-left corner at (x, y), clipped here.
	void copyFrom(const ref GraySurface source, int x, int y)
	{
		if (!valid() || !source.valid())
			return;
		const left = max(0L, cast(long) x), top = max(0L, cast(long) y);
		const right = min(cast(long) width, cast(long) x + source.width);
		const bottom = min(cast(long) height, cast(long) y + source.height);
		if (left >= right || top >= bottom)
			return;
		foreach (row; top .. bottom)
			memcpy(data + cast(size_t) row * width + left,
					source.data + cast(size_t)(row - y) * source.width + (left - x),
					cast(size_t)(right - left));
	}

	void blend(int x, int y, ubyte shade, ubyte alpha)
	{
		if (data is null || x < 0 || y < 0 || cast(uint) x >= width || cast(uint) y >= height)
			return;
		const index = cast(size_t) y * width + cast(uint) x;
		data[index] = cast(ubyte)(
				(cast(uint) shade * alpha + cast(uint) data[index] * (255 - alpha) + 127) / 255);
	}

	void fillRect(int x, int y, int w, int h, ubyte shade, ubyte alpha = 255)
	{
		if (!valid() || w <= 0 || h <= 0)
			return;
		const left = cast(uint) max(0L, cast(long) x), top = cast(uint) max(0L, cast(long) y);
		const right = cast(uint) max(0L, min(cast(long) width, cast(long) x + w));
		const bottom = cast(uint) max(0L, min(cast(long) height, cast(long) y + h));
		if (left >= right || top >= bottom)
			return;
		foreach (row; top .. bottom) {
			auto line = data[cast(size_t) row * width + left .. cast(size_t) row * width + right];
			foreach (ref pixel; line)
				pixel = alpha == 255 ? shade : cast(ubyte)(
						(cast(uint) shade * alpha + cast(uint) pixel * (255 - alpha) + 127) / 255);
		}
	}
	// Borrowed 8-bit alpha mask. Negative pitch uses reverse row order.
	bool blendMask(int x, int y, uint w, uint h, const(ubyte)* mask, int pitch, ubyte shade = 0)
	{
		if (!valid() || mask is null || !w || !h || pitch == 0 || pitch == int.min)
			return false;
		const stride = cast(uint)(pitch < 0 ? -pitch : pitch);
		if (stride < w || w > maxSurfaceDimension || h > maxSurfaceDimension)
			return false;
		foreach (row; 0 .. h) {
			const src = mask + cast(size_t)(pitch < 0 ? h - 1 - row : row) * stride;
			foreach (column; 0 .. w) {
				const px = cast(long) x + column, py = cast(long) y + row;
				if (px >= 0 && py >= 0 && px < width && py < height)
					blend(cast(int) px, cast(int) py, shade, src[column]);
			}
		}
		return true;
	}
	// Diagnostic grayscale PNG through independent zlib.
	bool writePng(const(char)* filename) const
	{
		if (!valid() || filename is null)
			return false;
		const rawBytes = (cast(size_t) width + 1) * height;
		auto raw = cast(ubyte*) malloc(rawBytes);
		if (raw is null)
			return false;
		scope (exit)
			free(raw);
		foreach (row; 0 .. height) {
			const offset = cast(size_t) row * (width + 1);
			raw[offset] = 0; // PNG filter None
			foreach (col; 0 .. width)
				raw[offset + 1 + col] = data[cast(size_t) row * width + col];
		}
		c_ulong compressedLength = compressBound(cast(c_ulong) rawBytes);
		auto compressed = cast(ubyte*) malloc(compressedLength);
		if (compressed is null)
			return false;
		scope (exit)
			free(compressed);
		if (compress2(compressed, &compressedLength, raw, cast(c_ulong) rawBytes, 6) != 0)
			return false;
		auto file = fopen(filename, "wb");
		if (file is null)
			return false;
		static immutable ubyte[8] sig = [137, 80, 78, 71, 13, 10, 26, 10];
		ubyte[13] header;
		writeBE(header[0 .. 4], width);
		writeBE(header[4 .. 8], height);
		header[8] = 8; // grayscale, no interlace
		bool ok = fwrite(sig.ptr, 1, sig.length, file) == sig.length && chunk(file, "IHDR", header[])
			&& chunk(file, "IDAT", compressed[0 .. compressedLength]) && chunk(file, "IEND", null);
		const closed = fclose(file) == 0;
		return ok && closed;
	}
}

private nothrow @nogc void writeBE(ubyte[] output, uint n)
{
	assert(output.length == 4);
	static foreach (i; 0 .. 4)
		output[i] = cast(ubyte)(n >> (24 - 8 * i));
}

private nothrow @nogc bool chunk(FILE* file, const(char)[] kind, const(ubyte)[] value)
{
	if (kind.length != 4 || value.length > uint.max)
		return false;
	ubyte[4] lengthBytes, crcBytes;
	writeBE(lengthBytes[], cast(uint) value.length);
	auto crc = crc32(0, cast(const(ubyte)*) kind.ptr, 4);
	if (value.length != 0)
		crc = crc32(crc, value.ptr, cast(uint) value.length);
	writeBE(crcBytes[], cast(uint) crc);
	return fwrite(lengthBytes.ptr, 1, 4, file) == 4 && fwrite(kind.ptr, 1, 4,
			file) == 4 && (value.length == 0 || fwrite(value.ptr, 1, value.length,
			file) == value.length) && fwrite(crcBytes.ptr, 1, 4, file) == 4;
}

unittest {
	GraySurface s, band;
	assert(s.create(5, 4) && band.create(2, 1));
	foreach (i, ref p; s.pixels())
		p = cast(ubyte) i;
	auto before = s.pixels().dup;
	s.scroll(2, 1); // content moves right and down
	foreach (y; 1 .. 4)
		foreach (x; 2 .. 5)
			assert(s.pixels()[y * 5 + x] == before[(y - 1) * 5 + x - 2]);
	foreach (i, ref p; s.pixels())
		p = cast(ubyte) i;
	s.scroll(-1, -2); // left and up
	foreach (y; 0 .. 2)
		foreach (x; 0 .. 4)
			assert(s.pixels()[y * 5 + x] == before[(y + 2) * 5 + x + 1]);
	s.scroll(5, 0); // whole width: unchanged
	band.pixels()[] = [200, 201];
	s.copyFrom(band, 4, 3); // clipped to one pixel
	assert(s.pixels()[3 * 5 + 4] == 200);
	s.copyFrom(band, -1, 0);
	assert(s.pixels()[0] == 201);
}
