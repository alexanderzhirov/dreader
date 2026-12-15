// Native D PNG decoder: all standard color types and packed / 8 / 16-bit
// samples, PLTE/tRNS, five filters, and all seven Adam7 passes. Inflate one
// pass scanline at a time and scatter directly into the grayscale raster.
module pbengine.image.png;

import pbengine.image.model;
import pbengine.image.zlib_stream;
import pbengine.surface : GraySurface;
import core.stdc.stdlib : malloc, calloc, free;
import core.stdc.string : memcpy, memset;
import std.algorithm.comparison : equal, min, max;

package immutable ubyte[8] pngSignature = [137, 80, 78, 71, 13, 10, 26, 10];
private struct Header {
	uint width, height;
	ubyte depth, color, interlace;
	uint channels;
}

private bool bytesEqual(const(ubyte)[] bytes, const(char)[] value) pure nothrow @nogc @safe
{
	return equal(bytes, cast(const(ubyte)[]) value);
}

private bool fail(out ImageError error, ImageError value) pure nothrow @nogc @safe
{
	error = value;
	return false;
}

private bool header(const(ubyte)[] data, out Header h, out ImageError error) nothrow @nogc
{
	if (data.length < 33)
		return fail(error, ImageError.needMore);
	if (!equal(data[0 .. 8], pngSignature[]) || big32(data, 8) != 13
			|| !bytesEqual(data[12 .. 16], "IHDR") || crc32(0, data.ptr + 12, 17) != big32(data, 29))
		return fail(error, ImageError.invalid);
	h.width = big32(data, 16);
	h.height = big32(data, 20);
	h.depth = data[24];
	h.color = data[25];
	if (!validRaster(h.width, h.height))
		return fail(error, ImageError.limit);
	if (data[26] || data[27] || data[28] > 1)
		return fail(error, ImageError.unsupported);
	h.interlace = data[28];
	bool allowed;
	switch (h.color) {
	case 0:
		h.channels = 1;
		allowed = h.depth == 1 || h.depth == 2 || h.depth == 4 || h.depth == 8 || h.depth == 16;
		break;
	case 2:
		h.channels = 3;
		allowed = h.depth == 8 || h.depth == 16;
		break;
	case 3:
		h.channels = 1;
		allowed = h.depth == 1 || h.depth == 2 || h.depth == 4 || h.depth == 8;
		break;
	case 4:
		h.channels = 2;
		allowed = h.depth == 8 || h.depth == 16;
		break;
	case 6:
		h.channels = 4;
		allowed = h.depth == 8 || h.depth == 16;
		break;
	default:
		return fail(error, ImageError.unsupported);
	}
	return allowed || fail(error, ImageError.invalid);
}

package bool probePng(const(ubyte)[] data, out ImageInfo info, out ImageError error) nothrow @nogc
{
	Header h;
	if (!header(data, h, error))
		return false;
	info = ImageInfo(ImageKind.png, h.width, h.height);
	return true;
}

private struct Chunks {
	const(ubyte)[] palette, transparent;
	size_t compressed;
}

private bool scan(const(ubyte)[] data, const ref Header h, out Chunks chunks, out ImageError error) nothrow @nogc
{
	size_t at = 8;
	bool ihdr, idat, closedIdat, iend;
	while (at < data.length) {
		if (data.length - at < 12)
			return fail(error, ImageError.invalid);
		const length = cast(size_t) big32(data, at);
		if (length > data.length - at - 12)
			return fail(error, ImageError.invalid);
		const kind = data[at + 4 .. at + 8], payload = data[at + 8 .. at + 8 + length];
		if (crc32(0, data.ptr + at + 4, cast(uint)(length + 4)) != big32(data, at + 8 + length))
			return fail(error, ImageError.invalid);
		if (!ihdr && !bytesEqual(kind, "IHDR"))
			return fail(error, ImageError.invalid);
		if (idat && !bytesEqual(kind, "IDAT"))
			closedIdat = true;
		if (bytesEqual(kind, "IHDR")) {
			if (ihdr || at != 8 || length != 13)
				return fail(error, ImageError.invalid);
			ihdr = true;
		} else if (bytesEqual(kind, "PLTE")) {
			if (idat || chunks.palette.length || !length || length % 3
					|| length > 768 || h.color == 0 || h.color == 4)
				return fail(error, ImageError.invalid);
			if (h.color == 3 && length / 3 > (1u << h.depth))
				return fail(error, ImageError.invalid);
			chunks.palette = payload;
		} else if (bytesEqual(kind, "tRNS")) {
			if (idat || chunks.transparent.length || !length || h.color == 4 || h.color == 6)
				return fail(error, ImageError.invalid);
			if (h.color == 3) {
				if (!chunks.palette.length || length > chunks.palette.length / 3)
					return fail(error, ImageError.invalid);
			} else if ((h.color == 0 && length != 2) || (h.color == 2 && length != 6))
				return fail(error, ImageError.invalid);
			if (h.color == 0 || h.color == 2) {
				const maximum = (1u << h.depth) - 1;
				foreach (i; 0 .. length / 2)
					if (big16(payload, i * 2) > maximum)
						return fail(error, ImageError.invalid);
			}
			chunks.transparent = payload;
		} else if (bytesEqual(kind, "IDAT")) {
			if (closedIdat || length > data.length - chunks.compressed
					|| (h.color == 3 && !chunks.palette.length))
				return fail(error, ImageError.invalid);
			idat = true;
			chunks.compressed += length;
		} else if (bytesEqual(kind, "IEND")) {
			if (!idat || length || at + 12 != data.length)
				return fail(error, ImageError.invalid);
			iend = true;
			break;
		} else if (!(kind[0] & 0x20)) { // unknown required/critical chunk
			return fail(error, ImageError.unsupported);
		}
		at += 12 + length;
	}
	return iend && chunks.compressed != 0 || fail(error, ImageError.invalid);
}

