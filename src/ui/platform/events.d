/// Pure translation of the legacy InkView pointer and button events.
module ui.platform.events;

import ui.platform.abi;
import std.algorithm.comparison : min, max;
import std.algorithm.searching : canFind;
import std.math : abs;

enum UiEventKind {
	none,
	start,
	show,
	suspend,
	exit,
	previous,
	next,
	back,
	menu,
	tap,
	longTap,
	swipe,
	timer,
	rotate,
	text,
	save,
	press,
	pressCancel
}

struct UiEvent {
	UiEventKind kind;
	int x, y, dx, dy;
	string text;
}

/// A gesture may first emit press/pressCancel for visual feedback, but
/// produces at most one action (tap, longTap or swipe). No animated drag
/// on E Ink: crossing the movement threshold cancels feedback only once.
final class InputMapper {
	private bool touching, longDelivered, dragged;
	private int originX, originY;
	private int threshold = 40;
	private int[] held, discarded; // keys pressed now; keys whose release is ignored

	this(uint swipeThreshold = 40)
	{
		threshold = cast(int) min(cast(uint) int.max, max(1u, swipeThreshold));
	}

	void reset()
	{
		touching = longDelivered = dragged = false;
	}

	/// Forgets the touch and the keys held while a screen goes away, so
	/// their release does not act on the next screen. A key pressed
	/// again afterwards acts normally.
	void discardHeld()
	{
		reset();
		discarded = held.dup;
	}

	private static void drop(ref int[] keys, int key)
	{
		import std.algorithm.mutation : remove;
		import std.algorithm.searching : countUntil;

		const at = keys.countUntil(key);
		if (at >= 0)
			keys = keys.remove(at);
	}

	// Recognized physical navigation keys supersede an active touch.
	// Its eventual pointer-up must not act on the newly displayed screen.
	private UiEvent interruptWith(UiEventKind kind)
	{
		reset();
		return UiEvent(kind);
	}

	private bool moved(int x, int y) const pure nothrow
	{
		const dx = cast(long) x - originX, dy = cast(long) y - originY;
		return abs(dx) >= threshold || abs(dy) >= threshold;
	}

	UiEvent map(int type, int p1 = 0, int p2 = 0)
	{
		switch (type) {
		default:
			return UiEvent.init;
		case evtInit:
			return UiEvent(UiEventKind.start);
		case evtExit:
			reset();
			return UiEvent(UiEventKind.exit);
		case evtShow, evtRepaint:
			return UiEvent(UiEventKind.show);
		case evtHide:
			reset();
			return UiEvent(UiEventKind.suspend);
		case evtSaveState:
			return UiEvent(UiEventKind.save);
		case evtOrientation:
			reset();
			return UiEvent(UiEventKind.rotate, p1);
		case evtPrevPage:
			return interruptWith(UiEventKind.previous);
		case evtNextPage:
			return interruptWith(UiEventKind.next);
		case evtKeyPress, evtKeyPressExt:
			drop(held, p1);
			held ~= p1;
			drop(discarded, p1);
			return UiEvent.init;
			// Prefer release over press/repeat (one page per physical click).
		case evtKeyUp, evtKeyReleaseExt:
			drop(held, p1);
			if (discarded.canFind(p1)) {
				drop(discarded, p1);
				return UiEvent.init;
			}
			switch (p1) {
			case keyPrev, keyPrev2, keyLeft, keyUp:
				return interruptWith(UiEventKind.previous);
			case keyNext, keyNext2, keyRight, keyDown:
				return interruptWith(UiEventKind.next);
			case keyMenu, keyOk:
				return interruptWith(UiEventKind.menu);
			case keyBack, keyHome:
				return interruptWith(UiEventKind.back);
			default:
				return UiEvent.init;
			}
		case evtPointerDown:
			originX = p1;
			originY = p2;
			touching = true;
			longDelivered = dragged = false;
			return UiEvent(UiEventKind.press, p1, p2);
		case evtPointerLong:
			// Ignore repeated hold events and subsequent release.
			if (!touching || longDelivered || dragged)
				return UiEvent.init;
			if (moved(p1, p2)) {
				dragged = true;
				return UiEvent(UiEventKind.pressCancel, p1, p2);
			}
			longDelivered = true;
			return UiEvent(UiEventKind.longTap, p1, p2);
		case evtPointerUp:
			if (!touching)
				return UiEvent.init;
			const consumed = longDelivered, wasDragged = dragged;
			reset();
			if (consumed)
				return UiEvent.init;
			const dx = cast(long) p1 - originX, dy = cast(long) p2 - originY;
			if (abs(dx) >= threshold || abs(dy) >= threshold)
				return UiEvent(UiEventKind.swipe, p1, p2,
						cast(int) min(cast(long) int.max, max(cast(long) int.min, dx)),
						cast(int) min(cast(long) int.max, max(cast(long) int.min, dy)));
			// A drag that returns to its origin must never reactivate
			// the button it originally appeared to press.
			if (wasDragged)
				return UiEvent.init;
			return UiEvent(UiEventKind.tap, p1, p2);
		case evtPointerCancel:
			const cancel = touching && !longDelivered && !dragged;
			reset();
			return cancel ? UiEvent(UiEventKind.pressCancel, p1, p2) : UiEvent.init;
		case evtPointerMove, evtPointerDrag:
			if (touching && !longDelivered
					&& !dragged && moved(p1, p2)) {
				dragged = true;
				return UiEvent(UiEventKind.pressCancel, p1, p2);
			}
			return UiEvent.init;
		case evtPointerHold:
			return UiEvent.init;
		}
	}
}

