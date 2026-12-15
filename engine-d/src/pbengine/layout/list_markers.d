/// List item markers ("•", "12."). A marker hangs in the item's margin,
/// right-aligned to the item's text column, on the baseline of the item's
/// first line wherever that line comes from: the item's own text, a
/// paragraph, a nested item or a box placed at its top.
module pbengine.layout.list_markers;

import pbengine.layout.tokens : GlyphToken;

package(pbengine.layout):

/// Bullet, or the decimal number and its period.
dchar[] markerScalars(uint index, bool ordered, return ref dchar[maxMarkerScalars] buffer) pure nothrow @safe @nogc
{
	if (!ordered) {
		buffer[0] = '•';
		return buffer[0 .. 1];
	}
	size_t pos = buffer.length;
	buffer[--pos] = '.';
	do {
		buffer[--pos] = cast(dchar)('0' + index % 10);
		index /= 10;
	}
	while (index);
	return buffer[pos .. $];
}

/// Ten digits of uint.max and the period.
enum maxMarkerScalars = 11;

unittest {
	dchar[maxMarkerScalars] buffer;
	assert(markerScalars(7, false, buffer) == "•"d);
	assert(markerScalars(0, true, buffer) == "0."d);
	assert(markerScalars(1234, true, buffer) == "1234."d);
	assert(markerScalars(uint.max, true, buffer) == "4294967295."d);
}

/// A measured marker waiting for its item's first line.
struct PendingMarker {
	GlyphToken[maxMarkerScalars] glyphs;
	ubyte count;
	long pen64; // where the marker's first glyph starts
	int clipLeft, clipRight; // the list item box
	int ascent, descent;
}

mixin template ListMarkers() {
	import pbengine.layout.list_markers : PendingMarker, markerScalars, maxMarkerScalars;
	import pbengine.layout.style : Style;
	import pbengine.layout.tokens : GlyphToken;
	import std.algorithm.comparison : max;

	/// Markers of the items whose first line is still to come, outermost
	/// first: an item that starts with a nested item shares its line.
	private PendingMarker[] markers;

nothrow:
	/// Measures the marker of item `index` and moves the item's text right
	/// of the widest marker of its list (numbered up to `last`), so every
	/// line of every item starts in one column. A box too narrow for that
	/// keeps the marker as inline text.
	bool beginItemMarker(uint index, uint last, bool ordered, Style style)
	{
		dchar[maxMarkerScalars] scalars, widest;
		PendingMarker marker;
		long width64, widest64;
		foreach (cp; markerScalars(index, ordered, scalars)) {
			auto token = marker.glyphs[marker.count];
			if (!measure(cp, style, token))
				return false;
			marker.glyphs[marker.count++] = token;
			width64 += token.advance64;
			marker.ascent = max(marker.ascent, token.ascent);
			marker.descent = max(marker.descent, token.descent);
		}
		foreach (cp; markerScalars(max(index, last), ordered, widest)) {
			GlyphToken token;
			if (!measure(cp, style, token))
				return false;
			widest64 += token.advance64;
		}
		GlyphToken gap;
		if (!measure(' ', style, gap))
			return false;
		const hang = (max(width64, widest64) + gap.advance64 + 63) / 64;
		if (left + hang >= right)
			return inlineMarker(index, ordered, style);
		const text = left + cast(int) hang;
		marker.pen64 = cast(long) text * 64 - gap.advance64 - width64;
		marker.clipLeft = left;
		marker.clipRight = right;
		markers ~= marker;
		left = text;
		return true;
	}

	/// Whether the marker begun for an item at `outer` pending markers is
	/// still waiting for a line.
	bool itemMarkerPending(size_t outer) const
	{
		return markers.length > outer;
	}

	/// Widens a line's extent to fit the pending markers painted on it.
	void markerExtent(ref int up, ref int down) const
	{
		foreach (const ref marker; markers) {
			up = max(up, marker.ascent);
			down = max(down, marker.descent);
		}
	}

	/// Paints the pending markers on a line with this baseline (screen row)
	/// and forgets them; a measuring pass only forgets them.
	bool settleMarkers(long baseline)
	{
		scope (exit) {
			markers.length = 0;
			markers.assumeSafeAppend(); // the next items reuse the storage
		}
		if (measuring)
			return true;
		foreach (ref marker; markers) {
			long pen64 = marker.pen64;
			foreach (ref glyph; marker.glyphs[0 .. marker.count]) {
				bool painted;
				if (!paintGlyph(glyph, pen64, baseline, marker.clipLeft,
						marker.clipRight, painted))
					return false;
				if (painted)
					++result.paintedGlyphs;
				pen64 += glyph.advance64;
			}
		}
		return true;
	}

	/// Markers of an item that starts with a box (a diagram, a table) stand
	/// where a line of text at the box's top would have them.
	bool markersAtTop()
	{
		int up;
		foreach (const ref marker; markers)
			up = max(up, marker.ascent);
		return !markers.length || settleMarkers(cast(long) y + up - options.scrollY);
	}

	/// The marker as the item's leading text, for a box too narrow to hang it.
	bool inlineMarker(uint index, bool ordered, Style style)
	{
		if (!ordered)
			return emit("• ", style);
		char[maxMarkerScalars + 1] buffer;
		size_t pos = buffer.length;
		buffer[--pos] = ' ';
		buffer[--pos] = '.';
		do {
			buffer[--pos] = cast(char)('0' + index % 10);
			index /= 10;
		}
		while (index);
		return emit(buffer[pos .. $], style);
	}
}
