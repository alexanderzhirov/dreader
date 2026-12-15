/// Topmost hit regions win, with all coordinates in physical screen pixels.
module ui.widgets.hit_regions;

import ui.contract : UiAction, UiHit;
import ui.widgets.geometry : Rect;

/// Positive-area region of a painted control; the target distinguishes
/// different rows which happen to use the same command.
struct FeedbackHit {
	Rect bounds;
	UiHit target;
}

private struct Region {
	Rect bounds;
	UiHit target;
	bool feedback;
}

final class HitRegions {
	private Region[] regions;

	void clear() nothrow
	{
		regions.length = 0;
	}

	void add(Rect bounds, UiAction action, size_t index = 0, bool feedback = false)
	{
		if (!bounds.empty && action != UiAction.none)
			regions ~= Region(bounds, UiHit(action, index), feedback);
	}

	UiHit hit(int x, int y) const nothrow
	{
		foreach_reverse (ref region; regions)
			if (region.bounds.contains(x, y))
				return region.target;
		return UiHit.init;
	}

	/// The same topmost region wins for feedback and activation. An
	/// invisible region must not expose an underlying painted control.
	bool feedbackAt(int x, int y, out FeedbackHit result) const nothrow
	{
		foreach_reverse (ref region; regions)
			if (region.bounds.contains(x, y)) {
				if (!region.feedback)
					return false;
				result = FeedbackHit(region.bounds, region.target);
				return true;
			}
		return false;
	}
}

unittest {
	auto hits = new HitRegions;
	hits.add(Rect(0, 0, 10, 20), UiAction.mediaAt);
	hits.add(Rect(0, 0, 3, 20), UiAction.previous);
	assert(hits.hit(2, 3).action == UiAction.previous);
	assert(hits.hit(3, 3).action == UiAction.mediaAt);
	assert(hits.hit(10, 3).action == UiAction.none);
	FeedbackHit result;
	assert(!hits.feedbackAt(2, 3, result));
	hits.add(Rect(1, 1, 4, 4), UiAction.apply, 7, true);
	assert(hits.feedbackAt(2, 3, result));
	assert(result.bounds == Rect(1, 1, 4, 4) && result.target == UiHit(UiAction.apply, 7));
	hits.add(Rect(2, 2, 1, 1), UiAction.back); // unpainted overlay
	assert(!hits.feedbackAt(2, 2, result));
	assert(hits.feedbackAt(1, 1, result));
	assert(!hits.feedbackAt(9, 19, result));
}
