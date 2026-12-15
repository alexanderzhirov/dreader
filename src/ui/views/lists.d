/// Library, local file browser, contents, search and bookmark list screens.
module ui.views.lists;

import ui.contract : UiView, UiPage, UiAction, UiItem;
import ui.widgets.geometry : Rect, ScreenGeometry;
import ui.widgets.painter : Painter, ink, paper, muted, lineShade, wash;
import ui.widgets.text : TextAlign;
import ui.views.common : header, footer, FooterAction, fallback, emptyState;
import std.algorithm.comparison : min, max;
import std.conv : to;

private string pageLabel(UiPage page)
{
	final switch (page) {
	case UiPage.library:
		return "Библиотека";
	case UiPage.files:
		return "Открыть документ";
	case UiPage.outline:
		return "Оглавление";
	case UiPage.search:
		return "Поиск по документу";
	case UiPage.bookmarks:
		return "Закладки";
	case UiPage.reading, UiPage.menu, UiPage.appearance, UiPage.diagram,
			UiPage.code, UiPage.table, UiPage.settings:
			return "";
	}
}

private int rowHeight(ScreenGeometry g)
{
	return g.px(148);
}

private Rect listArea(UiPage page, ScreenGeometry g)
{
	const reserve = g.px(180) + (page == UiPage.search ? g.px(110) : 0);
	return Rect(0, g.reader.y + reserve, g.width, max(0, g.reader.h - reserve - g.px(68)));
}

size_t listCapacity(UiPage page, uint width, uint height) pure nothrow
{
	const g = ScreenGeometry(width, height);
	const reserve = g.px(180) + (page == UiPage.search ? g.px(110) : 0);
	const available = max(0, g.reader.h - reserve - g.px(68));
	return cast(size_t) max(1, available / g.px(148));
}

private void searchField(Painter p, ref const UiView view, Rect r)
{
	const button = p.px(122);
	p.frame(r, muted);
	const input = Rect(r.x, r.y, r.w - button, r.h);
	p.text(input.inset(p.px(30), 0), fallback(view.query,
			"Введите текст"), 36, view.query.length ? ink : muted);
	p.tap(input, UiAction.inputText, 0, true);
	p.button(Rect(input.right, r.y, button, r.h), "×", UiAction.clearSearch, 0, 48);
}

private void renderItem(Painter p, UiPage page, Rect box, ref const UiItem item)
{
	if (item.selected) {
		p.fill(box, wash);
		p.fill(Rect(box.x, box.y, p.px(8), box.h), ink);
	}
	const pad = p.px(44);
	const icon = page == UiPage.library || page == UiPage.files || page == UiPage.bookmarks;
	int labelX = box.x + pad;
	// Native minimalist icons: no dependency on additional symbol fonts.
	if (icon) {
		const x = labelX, y = box.y + (box.h - p.px(64)) / 2, w = p.px(52), h = p.px(64);
		if (item.directory) {
			p.frame(Rect(x, y + p.px(14), w + p.px(12), h - p.px(14)), muted, p.px(3));
			p.fill(Rect(x, y, p.px(30), p.px(16)), muted);
		} else if (page == UiPage.bookmarks) {
			p.frame(Rect(x, y, w, h - p.px(6)), muted, p.px(3));
			p.fill(Rect(x + p.px(10), y + p.px(10), w - p.px(20), p.px(20)), muted);
		} else {
			p.frame(Rect(x, y, w, h), muted, p.px(3));
			foreach (i; 1 .. 4)
				p.horizontal(x + p.px(10), x + w - p.px(10), y + p.px(14) * i, muted);
		}
		labelX += p.px(100);
	}
	const trailing = p.px(page == UiPage.bookmarks ? 132 : 92);
	const textWidth = max(0, box.right - trailing - labelX);
	const labelH = item.detail.length ? p.px(68) : box.h;
	const labelY = item.detail.length ? box.y + p.px(15) : box.y;
	p.text(Rect(labelX, labelY, textWidth, labelH), item.label, 40, ink, TextAlign.left, true);
	if (item.detail.length)
		p.text(Rect(labelX, labelY + labelH, textWidth, p.px(52)), item.detail, 31, muted);
	p.horizontal(box.x + pad, box.right - pad, box.bottom - p.px(2));
	p.tap(box, item.action, item.index, true);
	if (page == UiPage.bookmarks && item.action == UiAction.selectItem) {
		const deleteBox = Rect(box.right - trailing, box.y + p.px(30),
				trailing - p.px(24), box.h - p.px(60));
		p.button(deleteBox, "×", UiAction.removeBookmark, item.index, 42);
	} else if (item.action != UiAction.none)
		p.text(Rect(box.right - trailing, box.y, trailing, box.h), "›", 52,
				muted, TextAlign.center);
}

