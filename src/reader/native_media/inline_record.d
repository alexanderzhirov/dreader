// Versioned, endian-stable inline formula envelope. Metrics are integer
// pixels; row zero is the top, baseline is y=ascent, and the crop includes
// ascent+descent rows of grayscale coverage on white.
module reader.native_media.inline_record;
import reader.native_media.spec : MediaSpec, MediaKind, validMediaSpec,
	maxMediaDimension, maxMediaRasterBytes;
import core.stdc.string : memcpy;

struct InlineMathMetrics {
	uint width, ascent, descent;
	pure nothrow @nogc @safe @property uint height() const
	{
		return ascent + descent;
	}
}

package enum inlineHeaderBytes = 16;
private enum inlineMagic = "PBI1";
enum size_t maxInlineMathRasterBytes = maxMediaRasterBytes - inlineHeaderBytes;

package bool validInlineMathMetrics(MediaSpec spec, InlineMathMetrics metrics) pure nothrow @nogc @safe
{
	if (spec.kind != MediaKind.inlineMath || !validMediaSpec(spec)
			|| !metrics.width || metrics.width > spec.width)
		return false;
	const height = cast(ulong) metrics.ascent + metrics.descent;
	return height && height <= maxMediaDimension
		&& cast(ulong) metrics.width * height <= maxInlineMathRasterBytes;
}

private void putU32(char[] output, uint value) pure nothrow @nogc @safe
{
	foreach (i; 0 .. 4)
		output[i] = cast(char)(value >> (8 * i));
}

private uint getU32(const(char)[] input) pure nothrow @nogc @safe
{
	uint value;
	foreach (i; 0 .. 4)
		value |= cast(uint) cast(ubyte) input[i] << (8 * i);
	return value;
}

package void encodeInlineMathHeader(char[] header, InlineMathMetrics metrics) nothrow @nogc
{
	assert(header.length == inlineHeaderBytes);
	memcpy(header.ptr, inlineMagic.ptr, inlineMagic.length);
	putU32(header[4 .. 8], metrics.width);
	putU32(header[8 .. 12], metrics.ascent);
	putU32(header[12 .. 16], metrics.descent);
}

package bool decodeInlineMathHeader(MediaSpec spec, const(char)[] payload,
		out InlineMathMetrics metrics) pure nothrow @nogc @safe
{
	if (payload.length < inlineHeaderBytes || payload[0 .. 4] != inlineMagic)
		return false;
	auto decoded = InlineMathMetrics(getU32(payload[4 .. 8]),
			getU32(payload[8 .. 12]), getU32(payload[12 .. 16]));
	if (!validInlineMathMetrics(spec, decoded)
			|| payload.length - inlineHeaderBytes != cast(size_t) decoded.width * decoded.height)
		return false;
	metrics = decoded;
	return true;
}