private void idatBytes(const(ubyte)[] data, ubyte* output) nothrow @nogc
{
	for (size_t at = 8; at < data.length;) {
		const length = cast(size_t) big32(data, at);
		if (bytesEqual(data[at + 4 .. at + 8], "IDAT")) {
			if (length)
				memcpy(output, data.ptr + at + 8, length);
			output += length;
		}
		at += 12 + length;
	}
}

private uint distance(int a, int b) pure nothrow @nogc @safe
{
	return cast(uint)(a > b ? a - b : b - a);
}

private ubyte paeth(ubyte a, ubyte b, ubyte c) pure nothrow @nogc @safe
{
	const p = cast(int) a + b - c;
	const pa = distance(p, a), pb = distance(p, b), pc = distance(p, c);
	return pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
}

private bool reverseFilter(ubyte filter, ubyte[] row, const(ubyte)[] previous, uint stride) nothrow @nogc
{
	if (filter > 4)
		return false;
	if (!filter)
		return true;
	foreach (i, ref value; row) {
		const a = i >= stride ? row[i - stride] : cast(ubyte) 0;
		const b = previous[i], c = i >= stride ? previous[i - stride] : cast(ubyte) 0;
		final switch (filter) {
		case 0:
			break;
		case 1:
			value = cast(ubyte)(value + a);
			break;
		case 2:
			value = cast(ubyte)(value + b);
			break;
		case 3:
			value = cast(ubyte)(value + (cast(uint) a + b) / 2);
			break;
		case 4:
			value = cast(ubyte)(value + paeth(a, b, c));
			break;
		}
	}
	return true;
}

private uint sample(const(ubyte)[] row, size_t index, uint depth) pure nothrow @nogc @safe
{
	if (depth == 8)
		return row[index];
	if (depth == 16)
		return big16(row, index * 2);
	const bit = index * depth;
	return (row[bit / 8] >> (8 - depth - (bit % 8))) & ((1u << depth) - 1);
}

private uint expand(uint value, uint depth) pure nothrow @nogc @safe
{
	const maximum = (1u << depth) - 1;
	return (value * 255 + maximum / 2) / maximum;
}

private uint luminance(uint r, uint g, uint b) pure nothrow @nogc @safe
{
	return (299 * r + 587 * g + 114 * b + 500) / 1000;
}

private bool convertRow(const(ubyte)[] row, ubyte[] output, uint count,
		uint outputStride, const ref Header h, const ref Chunks chunks) nothrow @nogc
{
	if (count && cast(ulong)(count - 1) * outputStride >= output.length)
		return false;
	foreach (x; 0 .. count) {
		const offset = cast(size_t) x * h.channels;
		auto a = sample(row, offset, h.depth);
		uint gray, alpha = 255;
		final switch (h.color) {
		case 0:
			gray = expand(a, h.depth);
			if (chunks.transparent.length && a == big16(chunks.transparent, 0))
				alpha = 0;
			break;
		case 2:
		case 6:
			const b = sample(row, offset + 1, h.depth), c = sample(row, offset + 2, h.depth);
			gray = luminance(expand(a, h.depth), expand(b, h.depth), expand(c, h.depth));
			if (h.color == 6)
				alpha = expand(sample(row, offset + 3, h.depth), h.depth);
			else if (chunks.transparent.length && a == big16(chunks.transparent,
					0) && b == big16(chunks.transparent, 2) && c == big16(chunks.transparent, 4))
				alpha = 0;
			break;
		case 3:
			if (a >= chunks.palette.length / 3)
				return false;
			gray = luminance(chunks.palette[a * 3], chunks.palette[a * 3 + 1],
					chunks.palette[a * 3 + 2]);
			if (a < chunks.transparent.length)
				alpha = chunks.transparent[a];
			break;
		case 4:
			gray = expand(a, h.depth);
			alpha = expand(sample(row, offset + 1, h.depth), h.depth);
			break;
		}
		output[cast(size_t) x * outputStride] = cast(ubyte)(
				(gray * alpha + 255 * (255 - alpha) + 127) / 255);
	}
	return true;
}