void drawList(Painter p, ref const UiView view)
{
	const label = pageLabel(view.page);
	header(p, view.page == UiPage.library ? "DReader" : fallback(view.title,
			label), view.page == UiPage.library ? UiAction.none : UiAction.back, "", UiAction.none);
	const region = p.geometry.reader;
	const pad = p.px(44);
	p.text(Rect(pad, region.y + p.px(12), region.w - 2 * pad, p.px(84)), label,
			55, ink, TextAlign.left, true);
	p.text(Rect(pad, region.y + p.px(100), region.w - 2 * pad, p.px(66)),
			fallback(view.message, fallback(view.status, view.subtitle)), 31, muted);
	if (view.page == UiPage.search)
		searchField(p, view, Rect(pad, region.y + p.px(174), region.w - 2 * pad, p.px(90)));
	const area = listArea(view.page, p.geometry);
	const capacity = listCapacity(view.page, cast(uint) p.geometry.width,
			cast(uint) p.geometry.height);
	const start = min(view.listOffset, view.items.length);
	const end = min(start + capacity, view.items.length);
	if (start == end)
		emptyState(p, area, view.page == UiPage.search
				? "Совпадений нет" : "Здесь пока пусто", fallback(view.message,
					view.page == UiPage.library
					? "Откройте локальный Markdown-файл" : ""));
	else
		foreach (i; start .. end) {
			const box = Rect(area.x,
					area.y + cast(int)(i - start) * rowHeight(p.geometry), area.w,
					rowHeight(p.geometry));
			renderItem(p, view.page, box, view.items[i]);
		}
	const pageNav = Rect(pad, region.bottom - p.px(68), region.w - 2 * pad, p.px(62));
	const button = p.px(98);
	if (start > 0)
		p.button(Rect(pageNav.x, pageNav.y, button, pageNav.h), "‹", UiAction.listPrevious);
	if (end < view.items.length)
		p.button(Rect(pageNav.right - button, pageNav.y, button, pageNav.h),
				"›", UiAction.listNext);
	if (view.items.length)
		p.text(Rect(pageNav.x + button, pageNav.y, pageNav.w - 2 * button,
				pageNav.h), to!string(start + 1) ~ "–" ~ to!string(
				end) ~ " из " ~ to!string(view.items.length), 29, muted, TextAlign.center);
	final switch (view.page) {
	case UiPage.library:
		footer(p, [
			FooterAction(view.allDocuments ? "Недавние" : "Все документы",
					UiAction.libraryToggle),
			FooterAction("Файлы", UiAction.files),
			FooterAction("Настройки", UiAction.settings),
			FooterAction("Выйти", UiAction.leaveApp)
		]);
		break;
	case UiPage.files:
		footer(p, [
			FooterAction("Библиотека", UiAction.library),
			FooterAction("Назад", UiAction.back),
			FooterAction("Выйти", UiAction.leaveApp)
		]);
		break;
	case UiPage.bookmarks:
		footer(p, [
			FooterAction("Назад", UiAction.back),
			FooterAction("Добавить", UiAction.addBookmark)
		]);
		break;
	case UiPage.search:
		footer(p, [
			FooterAction("Назад", UiAction.back),
			FooterAction("Поиск", UiAction.inputText)
		]);
		break;
	case UiPage.outline:
		footer(p, [FooterAction("К чтению", UiAction.back)]);
		break;
	case UiPage.reading, UiPage.menu, UiPage.appearance, UiPage.diagram,
			UiPage.code, UiPage.table, UiPage.settings:
			break;
	}
}