unittest {
	auto input = new InputMapper;
	assert(input.map(evtKeyUp, keyPrev).kind == UiEventKind.previous);
	assert(input.map(evtKeyReleaseExt, keyNext).kind == UiEventKind.next);
	assert(input.map(evtPointerUp, 10, 20).kind == UiEventKind.none);
	auto down = input.map(evtPointerDown, 10, 20);
	assert(down.kind == UiEventKind.press && down.x == 10 && down.y == 20);
	assert(input.map(evtPointerLong, 10, 20).kind == UiEventKind.longTap);
	assert(input.map(evtPointerLong, 10, 20).kind == UiEventKind.none);
	assert(input.map(evtPointerUp, 10, 20).kind == UiEventKind.none);
	input.map(evtPointerDown, 300, 400);
	assert(input.map(evtPointerMove, 280, 400).kind == UiEventKind.none);
	assert(input.map(evtPointerDrag, 260, 400).kind == UiEventKind.pressCancel);
	assert(input.map(evtPointerMove, 180, 400).kind == UiEventKind.none);
	assert(input.map(evtPointerLong, 180, 400).kind == UiEventKind.none);
	auto sw = input.map(evtPointerUp, 170, 400);
	assert(sw.kind == UiEventKind.swipe && sw.dx == -130 && sw.dy == 0);
	input.map(evtPointerDown, 40, 60);
	assert(input.map(evtPointerUp, 44, 61).kind == UiEventKind.tap);
	input.map(evtPointerDown, 40, 60);
	assert(input.map(evtPointerCancel).kind == UiEventKind.pressCancel);
	assert(input.map(evtPointerUp, 50, 60).kind == UiEventKind.none);
	input.map(evtPointerDown, 40, 60);
	assert(input.map(evtPointerMove, 40, 150).kind == UiEventKind.pressCancel);
	assert(input.map(evtPointerUp, 40, 60).kind == UiEventKind.none);
	input.map(evtPointerDown, 40, 60);
	assert(input.map(evtHide).kind == UiEventKind.suspend);
	assert(input.map(evtPointerUp, 40, 60).kind == UiEventKind.none);
	input.map(evtPointerDown, 40, 60);
	assert(input.map(evtKeyUp, keyMenu).kind == UiEventKind.menu);
	assert(input.map(evtPointerUp, 40, 60).kind == UiEventKind.none);
	input.map(evtPointerDown, 40, 60);
	assert(input.map(evtNextPage).kind == UiEventKind.next);
	assert(input.map(evtPointerUp, 40, 60).kind == UiEventKind.none);
	input.map(evtPointerDown, 40, 60);
	assert(input.map(evtKeyUp, 0).kind == UiEventKind.none);
	assert(input.map(evtPointerUp, 40, 60).kind == UiEventKind.tap);
}

// Input held while a screen goes away (the launch splash ending on its timer)
// never acts on the next screen; the following click does.
unittest {
	auto input = new InputMapper;
	assert(input.map(evtPointerDown, 40, 60).kind == UiEventKind.press);
	input.discardHeld();
	assert(input.map(evtPointerLong, 40, 60).kind == UiEventKind.none);
	assert(input.map(evtPointerUp, 40, 60).kind == UiEventKind.none);
	assert(input.map(evtPointerDown, 40, 60).kind == UiEventKind.press);
	assert(input.map(evtPointerUp, 40, 60).kind == UiEventKind.tap);
	assert(input.map(evtKeyPress, keyBack).kind == UiEventKind.none);
	assert(input.map(evtKeyPressExt, keyNext).kind == UiEventKind.none);
	input.discardHeld();
	assert(input.map(evtKeyUp, keyBack).kind == UiEventKind.none);
	assert(input.map(evtKeyReleaseExt, keyNext).kind == UiEventKind.none);
	input.map(evtKeyPress, keyBack);
	assert(input.map(evtKeyUp, keyBack).kind == UiEventKind.back);
	// A key pressed after the discard acts; so does a release whose press
	// the firmware never reported.
	input.map(evtKeyPress, keyMenu);
	input.discardHeld();
	input.map(evtKeyPress, keyMenu); // its first release was lost
	assert(input.map(evtKeyUp, keyMenu).kind == UiEventKind.menu);
	input.discardHeld();
	assert(input.map(evtKeyUp, keyPrev).kind == UiEventKind.previous);
}
