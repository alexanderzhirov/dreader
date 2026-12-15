// Fixed-size reading-position record codec; no filesystem dependencies.
module reader.navigation.record;

import std.algorithm.comparison : equal;
import reader.navigation.position : Position, validPosition;

enum PositionLoadResult : ubyte {
	ok,
	missing,
	stale,
	invalid,
	ioError
}

private enum string magic = "PB740POS1 ";
private enum size_t hashAt = magic.length;
private enum size_t sectionAt = hashAt + 17;
private enum size_t offsetAt = sectionAt + 17;
private enum size_t checksumAt = offsetAt + 17;
package(reader.navigation) enum size_t recordLength = checksumAt + 17;
private enum string digits = "0123456789abcdef";

package(reader.navigation) pure nothrow @nogc @safe ulong fingerprint(const(char)[] bytes)
{
	// Local cache key/checksum, not a cryptographic authentication mechanism.
	ulong result = 14695981039346656037UL; // FNV-1a
	foreach (value; bytes) {
		result ^= cast(ubyte) value;
		result *= 1099511628211UL;
	}
	return result;
}

// Direct slice assignment on some LDC configurations emits
// _d_array_slice_copy in BetterC; the checked loop has no runtime dependency.
package(reader.navigation) pure nothrow @nogc @safe void copyExact(char[] dest, const(char)[] source)
{
	assert(dest.length == source.length);
	foreach (i, value; source)
		dest[i] = value;
}

package(reader.navigation) pure nothrow @nogc @safe void putHex(char[] output, ulong value)
{
	assert(output.length == 16);
	foreach_reverse (ref digit; output) {
		digit = digits[value & 15];
		value >>= 4;
	}
}

private pure nothrow @nogc @safe bool getHex(const(char)[] input, out ulong value)
{
	value = 0;
	if (input.length != 16)
		return false;
	foreach (digit; input) {
		if (digit >= '0' && digit <= '9')
			value = (value << 4) | cast(ulong)(digit - '0');
		else if (digit >= 'a' && digit <= 'f')
			value = (value << 4) | cast(ulong)(digit - 'a' + 10);
		else
			return false;
	}
	return true;
}

// Persist the exact IEEE-754 representation using ASCII hex. This avoids
// architecture-sized binary records, locale-sensitive decimals, and unbounded
// conversion/parsing. A checksum covers all fields.
private union DoubleBits {
	double offset;
	ulong bits;
}

static assert(double.sizeof == ulong.sizeof);

package(reader.navigation) pure nothrow @nogc void makeRecord(
		ref char[recordLength] record, ulong contentHash, Position position)
{
	copyExact(record[0 .. magic.length], magic);
	putHex(record[hashAt .. hashAt + 16], contentHash);
	record[sectionAt - 1] = ' ';
	putHex(record[sectionAt .. sectionAt + 16], cast(ulong) position.section);
	record[offsetAt - 1] = ' ';
	DoubleBits offset;
	offset.offset = position.offset;
	putHex(record[offsetAt .. offsetAt + 16], offset.bits);
	record[checksumAt - 1] = ' ';
	putHex(record[checksumAt .. checksumAt + 16], fingerprint(record[0 .. checksumAt]));
	record[$ - 1] = '\n';
}

package(reader.navigation) pure nothrow @nogc PositionLoadResult parseRecord(
		const(char)[] record, ulong contentHash, size_t sectionCount, ref Position output)
{
	if (record.length != recordLength
			|| !equal(cast(const(ubyte)[]) record[0 .. magic.length], cast(const(ubyte)[]) magic)
			|| record[sectionAt - 1] != ' '
			|| record[offsetAt - 1] != ' ' || record[checksumAt - 1] != ' ' || record[$ - 1] != '\n')
		return PositionLoadResult.invalid;

	ulong hash, section, bits, checksum;
	if (!getHex(record[hashAt .. hashAt + 16], hash)
			|| !getHex(record[sectionAt .. sectionAt + 16], section)
			|| !getHex(record[offsetAt .. offsetAt + 16], bits)
			|| !getHex(record[checksumAt .. checksumAt + 16], checksum)
			|| checksum != fingerprint(record[0 .. checksumAt]))
		return PositionLoadResult.invalid;
	if (hash != contentHash)
		return PositionLoadResult.stale;
	if (section > size_t.max)
		return PositionLoadResult.invalid;
	DoubleBits offset;
	offset.bits = bits;
	auto position = Position(cast(size_t) section, offset.offset);
	if (!validPosition(position, sectionCount))
		return PositionLoadResult.invalid;
	output = position;
	return PositionLoadResult.ok;
}
