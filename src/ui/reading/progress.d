/// Source-weighted document progress. Only the current section has a measured
/// layout height: measuring all others would defeat lazy reading.
module ui.reading.progress;

import reader.markdown : Document;
import reader.navigation : Position;
import std.algorithm.comparison : min;

pure nothrow @nogc @safe double documentProgress(const(Document) document,
		Position position, uint maxScroll, bool atEnd)
{
	if (document is null || position.section >= document.sections.length)
		return 0;
	// A continuous viewport can include the entire last section while its
	// top anchor is still in an earlier one. Likewise a one-page book both
	// starts and ends in the opening viewport: its whole content is visible.
	if (atEnd)
		return 1;

	const fraction = maxScroll && position.offset >= 0 ? min(1.0,
			position.offset / cast(double) maxScroll) : 0.0;
	const ref section = document.sections[position.section];
	// Exact section boundaries in the original UTF-8 source, interpolated
	// by the known scroll distance within the active section. Short pages
	// start on their boundary, do not report an entire section read at once.
	if (document.sourceBytes && section.sourceOffset <= document.sourceBytes
			&& section.sourceLength <= document.sourceBytes - section.sourceOffset) {
		return min(1.0,
				(cast(double) section.sourceOffset + fraction * section.sourceLength) / document
					.sourceBytes);
	}
	// Test-only reference parser and synthetic models have no source spans.
	return min(1.0, (position.section + fraction) / document.sections.length);
}
