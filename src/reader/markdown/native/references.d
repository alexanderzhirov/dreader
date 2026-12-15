/// Bounded, ownable reference index, independent of block and inline syntax.
/// The first definition wins, and returned slices live until disposal.
module reader.markdown.native.references;

public import reader.markdown.native.reference_definition : ReferenceDefinition, parseDefinition;
import reader.markdown.native.reference_labels : normalizeLabel, maxFoldedLabelBytes;
import reader.markdown.native.footnotes : FootnoteStore;
import core.exception : OutOfMemoryError;

package(reader.markdown):
nothrow:

enum size_t maxReferences = 65_536;
enum size_t maxReferenceBytes = 16 * 1024 * 1024;
private enum size_t maxProbe = 512;

private struct Entry {
nothrow:
	ulong hash;
	string bytes;
	uint labelLength, destinationLength, titleLength;

	@property const(char)[] label() const
	{
		return bytes[0 .. labelLength];
	}

	@property const(char)[] destination() const
	{
		return bytes[labelLength .. cast(size_t) labelLength + destinationLength];
	}

	@property const(char)[] title() const
	{
		const offset = cast(size_t) labelLength + destinationLength;
		return bytes[offset .. offset + titleLength];
	}
}

// FNV-1a followed by a mixing avalanche for distribution across a
// power-of-two index. Probe count also has a hard bound on hostile input.
private ulong labelHash(const(char)[] text) pure @safe
{
	ulong hash = 0xCBF29CE484222325;
	foreach (byte_; cast(const(ubyte)[]) text) {
		hash ^= byte_;
		hash *= 0x100000001B3;
	}
	hash ^= hash >> 30;
	hash *= 0xBF58476D1CE4E5B9;
	hash ^= hash >> 27;
	hash *= 0x94D049BB133111EB;
	return hash ^ (hash >> 31);
}

final class ReferenceStore {
nothrow:
	/// GitHub footnote definitions (reader dialect only, else null).
	FootnoteStore footnotes;
	private Entry[] table;
	private size_t capacity, count, ownedBytes;
	bool failed;

	@property size_t length() const
	{
		return count;
	}

	void dispose()
	{
		table = null;
		capacity = count = ownedBytes = 0;
		failed = false;
	}

	private bool fail()
	{
		failed = true;
		return false;
	}

	private static bool locate(Entry[] entries, size_t size, ulong hash,
			const(char)[] label, out size_t position)
	{
		const mask = size - 1;
		position = cast(size_t) hash & mask;
		for (size_t probes = 0; probes < maxProbe && probes < size; ++probes) {
			const ref entry = entries[position];
			if (entry.bytes is null || (entry.hash == hash && entry.label == label))
				return true;
			position = (position + 1) & mask;
		}
		return false;
	}

	private bool reserve()
	{
		if (capacity && count + 1 <= capacity / 2)
			return true;
		const next = capacity ? capacity * 2 : 64;
		if (next > maxReferences * 2)
			return fail();
		Entry[] replacement;
		try
			replacement = new Entry[next];
		catch (OutOfMemoryError) {
			return fail();
		}
		foreach (ref source; table[0 .. capacity]) {
			if (source.bytes is null)
				continue;
			size_t position;
			if (!locate(replacement, next, source.hash, source.label, position)) {
				return fail();
			}
			replacement[position] = source;
		}
		table = replacement;
		capacity = next;
		return true;
	}

	bool add(const(char)[] label, const(char)[] destination, const(char)[] title = null)
	{
		if (failed)
			return false;
		char[maxFoldedLabelBytes] normalized = void;
		size_t length;
		if (!normalizeLabel(label, normalized, length))
			return false;
		const key = normalized[0 .. length];
		const hash = labelHash(key);
		size_t position;
		if (capacity) {
			if (!locate(table, capacity, hash, key, position))
				return fail();
			if (table[position].bytes !is null)
				return true;
		}
		if (count == maxReferences)
			return fail();
		if (length > maxReferenceBytes - ownedBytes || destination.length > maxReferenceBytes - ownedBytes - length
				|| title.length > maxReferenceBytes - ownedBytes - length - destination.length)
			return fail();
		if (!reserve() || !locate(table, capacity, hash, key, position))
			return fail();
		const total = length + destination.length + title.length;
		char[] buffer;
		try
			buffer = new char[total];
		catch (OutOfMemoryError) {
			return fail();
		}
		buffer[0 .. length] = key;
		buffer[length .. length + destination.length] = destination;
		buffer[length + destination.length .. $] = title;
		auto bytes = cast(string) buffer; // no mutable alias escapes
		table[position] = Entry(hash, bytes, cast(uint) length,
				cast(uint) destination.length, cast(uint) title.length);
		++count;
		ownedBytes += total;
		return true;
	}

	bool lookup(const(char)[] label, out const(char)[] destination, out const(char)[] title)
	{
		if (failed || !capacity)
			return false;
		char[maxFoldedLabelBytes] normalized = void;
		size_t length;
		if (!normalizeLabel(label, normalized, length))
			return false;
		const key = normalized[0 .. length];
		size_t position;
		if (!locate(table, capacity, labelHash(key), key, position))
			return fail();
		const ref entry = table[position];
		if (entry.bytes is null)
			return false;
		destination = entry.destination;
		title = entry.title;
		return true;
	}
}
