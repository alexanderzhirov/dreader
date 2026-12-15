/// CommonMark label normalization: Unicode case folding and whitespace.
module reader.markdown.native.reference_labels;

import reader.markdown.unicode : decode, encode;
import reader.markdown.native.casefold : foldCodepoint;
import core.stdc.string : memcpy;

package(reader.markdown):
nothrow:

enum size_t maxLabelCharacters = 999;
// At most three folded scalars per source scalar, four UTF-8 bytes each.
enum size_t maxFoldedLabelBytes = maxLabelCharacters * 3 * 4;

// Unicode Zs plus ASCII whitespace. This deliberately excludes line/paragraph
// separators, NEL and BOM (not CommonMark Unicode whitespace for labels).
bool labelSpace(uint cp) pure @safe
{
	return (cp >= 9 && cp <= 13) || cp == 0x20 || cp == 0xA0 || cp == 0x1680
		|| (cp >= 0x2000 && cp <= 0x200A) || cp == 0x202F || cp == 0x205F || cp == 0x3000;
}

/// Backslash escapes and HTML references are literal for label comparison.
/// They are decoded only when emitting display text or a destination/title.
bool normalizeLabel(const(char)[] label, ref char[maxFoldedLabelBytes] storage, out size_t written)
{
	if (label.length > maxLabelCharacters * 4)
		return false;
	size_t count;
	bool pendingSpace;
	while (label.length) {
		uint cp;
		if (!decode(label, cp) || ++count > maxLabelCharacters)
			return false;
		if (labelSpace(cp)) {
			if (written)
				pendingSpace = true;
			continue;
		}
		if (pendingSpace) {
			if (written == storage.length)
				return false;
			storage[written++] = ' ';
			pendingSpace = false;
		}
		uint[3] folded;
		const n = foldCodepoint(cp, folded);
		foreach (scalar; folded[0 .. n]) {
			char[4] bytes;
			const width = encode(scalar, bytes);
			if (width > storage.length - written)
				return false;
			memcpy(storage.ptr + written, bytes.ptr, width);
			written += width;
		}
	}
	return written != 0;
}
