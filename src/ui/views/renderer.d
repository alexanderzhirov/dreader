/// UI painter and deterministic native hit testing. Owns only its display
/// surface and fonts; reading-session and media frames are borrowed per call.
module ui.views.renderer;

import ui.contract : UiPage, UiAction, UiHit, UiView;
import ui.widgets.geometry : Rect;
import ui.widgets.hit_regions : HitRegions, FeedbackHit;
import ui.widgets.painter : Painter;
import ui.views.reading : drawReading, drawMenu;
import ui.views.lists : drawList;
import ui.views.settings : drawSettings, drawAppearance;
import ui.views.code : drawCode;
import ui.views.media : drawMedia;
import ui.views.common : noticeBar;
import ui.views.splash : drawSplash;
import pbengine.surface : GraySurface, maxSurfaceDimension;
import pbengine.font : Font;
import std.string : toStringz;

final class UiRenderer {
	private GraySurface frame;
	private Font regular, mono;
	private HitRegions hitRegions;
	private Painter painter;
	private bool initialized;
	private UiPage renderedPage;
	private bool pressed;
	private FeedbackHit pressedHit;
	private int pressedX, pressedY;

	this()
	{
		hitRegions = new HitRegions;
	}

	bool open(string regularFontPath, string monoFontPath, uint width, uint height)
	{
		close();
		if (!regular.open(regularFontPath.toStringz, 34) || !mono.open(monoFontPath.toStringz, 34)) {
			close();
			return false;
		}
		initialized = true;
		if (!resize(width, height)) {
			close();
			return false;
		}
		return true;
	}

	bool resize(uint width, uint height)
	{
		if (!initialized || width < 160 || height < 160
				|| width > maxSurfaceDimension || height > maxSurfaceDimension)
			return false;
		pressed = false;
		painter = null;
		hitRegions.clear();
		if (!frame.create(width, height))
			return false;
		painter = new Painter(&frame, &regular, &mono, hitRegions);
		return true;
	}

	void close() nothrow
	{
		pressed = false;
		painter = null;
		hitRegions.clear();
		frame.dispose();
		regular.close();
		mono.close();
		initialized = false;
	}

	@property const(GraySurface)* surface() const nothrow
	{
		return frame.valid ? &frame : null;
	}

	UiHit hit(int x, int y) const nothrow
	{
		return hitRegions.hit(x, y);
	}

	@property bool isPressed() const nothrow
	{
		return pressed;
	}

	/// Inversion preserves anti-aliasing and text contrast.
	/// No other pixels or document state change.
	/// Applying it twice restores exactly the original pixels.
	private void invertFeedback(Rect bounds) nothrow
	{
		const visible = bounds.intersect(painter.geometry.screen);
		if (visible.empty)
			return;
		auto pixels = frame.pixels;
		foreach (y; visible.y .. visible.bottom) {
			const start = cast(size_t) y * frame.width + visible.x;
			foreach (ref pixel; pixels[start .. start + visible.w])
				pixel = cast(ubyte)(255 - pixel);
		}
	}

	/// Called on touch-down, before a gesture has become a tap. Only
	/// explicit painted controls may be inverted. True means redraw.
	bool pressAt(int x, int y) nothrow
	{
		if (!initialized || painter is null || !frame.valid)
			return false;
		FeedbackHit target;
		const found = painter.geometry.screen.contains(x, y) && hitRegions.feedbackAt(x, y, target);
		if (pressed && found && target == pressedHit)
			return false;
		const restored = releasePress();
		if (!found)
			return restored;
		pressedHit = target;
		pressedX = x;
		pressedY = y;
		pressed = true;
		invertFeedback(target.bounds);
		return true;
	}

	bool releasePress() nothrow
	{
		if (!pressed)
			return false;
		pressed = false;
		if (painter is null || !frame.valid)
			return false;
		invertFeedback(pressedHit.bounds);
		return true;
	}

	/// The launch splash on a fresh frame: no hit regions, no feedback.
	bool renderSplash(scope const(char)[] versionLine)
	{
		if (!initialized || painter is null || !frame.valid)
			return false;
		pressed = false;
		frame.clear();
		hitRegions.clear();
		return drawSplash(painter, versionLine);
	}

	bool render(ref const UiView view)
	{
		if (!initialized || painter is null || !frame.valid)
			return false;
		// Fresh pixels erase the previous inverse region. A concurrent
		// media-result repaint keeps touch feedback only when the exact
		// same control is still visible at the original contact.
		const keepPress = pressed && view.page == renderedPage;
		pressed = false;
		frame.clear();
		hitRegions.clear();
		final switch (view.page) {
		case UiPage.library, UiPage.files, UiPage.outline, UiPage.search,
				UiPage.bookmarks:
				drawList(painter, view);
			break;
		case UiPage.reading:
			drawReading(painter, view);
			break;
		case UiPage.menu:
			drawMenu(painter, view);
			break;
		case UiPage.appearance:
			drawAppearance(painter, view);
			break;
		case UiPage.settings:
			drawSettings(painter, view);
			break;
		case UiPage.diagram, UiPage.table:
			drawMedia(painter, view);
			break;
		case UiPage.code:
			drawCode(painter, view);
			break;
		}
		noticeBar(painter, view.notice);
		renderedPage = view.page;
		FeedbackHit current;
		if (keepPress && hitRegions.feedbackAt(pressedX, pressedY, current) && current == pressedHit) {
			pressed = true;
			invertFeedback(current.bounds);
		}
		return true;
	}
}
