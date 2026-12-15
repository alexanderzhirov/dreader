/// E Ink refresh planning independent of the device ABI.
module ui.platform.diff;

import std.algorithm.comparison : min, max;

struct DirtyRect {
	int x, y, width, height;
	@property bool empty() const pure nothrow @nogc
	{
		return width <= 0 || height <= 0;
	}
}

struct UpdatePlan {
	DirtyRect area;
	bool full;
	@property bool changed() const pure nothrow @nogc
	{
		return !area.empty;
	}
}

/// Resolve the smallest bounding rectangle of changed grayscale pixels.
/// Unchanged rows use the slice equality fast path; differing rows need
/// only two scans. Inputs are dimensions-checked before slicing.
DirtyRect changedBounds(const(ubyte)[] current, const(ubyte)[] previous, uint width, uint height)
{
	const total = cast(ulong) width * height;
	if (!width || !height || total != current.length || total != previous.length
			|| width > int.max || height > int.max)
		throw new Exception("Invalid display frame dimensions");
	uint left = width, top = height, right = 0, bottom = 0;
	foreach (uint y; 0 .. height) {
		const start = cast(size_t) y * width;
		const a = current[start .. start + width], b = previous[start .. start + width];
		if (a == b)
			continue;
		uint x = 0;
		while (a[x] == b[x])
			++x; // differs somewhere in this row
		left = min(left, x);
		uint end = width;
		while (a[end - 1] == b[end - 1])
			--end;
		right = max(right, end);
		top = min(top, y);
		bottom = y + 1;
	}
	if (right <= left)
		return DirtyRect.init;
	return DirtyRect(cast(int) left, cast(int) top, cast(int)(right - left),
			cast(int)(bottom - top));
}

/// Holds a snapshot of the most recent frame. A forced refresh is honored
/// even when pixels are identical. Only non-feedback partial updates count
/// toward the periodic full refresh limit. Invalidation (e.g. resume from native
/// keyboard) guarantees a complete repaint.
final class FrameHistory {
	private ubyte[] pixels;
	private uint width, height;
	private uint partialUpdates;
	private bool valid;

	void invalidate()
	{
		valid = false;
		partialUpdates = 0;
	}

	UpdatePlan plan(const(ubyte)[] frame, uint w, uint h, bool forceFull = false, uint fullEvery = 6)
	{
		const total = cast(ulong) w * h;
		if (!w || !h || total != frame.length || w > int.max || h > int.max)
			throw new Exception("Invalid display frame dimensions");
		const changedGeometry = w != width || h != height;
		const fullRect = DirtyRect(0, 0, cast(int) w, cast(int) h);
		if (forceFull || changedGeometry || !valid)
			return UpdatePlan(fullRect, true);
		auto dirty = changedBounds(frame, pixels, w, h);
		if (dirty.empty)
			return UpdatePlan.init;
		if (fullEvery && partialUpdates >= fullEvery - 1)
			return UpdatePlan(fullRect, true);
		return UpdatePlan(dirty, false);
	}

	/// Publish only after presenting to the display (or a test sink).
	/// Temporary button feedback does not advance the page refresh cadence.
	void commit(const(ubyte)[] frame, uint w, uint h, UpdatePlan update, bool countPartial = true)
	{
		if (!update.changed)
			return;
		if (pixels.length != frame.length)
			pixels.length = frame.length;
		if (!valid || update.full || width != w || height != h) {
			pixels[] = frame[];
		} else {
			const dirty = update.area;
			foreach (y; dirty.y .. dirty.y + dirty.height) {
				const start = cast(size_t) y * w + dirty.x;
				pixels[start .. start + dirty.width] = frame[start .. start + dirty.width];
			}
		}
		width = w;
		height = h;
		valid = true;
		if (update.full)
			partialUpdates = 0;
		else if (countPartial && partialUpdates < uint.max)
			++partialUpdates;
	}
}

unittest {
	ubyte[] a = new ubyte[30], b = new ubyte[30];
	assert(changedBounds(a, b, 6, 5).empty);
	a[1] = 21;
	a[26] = 42;
	const rect = changedBounds(a, b, 6, 5);
	assert(rect == DirtyRect(1, 0, 2, 5));
	auto history = new FrameHistory;
	auto first = history.plan(b, 6, 5, false, 2);
	assert(first.changed && first.full);
	history.commit(b, 6, 5, first);
	assert(!history.plan(b, 6, 5, false, 2).changed);
	auto partial = history.plan(a, 6, 5, false, 2);
	assert(partial.changed && !partial.full && partial.area == rect);
	history.commit(a, 6, 5, partial);
	assert(history.plan(b, 6, 5, false, 2).full);
	assert(history.plan(a, 6, 5, true, 2).full);
	history.invalidate();
	assert(history.plan(a, 6, 5).full);
	history.commit(b, 6, 5, history.plan(b, 6, 5), false); // actual full resets count
	foreach (_; 0 .. 3) {
		auto pressed = history.plan(a, 6, 5, false, 0);
		assert(pressed.changed && !pressed.full);
		history.commit(a, 6, 5, pressed, false);
		auto released = history.plan(b, 6, 5, false, 0);
		assert(released.changed && !released.full);
		history.commit(b, 6, 5, released, false);
	}
	auto page = history.plan(a, 6, 5, false, 2);
	assert(page.changed && !page.full);
	history.commit(a, 6, 5, page);
	assert(history.plan(b, 6, 5, false, 2).full);
}
