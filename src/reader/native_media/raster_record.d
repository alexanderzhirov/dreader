/// Optional compressed block bitmap records. Keep exact grayscale samples,
/// use zlib level 1 when it is beneficial, and verify decoded length/bounds.
module reader.native_media.raster_record;
import reader.native_media.spec : maxMediaRasterBytes;
import core.stdc.config : c_ulong;
import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcpy;
import std.array : uninitializedArray;
import core.exception : OutOfMemoryError;
import etc.c.zlib : z_stream, zlibVersion, inflateInit_, inflate, inflateEnd,
	Z_OK, Z_STREAM_END, Z_NO_FLUSH, Z_MEM_ERROR;
import std.algorithm.comparison : min;

extern (C) nothrow @nogc {
	private c_ulong compressBound(c_ulong sourceLen);
	private int compress2(ubyte* dest, c_ulong* destLen, const(ubyte)* src,
			c_ulong sourceLen, int level);
	private int uncompress2(ubyte* dest, c_ulong* destLen, const(ubyte)* src, c_ulong* sourceLen);
}
private enum string magic = "PBZ1";
private enum size_t headerSize = 8;
package struct RasterRecord {
	private ubyte* data;
	private size_t length;
	@disable this(this);
	~this() nothrow @nogc
	{
		clear();
	}

nothrow @nogc:
	void clear()
	{
		free(data);
		data = null;
		length = 0;
	}

	const(ubyte)[] bytes() const
	{
		return data is null ? null : data[0 .. length];
	}
	/// Compression is optional; callers can store exact raw bytes otherwise.
	bool compress(const(ubyte)[] pixels)
	{
		clear();
		if (pixels.length < 4096 || pixels.length > maxMediaRasterBytes)
			return false;
		c_ulong capacity = compressBound(cast(c_ulong) pixels.length);
		if (capacity > maxMediaRasterBytes + 65536)
			return false;
		auto memory = cast(ubyte*) malloc(headerSize + capacity);
		if (memory is null)
			return false;
		scope (exit)
			free(memory);
		auto length_ = capacity;
		if (compress2(memory + headerSize, &length_, pixels.ptr,
				cast(c_ulong) pixels.length, 1) != 0 || length_ + headerSize + 64 >= pixels.length)
			return false;
		memcpy(memory, magic.ptr, 4);
		foreach (i; 0 .. 4)
			memory[4 + i] = cast(ubyte)(pixels.length >> (8 * i));
		data = memory;
		memory = null;
		length = headerSize + cast(size_t) length_;
		return true;
	}

}

package enum RasterDecode : ubyte {
	ok,
	invalid,
	allocation
}

/// Validate the common envelope before any output allocation/decoding.
private bool validEnvelope(const(char)[] payload, size_t expected) pure nothrow @nogc
{
	if (expected == 0 || expected > maxMediaRasterBytes || payload.length <= headerSize
			|| payload.length >= expected || payload[0 .. 4] != magic)
		return false;
	uint declared;
	foreach (i; 0 .. 4)
		declared |= cast(uint) cast(ubyte) payload[4 + i] << (8 * i);
	return declared == expected;
}

private RasterDecode inflateRaster(const(char)[] payload, ubyte[] output) nothrow @nogc
{
	c_ulong length = cast(c_ulong) output.length;
	c_ulong source = cast(c_ulong)(payload.length - headerSize);
	const status = uncompress2(output.ptr, &length,
			cast(const(ubyte)*) payload.ptr + headerSize, &source);
	if (status == Z_MEM_ERROR)
		return RasterDecode.allocation;
	if (status != Z_OK || length != output.length || source != payload.length - headerSize)
		return RasterDecode.invalid;
	return RasterDecode.ok;
}

/// Immutable, independently retainable snapshot. The foreground hot path
/// uses a separate scratch owner so reloading a bitmap cannot change a
/// previously returned MediaData value.
package RasterDecode decodeRaster(const(char)[] payload, size_t expected,
		out immutable(ubyte)[] result) nothrow
{
	if (!validEnvelope(payload, expected))
		return RasterDecode.invalid;
	ubyte[] memory;
	try
		memory = uninitializedArray!(ubyte[])(expected);
	catch (OutOfMemoryError)
		return RasterDecode.allocation;
	const status = inflateRaster(payload, memory);
	if (status == RasterDecode.ok)
		result = cast(immutable(ubyte)[]) memory;
	return status;
}

/// A chunk's slice is borrowed only until its callback returns. A painter
/// must treat callbacks as provisional until the complete stream has been
/// validated. In particular, the foreground paints into a transactional
/// page buffer and replaces the whole box on an invalid cache hit.
package alias RasterChunkVisitor = bool delegate(size_t, scope const(ubyte)[]) nothrow @nogc;

/// The same bounded inflate routine serves both foreground composition and
/// verification-only worker lanes, avoiding full decoded raster allocations
/// even for the 4 MiB maximum image. zlib's own C state is scoped RAII.
package RasterDecode streamRaster(const(char)[] payload, size_t expected,
		scope RasterChunkVisitor visitor, out bool accepted) nothrow @nogc
{
	if (!validEnvelope(payload, expected))
		return RasterDecode.invalid;
	z_stream stream;
	const init = inflateInit_(&stream, zlibVersion(), cast(int) z_stream.sizeof);
	if (init != Z_OK)
		return init == Z_MEM_ERROR ? RasterDecode.allocation : RasterDecode.invalid;
	scope (exit)
		inflateEnd(&stream);
	stream.next_in = cast(const(ubyte)*) payload.ptr + headerSize;
	stream.avail_in = cast(uint)(payload.length - headerSize);
	ubyte[16 * 1024] scratch = void;
	bool consumed = true;
	while (true) {
		const beforeIn = stream.avail_in, beforeOut = stream.total_out;
		stream.next_out = scratch.ptr;
		// Permit one excess byte to distinguish exact end (including zlib
		// trailer) from a stream whose declared size understates output.
		stream.avail_out = cast(uint) min(scratch.length, expected - cast(size_t) stream.total_out
				+ 1);
		const status = inflate(&stream, Z_NO_FLUSH);
		if (stream.total_out > expected)
			return RasterDecode.invalid;
		if (status == Z_MEM_ERROR)
			return RasterDecode.allocation;
		if (status != Z_OK && status != Z_STREAM_END)
			return RasterDecode.invalid;
		if (status == Z_STREAM_END && (stream.total_out != expected || stream.avail_in))
			return RasterDecode.invalid;
		const produced = cast(size_t)(stream.total_out - beforeOut);
		if (produced && visitor !is null && consumed)
			consumed = visitor(cast(size_t) beforeOut, scratch[0 .. produced]);
		if (status == Z_STREAM_END) {
			accepted = consumed;
			return RasterDecode.ok;
		}
		if (stream.avail_in == beforeIn && stream.total_out == beforeOut)
			return RasterDecode.invalid;
	}
}

/// No decoded storage is needed just to verify a worker's completed record.
package RasterDecode verifyRaster(const(char)[] payload, size_t expected) nothrow @nogc
{
	bool accepted;
	return streamRaster(payload, expected, null, accepted);
}
