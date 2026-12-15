/// Native grayscale controls built on the same pixel surface as document text.
module ui.widgets.painter;

import pbengine.surface : GraySurface;
import pbengine.font : Font;
import ui.widgets.geometry : Rect, ScreenGeometry;
import ui.widgets.text : TextAlign, drawLine, drawWrapped;
import ui.widgets.hit_regions : HitRegions;
import ui.widgets.media_scaler : paintScaledMedia;
import ui.contract : UiAction;

enum ubyte ink = 18, paper = 255, muted = 84, lineShade = 180, wash = 236;

final class Painter {
	GraySurface* surface;
	Font* regular;
	Font* mono;
	HitRegions hits;
	ScreenGeometry geometry;

	this(GraySurface* surface, Font* regular, Font* mono, HitRegions hits)
	{
		this.surface = surface;
		this.regular = regular;
		this.mono = mono;
		this.hits = hits;
		geometry = ScreenGeometry(surface.width, surface.height);
	}

	int px(int value) const pure nothrow
	{
		return geometry.px(value);
	}

	void fill(Rect box, ubyte shade) nothrow
	{
		surface.fillRect(box.x, box.y, box.w, box.h, shade);
	}

	void frame(Rect box, ubyte shade = lineShade, int width = 0) nothrow
	{
		if (box.empty)
			return;
		width = width ? width : px(3);
		fill(Rect(box.x, box.y, box.w, width), shade);
		fill(Rect(box.x, box.bottom - width, box.w, width), shade);
		fill(Rect(box.x, box.y, width, box.h), shade);
		fill(Rect(box.right - width, box.y, width, box.h), shade);
	}

	void horizontal(int x, int right, int y, ubyte shade = lineShade) nothrow
	{
		fill(Rect(x, y, right - x, px(2)), shade);
	}

	void vertical(int x, int y, int bottom, ubyte shade = lineShade) nothrow
	{
		fill(Rect(x, y, px(2), bottom - y), shade);
	}

	void text(Rect box, scope const(char)[] value, int size, ubyte shade = ink,
			TextAlign alignment = TextAlign.left, bool bold = false,
			bool monospace = false, bool ellipsis = true)
	{
		auto f = monospace ? mono : regular;
		if (f.setSize(cast(uint) px(size)))
			drawLine(*surface, *f, box, value, shade, alignment, bold, ellipsis);
	}

	size_t wrapped(Rect box, scope const(char)[] value, int size, ubyte shade = ink,
			bool monospace = false, bool bold = false, int line = 0)
	{
		auto f = monospace ? mono : regular;
		if (!f.setSize(cast(uint) px(size)))
			return 0;
		return drawWrapped(*surface, *f, box, value, px(line ? line : size * 3 / 2), shade, bold);
	}

	/// Resting buttons share one neutral outline style. Only a genuine
	/// touch may invert the control; persistent values are shown by labels.
	void button(Rect box, string label, UiAction action, size_t index = 0, int textSize = 32)
	{
		if (box.empty)
			return;
		fill(box, paper);
		frame(box, muted, px(3));
		text(box.inset(px(12), 0), label, textSize, ink, TextAlign.center);
		hits.add(box, action, index, true);
	}

	/// Invisible hit zones (e.g. document body) do not flash on a swipe.
	/// Painted, non-button controls such as header icons opt into feedback.
	void tap(Rect box, UiAction action, size_t index = 0, bool feedback = false)
	{
		hits.add(box, action, index, feedback);
	}

	/// Copy a full borrowed reader frame pixel-exactly inside a clipped
	/// destination. A size mismatch is rejected instead of silently scaling.
	bool copy(Rect to, const(GraySurface)* from)
	{
		if (from is null || !from.valid || to.w != from.width
				|| to.h != from.height || to.intersect(geometry.screen) != to)
			return false;
		auto output = surface.pixels;
		const source = from.pixels;
		foreach (row; 0 .. to.h) {
			const offset = cast(size_t)(to.y + row) * surface.width + to.x;
			const start = cast(size_t) row * from.width;
			output[offset .. offset + to.w] = source[start .. start + to.w];
		}
		return true;
	}

	/// Media scaled by `scale` with the fractional center in the middle of
	/// the viewport (centered when smaller), clipped to the viewport.
	void media(Rect viewport, const(GraySurface)* from, double scale, double centerX, double centerY)
	{
		paintScaledMedia(*surface, viewport, from, scale, centerX, centerY);
	}
}
