/// Screen geometry shared by the native session and UI renderer.
module ui.widgets.geometry;

import std.algorithm.comparison : max, min;

struct Rect {
	int x, y, w, h;

	@property int right() const pure nothrow @nogc
	{
		return x + w;
	}

	@property int bottom() const pure nothrow @nogc
	{
		return y + h;
	}

	@property bool empty() const pure nothrow @nogc
	{
		return w <= 0 || h <= 0;
	}

	bool contains(int px, int py) const pure nothrow @nogc
	{
		return !empty && px >= x && py >= y && px < right && py < bottom;
	}

	Rect inset(int horizontal, int vertical) const pure nothrow @nogc
	{
		return Rect(x + horizontal, y + vertical, max(0, w - 2 * horizontal),
				max(0, h - 2 * vertical));
	}

	Rect intersect(Rect other) const pure nothrow @nogc
	{
		immutable left = max(x, other.x), top = max(y, other.y);
		return Rect(left, top, max(0, min(right, other.right) - left), max(0,
				min(bottom, other.bottom) - top));
	}
}

struct ScreenGeometry {
	int width, height;
	this(uint width, uint height) pure nothrow
	{
		this.width = cast(int) width;
		this.height = cast(int) height;
	}

	// Native units reference the short edge of the PB740 regardless of
	// orientation. Relative dimensions remain useful in host preview tests.
	int px(int logical) const pure nothrow
	{
		return max(1, cast(int)((cast(long) min(width, height) * logical + 702) / 1404));
	}

	@property Rect screen() const pure nothrow
	{
		return Rect(0, 0, width, height);
	}

	@property Rect header() const pure nothrow
	{
		return Rect(0, 0, width, px(96));
	}

	@property Rect footer() const pure nothrow
	{
		return Rect(0, height - px(104), width, px(104));
	}

	@property Rect reader() const pure nothrow
	{
		return Rect(0, header.bottom, width, max(0, footer.y - header.bottom));
	}

	@property Rect body() const pure nothrow
	{
		return reader.inset(px(48), 0);
	}
}

Rect readerRect(uint width, uint height) pure nothrow
{
	return ScreenGeometry(width, height).reader;
}

unittest {
	assert(readerRect(1404, 1872) == Rect(0, 96, 1404, 1672));
	assert(readerRect(1872, 1404) == Rect(0, 96, 1872, 1204));
	assert(readerRect(702, 936) == Rect(0, 48, 702, 836));
	assert(!Rect(1, 1, 3, 3).contains(4, 2));
	assert(Rect(1, 1, 4, 4).intersect(Rect(3, 2, 4, 2)) == Rect(3, 2, 2, 2));
}
