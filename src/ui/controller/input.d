/// Maps platform events (taps, swipes, keys, timers) to controller
/// commands. A tap acts on release; press feedback never starts work.
module ui.controller.input;

package(ui.controller):

mixin template InputHandling() {
	import ui.contract;
	import ui.library.catalog : FileEntry;
	import ui.library.state : Recent, Bookmark;
	import ui.views.lists : listCapacity;
	import ui.widgets.geometry : readerRect;
	import ui.navigation.items;
	import ui.navigation.links : LinkTargetKind, resolveLink;
	import ui.settings.cache_control : clearCache;
	import dreader.session : ViewObjectKind;
	import std.path : baseName;
	import std.format : format;
	import std.math : abs;
	import std.string : fromStringz;
	import ui.log : logLine;
	import ui.platform.device : UiEvent, UiEventKind;

	/// While the launch splash is shown: any input ends it and is consumed,
	/// press feedback is suppressed, the timer ends it on time and a show
	/// redraws it. Lifecycle events (rotate, suspend, save, exit) keep their
	/// normal handling. Returns whether the event was handled here.
	private bool splashEvent(UiEvent e)
	{
		switch (e.kind) {
		case UiEventKind.tap, UiEventKind.longTap, UiEventKind.swipe, UiEventKind.previous,
				UiEventKind.next, UiEventKind.back, UiEventKind.menu:
				finishSplash("input");
			return true;
		case UiEventKind.timer:
			if (splashExpired)
				finishSplash("timeout");
			return true;
		case UiEventKind.show:
			// A hide during the splash paused the background work.
			if (reader.isOpen)
				reader.session.setBackgroundPaused(false);
			// The firmware's show right after the start finds the splash
			// already presented; repaint only after a hide (or a later
			// repaint request), never twice in a row.
			if (splashOnScreen)
				splashOnScreen = false;
			else
				repaintSplash("show");
			return true;
		case UiEventKind.suspend:
			splashOnScreen = false;
			return false;
		case UiEventKind.press, UiEventKind.pressCancel, UiEventKind.text,
				UiEventKind.none:
				return true;
		default:
			return false;
		}
	}

	void event(UiEvent e)
	{
		if (splashActive && started && !exiting && splashEvent(e))
			return;
		// A tap activates only on release. Press/drag cancellation are UI
		// feedback events and must not start navigation or JS work.
		if (e.kind == UiEventKind.press) {
			if (started && !exiting && painter.pressAt(e.x, e.y))
				presentPress(painter.isPressed);
			return;
		}
		if (e.kind == UiEventKind.pressCancel) {
			if (started && !exiting && painter.releasePress())
				presentPress(false);
			return;
		}
		const released = started && !exiting && e.kind != UiEventKind.timer
			&& e.kind != UiEventKind.none && e.kind != UiEventKind.save && painter.releasePress();
		final switch (e.kind) {
		case UiEventKind.press:
		case UiEventKind.pressCancel:
			break;
		case UiEventKind.none:
			break;
		case UiEventKind.start:
			if (display is null || !start(display.width,
					display.height))
				throw new Exception("Cannot initialize DReader");
			break;
		case UiEventKind.show:
			if (reader.isOpen)
				reader.session.setBackgroundPaused(false);
			redraw(true);
			break;
		case UiEventKind.suspend:
			if (reader.isOpen)
				reader.session.setBackgroundPaused(true);
			save();
			break;
		case UiEventKind.save:
			save();
			break;
		case UiEventKind.exit:
			shutdown();
			break;
		case UiEventKind.previous:
			command(UiAction.previous);
			break;
		case UiEventKind.next:
			command(UiAction.next);
			break;
		case UiEventKind.back:
			command(UiAction.back);
			break;
		case UiEventKind.menu:
			if (current == UiPage.menu || current == UiPage.settings
					|| current == UiPage.appearance || current == UiPage.diagram
					|| current == UiPage.table || current == UiPage.code)
				command(UiAction.back);
			else if (current == UiPage.reading)
				command(UiAction.menu);
			else
				command(UiAction.settings);
			break;
		case UiEventKind.tap:
			if (current == UiPage.reading && reader.isOpen) {
				if (followLink(e.x, e.y)) {
					redraw();
					break;
				}
				// Page edges always turn pages, also over a wide diagram
				// or table; objects open from the rest of the page (or
				// by a long tap anywhere). Links above keep priority.
				const edge = hit(e.x, e.y);
				if (edge.action == UiAction.previous || edge.action == UiAction.next) {
					command(edge.action, edge.index, e.x, e.y);
					break;
				}
				const rect = readerRect(width, height);
				if (rect.contains(e.x, e.y) && reader.session.objectAt(e.x - rect.x,
						e.y - rect.y).kind != ViewObjectKind.none) {
					inspect(e.x, e.y);
					redraw();
					break;
				}
			}
			auto h = hit(e.x, e.y);
			command(h.action, h.index, e.x, e.y);
			break;
		case UiEventKind.longTap:
			if (current == UiPage.reading) {
				inspect(e.x, e.y, true);
				redraw();
			} else if (current == UiPage.bookmarks) {
				auto h = hit(e.x, e.y);
				if (h.action == UiAction.selectItem)
					command(UiAction.removeBookmark, h.index);
			}
			break;
		case UiEventKind.swipe:
			if (current == UiPage.reading) {
				const vertical = abs(cast(long) e.dy) > abs(cast(long) e.dx);
				if (vertical && !prefs.paged) {
					if (!reader.scroll(-cast(double) e.dy))
						readingError();
				} else
					pageStep((vertical ? e.dy : e.dx) < 0 ? 1 : -1);
				redraw();
			} else if (current == UiPage.code) {
				media.pan(e.dx / 16, e.dy / 32);
				redraw();
			} else if (current == UiPage.diagram || current == UiPage.table) {
				media.pan(e.dx, e.dy);
				redraw();
			} else {
				listMove((abs(e.dy) > abs(e.dx) ? e.dy : e.dx) < 0 ? 1 : -1);
				redraw();
			}
			break;
		case UiEventKind.timer:
			poll();
			break;
		case UiEventKind.rotate:
			if (display !is null && !resize(display.width,
					display.height))
				throw new Exception("Cannot resize DReader");
			break;
		case UiEventKind.text:
			if (current == UiPage.search)
				searchText(e.text);
			break;
		}
		// Normal actions already repainted. If no action did so (e.g.
		// a cancelled hold), presenting the restored frame clears the
		// highlight. FrameHistory suppresses an identical second update.
		if (released && started && !exiting && e.kind != UiEventKind.suspend
				&& e.kind != UiEventKind.exit && e.kind != UiEventKind.save)
			presentPress(false);
		// Drain a posted result after input as well as on the hard timer.
		// tick never waits for JavaScript. Suspended/closed sessions are
		// not touched by this opportunistic completion check, and neither
		// is the splash: its results are drained once it ends.
		if (started && !exiting && !splashActive && (busy || indexing)
				&& e.kind != UiEventKind.timer && e.kind != UiEventKind.none
				&& e.kind != UiEventKind.suspend && e.kind != UiEventKind.exit
				&& e.kind != UiEventKind.save)
			poll();
	}
}
