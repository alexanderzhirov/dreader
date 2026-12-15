// Pure reading positions and page/section navigation. No renderer or I/O.
module reader.navigation.position;

import std.algorithm.comparison : min, max;

struct Position {
	size_t section = 0;
	double offset = 0.0; // CSS pixels in this section
}

// When toEnd is set, load target.section at zero, then scroll to its actual
// maximum offset (which is known only after that section's layout).
struct PagePlan {
	Position target;
	bool toEnd = false;
	bool changed = false;
}

// Bounds guard corrupt bookmarks and suspicious layout metrics while leaving
// room for long sections. They are independent of the target pointer width.
enum double maxPositionOffset = 4_294_967_295.0;
private enum double pageEpsilon = 0.5;

pure nothrow @nogc @safe bool validPosition(Position position, size_t sectionCount)
{
	return position.section < sectionCount && position.offset >= 0.0
		&& position.offset <= maxPositionOffset;
}

private pure nothrow @nogc @safe double boundedOffset(double value, double maximum)
{
	// Unordered NaNs also fail these comparisons. Never propagate them.
	if (!(maximum >= 0.0))
		maximum = 0.0;
	maximum = min(maximum, maxPositionOffset);
	if (!(value >= 0.0))
		return 0.0;
	return min(value, maximum);
}

pure nothrow @nogc @safe Position clampPosition(Position position,
		size_t sectionCount, double maxScroll)
{
	if (sectionCount == 0)
		return Position.init;
	// Invalid section indices don't carry an offset into a different section.
	if (position.section >= sectionCount)
		return Position(sectionCount - 1, 0.0);
	return Position(position.section, boundedOffset(position.offset, maxScroll));
}

pure nothrow @nogc @safe Position stepSection(Position position, size_t sectionCount, int direction)
{
	if (sectionCount == 0)
		return Position.init;
	auto current = clampPosition(position, sectionCount, maxPositionOffset);
	if (direction > 0 && current.section < sectionCount - 1)
		return Position(current.section + 1, 0.0);
	if (direction < 0 && current.section > 0)
		return Position(current.section - 1, 0.0);
	return current;
}

// A page advances 90% of the viewport (one short overlap to retain context).
// No document is loaded by this pure planner; the caller executes the result.
pure nothrow @nogc @safe PagePlan pageStep(Position position,
		size_t sectionCount, double maxScroll, double viewport, int direction)
{
	auto current = clampPosition(position, sectionCount, maxScroll);
	if (sectionCount == 0 || direction == 0 || !(viewport > 0.0 && viewport <= maxPositionOffset))
		return PagePlan(current, false, false);

	maxScroll = boundedOffset(maxScroll, maxPositionOffset);
	const distance = viewport >= 50.0 ? viewport * 0.9 : viewport;
	if (direction > 0) {
		if (maxScroll - current.offset > pageEpsilon)
			return PagePlan(Position(current.section,
					min(current.offset + distance, maxScroll)), false, true);
		if (current.section < sectionCount - 1)
			return PagePlan(Position(current.section + 1, 0.0), false, true);
	} else {
		if (current.offset > pageEpsilon)
			return PagePlan(Position(current.section,
					max(current.offset - distance, 0.0)), false, true);
		if (current.section > 0)
			return PagePlan(Position(current.section - 1, 0.0), true, true);
	}
	return PagePlan(current, false, false);
}
