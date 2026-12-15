/// Draw.io compressed pages: Base64(raw-DEFLATE(encodeURIComponent(XML))).
/// All expansion bounded; no external URL loading.
module pbengine.drawio.compressed;
import pbengine.drawio.buffer : Bytes, maxDrawioBytes, white, hex, validUtf8;
import core.stdc.config : c_ulong;
import std.algorithm.comparison : min, max;

private int sextet(char c) pure nothrow @nogc @safe
{
	if (c >= 'A' && c <= 'Z')
		return c - 'A';
	if (c >= 'a' && c <= 'z')
		return c - 'a' + 26;
	if (c >= '0' && c <= '9')
		return c - '0' + 52;
	if (c == '+')
		return 62;
	if (c == '/')
		return 63;
	return -1;
}

private bool base64(const(char)[] text, ref Bytes result) nothrow @nogc
{
	int[4] v;
	size_t count;
	bool ended;
	foreach (c; text) {
		if (white(c))
			continue;
		if (ended)
			return false;
		const n = c == '=' ? -2 : sextet(c);
		if (n == -1)
			return false;
		v[count++] = n;
		if (count != 4)
			continue;
		if (v[0] < 0 || v[1] < 0)
			return false;
		if (!result.put(cast(char)((v[0] << 2) | (v[1] >> 4))))
			return false;
		if (v[2] == -2) {
			if (v[3] != -2 || (v[1] & 15))
				return false;
			ended = true;
		} else {
			if (v[2] < 0 || !result.put(cast(char)((v[1] << 4) | (v[2] >> 2))))
				return false;
			if (v[3] == -2) {
				if (v[2] & 3)
					return false;
				ended = true;
			} else if (v[3] < 0 || !result.put(cast(char)((v[2] << 6) | v[3])))
				return false;
		}
		count = 0;
	}
	return count == 0 && result.used > 0;
}
// Exact zlib public C ABI. Opaque allocator callbacks are null (zlib default).
private struct ZStream {
	const(ubyte)* nextIn;
	uint availIn;
	c_ulong totalIn;
	ubyte* nextOut;
	uint availOut;
	c_ulong totalOut;
	char* msg;
	void* state;
	void* allocFn, freeFn, opaque;
	int dataType;
	c_ulong adler, reserved;
}

extern (C) nothrow @nogc {
	private const(char)* zlibVersion();
	private int inflateInit2_(ZStream*, int, const(char)*, int);
	private int inflate(ZStream*, int);
	private int inflateEnd(ZStream*);
}
private bool inflateRaw(const(char)[] source, ref Bytes result) nothrow @nogc
{
	if (!source.length || source.length > uint.max)
		return false;
	ZStream z;
	z.nextIn = cast(const(ubyte)*) source.ptr;
	z.availIn = cast(uint) source.length;
	if (inflateInit2_(&z, -15, zlibVersion(), cast(int) ZStream.sizeof) != 0)
		return false;
	scope (exit)
		inflateEnd(&z);
	size_t wanted = 4096;
	for (;;) {
		if (!result.reserve(wanted))
			return false;
		z.nextOut = cast(ubyte*) result.writable.ptr + result.used;
		z.availOut = cast(uint)(result.capacity - result.used);
		const before = z.totalOut, consumed = z.totalIn;
		const status = inflate(&z, 0);
		result.used = cast(size_t) z.totalOut;
		if (status == 1)
			return z.availIn == 0 && result.used > 0;
		if (status != 0 || result.used > maxDrawioBytes || (z.totalOut == before
				&& z.totalIn == consumed))
			return false;
		if (z.availOut == 0) {
			if (result.capacity == maxDrawioBytes)
				return false;
			wanted = min(maxDrawioBytes, result.capacity + max(cast(size_t) 4096,
					result.capacity / 2));
		} else
			wanted = result.capacity;
	}
}

package bool decodeCompressedPage(const(char)[] text, ref Bytes output) nothrow @nogc
{
	Bytes encoded, raw;
	if (!base64(text, encoded) || !inflateRaw(encoded.text, raw))
		return false;
	auto input = raw.text;
	for (size_t i = 0; i < input.length;) {
		char c = input[i++];
		if (c == '%') {
			if (input.length - i < 2)
				return false;
			const a = hex(input[i]), b = hex(input[i + 1]);
			i += 2;
			if (a < 0 || b < 0)
				return false;
			c = cast(char)((a << 4) | b);
		}
		if (!output.put(c))
			return false;
	}
	return validUtf8(output.text);
}
