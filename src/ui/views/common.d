/// Shared original InkView-style chrome; no browser widget dependency.
module ui.views.common;

import ui.contract : UiAction, UiView;
import ui.widgets.geometry : Rect;
import ui.widgets.painter : Painter, ink, paper, muted, lineShade, wash;
import ui.widgets.text : TextAlign;
import ui.widgets.icons : drawCamera;
import std.algorithm.comparison : min, max;

/// A caption button at the right end of the top panel.
struct HeaderAction {
	/// Caption, drawn in the panel's muted tone.
	string label;
	/// Command sent on release.
	UiAction action;
}

void header(Painter p, string title, UiAction back = UiAction.back,
		string trailing = "", UiAction trailingAction = UiAction.none)
{
	const HeaderAction[1] single = [HeaderAction(trailing, trailingAction)];
	header(p, title, back, single[0 .. trailing.length ? 1 : 0]);
}

/// Top panel with caption buttons at its right end, laid out left to
/// right in the given order; the last one takes the panel's corner.
void header(Painter p, string title, UiAction back, scope const HeaderAction[] trailing)
{
	const rect = p.geometry.header;
	const side = p.px(124);
	const margin = p.px(44);
	if (back != UiAction.none) {
		const button = Rect(0, 0, side, rect.h - p.px(3));
		if (back == UiAction.menu) {
			const width = p.px(47);
			const center = button.y + button.h / 2;
			foreach (i; -1 .. 2)
				p.fill(Rect(button.x + (button.w - width) / 2, center + i * p.px(15),
						width, p.px(4)), ink);
		} else
			p.text(button, "‹", 64, ink, TextAlign.center, true);
		p.tap(button, back, 0, true);
	}
	int right = rect.right;
	foreach_reverse (ref item; trailing) {
		const button = Rect(right - side * 2, 0, side * 2, rect.h - p.px(3));
		p.text(button.inset(p.px(10), 0), item.label, 30, muted, TextAlign.center);
		p.tap(button, item.action, 0, true);
		right = button.x;
	}
	// Every screen can be captured from the top panel.
	const camera = Rect(right - side, 0, side, rect.h - p.px(3));
	drawCamera(*p.surface, camera, muted); // same tone as the header captions
	p.tap(camera, UiAction.screenshot, 0, true);
	right = camera.x;
	const x = back == UiAction.none ? margin : side;
	p.text(Rect(x, 0, right - x, rect.h), title, 36, ink, TextAlign.left, true);
	p.horizontal(0, rect.right, rect.bottom - p.px(2));
}

struct FooterAction {
	string label;
	UiAction action;
	size_t index;
}

/// Equally sized touch targets, separated by thin E-Ink-friendly rules.
void footer(Painter p, scope const FooterAction[] actions)
{
	const r = p.geometry.footer;
	p.fill(r, paper);
	p.horizontal(r.x, r.right, r.y, ink);
	if (!actions.length)
		return;
	const gap = p.px(12);
	const horizontal = p.px(24);
	const width = (r.w - horizontal * 2 - gap * cast(int)(actions.length - 1)) / cast(int) actions
		.length;
	int x = r.x + horizontal;
	foreach (ref action; actions) {
		p.button(Rect(x, r.y + p.px(13), width, r.h - p.px(26)), action.label,
				action.action, action.index, 30);
		x += width + gap;
	}
}

void emptyState(Painter p, Rect rect, string headline, string detail = "")
{
	const panel = Rect(rect.x + p.px(48), rect.y + rect.h / 3, rect.w - p.px(96), p.px(240));
	p.frame(panel, lineShade);
	p.text(Rect(panel.x, panel.y + p.px(14), panel.w, p.px(86)), headline, 40,
			ink, TextAlign.center, true);
	if (detail.length)
		p.wrapped(Rect(panel.x + p.px(30), panel.y + p.px(108),
				panel.w - p.px(60), panel.h - p.px(130)), detail, 30, muted);
}

string fallback(string value, string replacement)
{
	return value.length ? value : replacement;
}

/// A one-frame confirmation under the top panel (e.g. a saved screenshot).
void noticeBar(Painter p, string notice)
{
	if (!notice.length)
		return;
	const box = Rect(0, p.geometry.header.bottom, p.geometry.width, p.px(64));
	p.fill(box, wash);
	p.horizontal(box.x, box.right, box.bottom - p.px(2), lineShade);
	p.text(box.inset(p.px(44), 0), notice, 30, ink, TextAlign.center);
}

void messageBar(Painter p, Rect box, string message)
{
	if (!message.length)
		return;
	p.fill(box, wash);
	p.text(box.inset(p.px(28), 0), message, 30, ink);
}
