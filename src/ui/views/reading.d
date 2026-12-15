/// Pixel-exact document composition and unobtrusive reading controls.
module ui.views.reading;

import ui.contract : UiView, UiAction;
import ui.widgets.geometry : Rect;
import ui.widgets.painter : Painter, ink, paper, muted, lineShade, wash;
import ui.widgets.text : TextAlign;
import ui.views.common : header, HeaderAction, fallback, messageBar, emptyState;
import std.algorithm.comparison : min, max;
import std.conv : to;
import std.math : isNaN;

void drawReading(Painter p, ref const UiView view)
{
	const region = p.geometry.reader;
	// Rotation is reachable while reading too, in the corner it has in the
	// object views: a turn made there stays in effect for the document.
	const HeaderAction[2] actions = [
		HeaderAction(view.bookmarked ? "Закладка ✓" : "Закладка",
				UiAction.addBookmark),
		HeaderAction("Повернуть", UiAction.rotate)
	];
	header(p, fallback(view.title, "Документ"), UiAction.menu, actions);
	// The session's foreground raster matches this exact viewport.
	if (!p.copy(region, view.readerSurface))
		emptyState(p, region, view.busy
				? "Подготовка документа…" : "Нет открытого документа",
				fallback(view.message, "Выберите Markdown-файл в библиотеке"));

	// Body touches are resolved against actual document media geometry by
	// the session/controller first. Keep all central pixels available.
	const edge = min(region.w / 6, p.px(200));
	p.tap(region, UiAction.mediaAt);
	p.tap(Rect(region.x, region.y, edge, region.h), UiAction.previous);
	p.tap(Rect(region.right - edge, region.y, edge, region.h), UiAction.next);

	const r = p.geometry.footer;
	p.fill(r, paper);
	p.horizontal(r.x, r.right, r.y);
	const track = Rect(p.px(44), r.y + p.px(16), r.w - p.px(88), p.px(8));
	p.fill(track, wash);
	const fraction = view.progress.isNaN ? 0 : max(0.0, min(1.0, view.progress));
	p.fill(Rect(track.x, track.y, cast(int)(track.w * fraction), track.h), ink);
	const arrow = p.px(146);
	const y = track.bottom + p.px(4);
	const left = Rect(0, y, arrow, r.bottom - y), right = Rect(r.right - arrow,
			y, arrow, r.bottom - y);
	p.text(left, "‹", 54, ink, TextAlign.center, true);
	p.tap(left, UiAction.previous, 0, true);
	p.text(right, "›", 54, ink, TextAlign.center, true);
	p.tap(right, UiAction.next, 0, true);
	const center = Rect(left.right, y, right.x - left.right, r.bottom - y);
	string progress = fallback(view.subtitle, "Чтение") ~ "  ·  " ~ to!string(
			cast(int)(fraction * 100 + 0.5)) ~ "%";
	if (view.busy)
		progress ~= "  ·  Подготовка схем";
	p.text(center, progress, 31, muted, TextAlign.center);
	p.tap(center, UiAction.menu, 0, true);
	if (view.message.length && view.readerSurface !is null)
		messageBar(p, Rect(region.x, region.bottom - p.px(62), region.w, p.px(62)), view.message);
}

void drawMenu(Painter p, ref const UiView view)
{
	drawReading(p, view);
	// A modal sheet never leaves invisible touch targets from the underlay.
	p.hits.clear();
	const cols = p.geometry.width > p.geometry.height ? 3 : 2;
	const margin = p.px(44), gap = p.px(20), row = p.px(122);
	const rows = (6 + cols - 1) / cols;
	const sheetHeight = p.px(114) + row * rows + gap * (rows - 1) + p.px(42);
	const r = Rect(0, p.geometry.height - sheetHeight, p.geometry.width, sheetHeight);
	p.tap(Rect(0, 0, r.w, r.y), UiAction.back);
	p.fill(r, paper);
	p.horizontal(0, r.w, r.y, ink);
	// Keep exit in the sheet header instead of adding a row at the bottom:
	// its full touch target is available in both portrait and landscape.
	const close = Rect(r.right - margin - p.px(102), r.y + p.px(16), p.px(102), p.px(68));
	const leave = Rect(close.x - gap - p.px(222), close.y, p.px(222), close.h);
	p.text(Rect(margin, r.y + p.px(12), leave.x - gap - margin, p.px(86)),
			"Чтение", 48, ink, TextAlign.left, true);
	p.button(leave, "Выйти", UiAction.leaveApp, 0, 36);
	p.button(close, "×", UiAction.back, 0, 42);
	static immutable string[6] labels = [
		"Оглавление", "Поиск", "Закладка",
		"Закладки", "Оформление", "Библиотека"
	];
	static immutable UiAction[6] actions = [
		UiAction.outline, UiAction.search, UiAction.addBookmark,
		UiAction.bookmarks, UiAction.appearance, UiAction.library
	];
	const width = (r.w - 2 * margin - (cols - 1) * gap) / cols;
	foreach (i, label; labels) {
		const x = margin + cast(int)(i % cols) * (width + gap);
		const y = r.y + p.px(114) + cast(int)(i / cols) * (row + gap);
		p.button(Rect(x, y, width, row), label, actions[i], 0, 38);
	}
}
