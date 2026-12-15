// Byte-exact bounded cache filename and record codec; no filesystem access.
module reader.native_diagrams.record;

import std.algorithm.comparison : equal;

enum size_t maxDiagramSourceBytes = 256 * 1024;
enum size_t maxDiagramSvgBytes = 4 * 1024 * 1024;
private enum string diagramEngineVersion = "quickjs-mermaid-v1";
enum string nativeDiagramVersion = diagramEngineVersion
	~ ";pack=89234097324701fcab6d5d9013cf0d65f0afa12d1dbcfd2e4050e4db1fd9a102;"
	~ "font=a0bf60ef0f83c5ed4d7a75d45838548b1f6873372dfac88f71804491898d138f;"
	~ "dagre-strict-classic-mono20-wrap456-edge14";
/// Mermaid text size in the cached SVG (pbengine.mermaid `mermaidFontPx`;
/// the worker asserts they agree). A viewer shows it at reading size at 100%.
enum uint diagramFontPx = 20;
package enum size_t maxVersionBytes = 512;
package enum size_t recordLength = 8 + 4 * 3 + 8;
private enum string magic = "PB74SVG1";

/// This is a local cache index/checksum, not authentication. A key collision
/// can only cause an eviction/miss, never reuse a different source: fingerprint
/// and source bytes are compared verbatim when opening a record.
private enum ulong seed = 14695981039346656037UL;
private pure nothrow @nogc @safe ulong hashBytes(ulong h, const(char)[] data)
{
	foreach (const value; data) {
		h ^= cast(ubyte) value;
		h *= 1099511628211UL;
	}
	return h;
}

private pure nothrow @nogc @safe ulong framed(ulong h, const(char)[] data)
{
	// Distinct field boundaries, even if one contains arbitrary NUL bytes.
	ulong count = data.length;
	foreach (i; 0 .. 8) {
		h ^= cast(ubyte) count;
		h *= 1099511628211UL;
		count >>= 8;
	}
	return hashBytes(h, data);
}

package pure nothrow @nogc @safe ulong cacheKey(const(char)[] fingerprint, const(char)[] source)
{
	return framed(framed(seed, fingerprint), source);
}

package pure nothrow @nogc @safe ulong checksum(const(char)[] fingerprint,
		const(char)[] source, const(char)[] svg)
{
	return framed(cacheKey(fingerprint, source), svg);
}

package pure nothrow @nogc @safe void keyHex(ulong hash, ref char[16] output)
{
	enum string digits = "0123456789abcdef";
	foreach_reverse (ref value; output) {
		value = digits[cast(size_t)(hash & 15)];
		hash >>= 4;
	}
}

package enum string cacheNamePrefix = ".native-svg-";
package enum string cacheNameSuffix = ".cache";
package enum size_t cacheNameLength = cacheNamePrefix.length + 16 + cacheNameSuffix.length;

package pure nothrow @nogc @safe bool isCacheName(const(char)[] name)
{
	if (name.length != cacheNameLength
			|| !equal(cast(const(ubyte)[]) name[0 .. cacheNamePrefix.length],
				cast(const(ubyte)[]) cacheNamePrefix)
			|| !equal(cast(const(ubyte)[]) name[$ - cacheNameSuffix.length .. $],
				cast(const(ubyte)[]) cacheNameSuffix))
		return false;
	foreach (c; name[cacheNamePrefix.length .. $ - cacheNameSuffix.length])
		if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')))
			return false;
	return true;
}

package pure nothrow @nogc @safe void makeCacheName(ulong key, ref char[cacheNameLength] name)
{
	char[16] hex;
	keyHex(key, hex);
	foreach (i, ch; cacheNamePrefix)
		name[i] = ch;
	foreach (i, ch; hex)
		name[cacheNamePrefix.length + i] = ch;
	foreach (i, ch; cacheNameSuffix)
		name[cacheNamePrefix.length + hex.length + i] = ch;
}

private pure @nogc nothrow @safe void putLe(char[] output, ulong value)
{
	foreach (ref byteValue; output) {
		byteValue = cast(char) value;
		value >>= 8;
	}
}

private pure @nogc nothrow @safe ulong getLe(const(char)[] input)
{
	ulong result;
	foreach_reverse (value; input)
		result = (result << 8) | cast(ubyte) value;
	return result;
}

package struct RecordHeader {
	uint versionBytes, sourceBytes, svgBytes;
	ulong checksumValue;
}

package pure @nogc nothrow @safe void makeHeader(const RecordHeader h, ref char[recordLength] output)
{
	foreach (i, ch; magic)
		output[i] = ch;
	putLe(output[8 .. 12], h.versionBytes);
	putLe(output[12 .. 16], h.sourceBytes);
	putLe(output[16 .. 20], h.svgBytes);
	putLe(output[20 .. 28], h.checksumValue);
}

package pure @nogc nothrow @safe bool parseHeader(const ref char[recordLength] input,
		out RecordHeader h)
{
	if (!equal(cast(const(ubyte)[]) input[0 .. 8], cast(const(ubyte)[]) magic))
		return false;
	h = RecordHeader(cast(uint) getLe(input[8 .. 12]),
			cast(uint) getLe(input[12 .. 16]), cast(uint) getLe(input[16 .. 20]),
			getLe(input[20 .. 28]));
	return h.versionBytes > 0 && h.versionBytes <= maxVersionBytes && h.sourceBytes > 0
		&& h.sourceBytes <= maxDiagramSourceBytes && h.svgBytes > 0
		&& h.svgBytes <= maxDiagramSvgBytes;
}