private bool inflateRow(ref ZStream stream, ubyte[] row, ref bool ended) nothrow @nogc
{
	if (ended)
		return false;
	stream.nextOut = row.ptr;
	stream.availOut = cast(uint) row.length;
	while (stream.availOut) {
		const priorIn = stream.availIn, priorOut = stream.availOut;
		const result = inflate(&stream, Z_NO_FLUSH);
		if (result == Z_STREAM_END) {
			ended = true;
			return stream.availOut == 0;
		}
		if (result != Z_OK || (stream.availIn == priorIn && stream.availOut == priorOut))
			return false;
	}
	return true;
}

private struct Pass {
	uint x, y, dx, dy;
}

private uint passExtent(uint total, uint start, uint step) pure nothrow @nogc @safe
{
	return total > start ? (total - start + step - 1) / step : 0;
}

private bool decodePass(ref ZStream stream, ref bool ended, ubyte* buffer,
		ubyte* previous, const ref Header h, const ref Chunks chunks,
		const Pass pass, ref GraySurface output) nothrow @nogc
{
	const width = passExtent(h.width, pass.x, pass.dx);
	const height = passExtent(h.height, pass.y, pass.dy);
	if (!width || !height)
		return true;
	const rowBytes = (cast(size_t) width * h.channels * h.depth + 7) / 8;
	const filterStride = max(1u, (h.channels * h.depth + 7) / 8);
	// PNG filtering operates independently per Adam7 subimage.
	memset(previous, 0, rowBytes);
	foreach (y; 0 .. height) {
		auto raw = buffer[1 .. rowBytes + 1];
		const row = pass.y + y * pass.dy;
		auto destination = output.pixels[cast(
					size_t) row * h.width + pass.x .. cast(size_t)(row + 1) * h.width];
		if (!inflateRow(stream, buffer[0 .. rowBytes + 1], ended)
				|| !reverseFilter(buffer[0], raw, previous[0 .. rowBytes], filterStride)
				|| !convertRow(raw, destination, width, pass.dx, h, chunks))
			return false;
		memcpy(previous, raw.ptr, rowBytes);
	}
	return true;
}

package bool decodePng(const(ubyte)[] data, ref GraySurface output, out ImageError error) nothrow @nogc
{
	output.dispose();
	Header h;
	Chunks chunks;
	if (data.length > maxImageFileBytes)
		return fail(error, ImageError.limit);
	if (!header(data, h, error) || !scan(data, h, chunks, error))
		return false;
	auto compressed = cast(ubyte*) malloc(chunks.compressed);
	if (compressed is null)
		return fail(error, ImageError.allocation);
	scope (exit)
		free(compressed);
	idatBytes(data, compressed);
	const rowBytes = (cast(size_t) h.width * h.channels * h.depth + 7) / 8;
	auto buffer = cast(ubyte*) malloc(rowBytes + 1);
	auto previous = cast(ubyte*) calloc(rowBytes, 1);
	scope (exit) {
		free(buffer);
		free(previous);
	}
	if (buffer is null || previous is null || !output.create(h.width, h.height))
		return fail(error, ImageError.allocation);
	bool success;
	scope (exit)
		if (!success)
			output.dispose();
	ZStream stream;
	if (initInflate(stream) != Z_OK)
		return fail(error, ImageError.decode);
	scope (exit)
		inflateEnd(&stream);
	stream.nextIn = compressed;
	stream.availIn = cast(uint) chunks.compressed;
	bool ended;
	if (!h.interlace) {
		if (!decodePass(stream, ended, buffer, previous, h, chunks, Pass(0, 0, 1, 1), output))
			return fail(error, ImageError.decode);
	} else {
		static immutable Pass[7] adam7 = [
			Pass(0, 0, 8, 8), Pass(4, 0, 8, 8), Pass(0, 4, 4, 8), Pass(2, 0,
					4, 4), Pass(0, 2, 2, 4), Pass(1, 0, 2, 2), Pass(0, 1, 1, 2)
		];
		foreach (pass; adam7)
			if (!decodePass(stream, ended, buffer, previous, h, chunks, pass, output))
				return fail(error, ImageError.decode);
	}
	if (!ended) {
		// Exactly all expected samples; only zlib trailer may remain.
		ubyte extra;
		stream.nextOut = &extra;
		stream.availOut = 1;
		const result = inflate(&stream, Z_NO_FLUSH);
		if (result != Z_STREAM_END || stream.availOut != 1)
			return fail(error, ImageError.decode);
	}
	if (stream.availIn)
		return fail(error, ImageError.invalid);
	success = true;
	return true;
}
