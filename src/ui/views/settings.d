/// Typography and device preferences. Painting never mutates settings.
module ui.views.settings;

import ui.contract : UiView, UiAction, UiPage;
import ui.widgets.geometry : Rect;
import ui.widgets.painter : Painter, ink, paper, muted, lineShade, wash;
import ui.widgets.text : TextAlign;
import ui.views.common : header, footer, FooterAction, fallback;
import std.algorithm.comparison : min, max;
import std.conv : to;
import std.format : format;

private final class Fields {
	Painter p;
	Rect bounds;
	int cursor;
	int rowHeight;

	this(Painter p, Rect bounds, int height = 126)
	{
		this.p = p;
		this.bounds = bounds;
		this.cursor = bounds.y;
		rowHeight = p.px(height);
	}

	Rect row()
	{
		const r = Rect(bounds.x, cursor, bounds.w, rowHeight);
		cursor += rowHeight;
		p.horizontal(bounds.x, bounds.right, r.bottom - p.px(2));
		return r;
	}

	void title(string label)
	{
		const h = p.px(68);
		p.text(Rect(bounds.x, cursor, bounds.w, h), label, 34, muted, TextAlign.left, true);
		cursor += h;
	}

	void cycle(string label, string value, UiAction action)
	{
		auto r = row();
		const w = r.w * 45 / 100;
		p.text(Rect(r.x, r.y, r.w - w - p.px(16), r.h), label, 35, ink);
		p.button(Rect(r.right - w, r.y + p.px(17), w, r.h - p.px(34)), value, action, 0, 32);
	}

	void info(string label, string value)
	{
		auto r = row();
		const w = r.w * 48 / 100;
		p.text(Rect(r.x, r.y, r.w - w - p.px(16), r.h), label, 35, ink);
		p.text(Rect(r.right - w, r.y, w, r.h), value, 32, muted, TextAlign.right);
	}

	void step(string label, string value, UiAction less, UiAction more)
	{
		auto r = row();
		const w = r.w * 45 / 100;
		const x = r.right - w;
		const side = w / 4;
		const control = Rect(x, r.y + p.px(17), w, r.h - p.px(34));
		p.text(Rect(r.x, r.y, r.w - w - p.px(16), r.h), label, 35);
		p.button(Rect(x, control.y, side, control.h), "−", less, 0, 42);
		p.button(Rect(control.right - side, control.y, side, control.h), "+", more, 0, 42);
		p.text(Rect(x + side, control.y, w - side * 2, control.h), value, 33,
				ink, TextAlign.center);
	}

	void wide(string label, UiAction action)
	{
		auto r = row();
		p.button(r.inset(p.px(6), p.px(17)), label, action, 0, 34);
	}
}

private Rect settingsBody(Painter p, ref const UiView view)
{
	auto body = p.geometry.body;
	if (view.message.length) {
		const message = Rect(body.x, body.y + p.px(8), body.w, p.px(68));
		p.fill(message, wash);
		p.text(message.inset(p.px(22), 0), view.message, 30, ink);
		body.y += p.px(84);
		body.h -= p.px(84);
	}
	return
	body;
}

private Rect[2] columns(Painter p, Rect body)
{
	Rect[2] outRects;
	const gap = p.px(44);
	const width = (body.w - gap) / 2;
	outRects[0] = Rect(body.x, body.y, width, body.h);
	outRects[1] = Rect(body.x + width + gap, body.y, body.w - width - gap, body.h);
	return outRects;
}

void drawAppearance(Painter p, ref const UiView view)
{
	header(p, "Оформление текста");
	const 
	body = settingsBody(p, view);
	const landscape = p.geometry.width > p.geometry.height;
	auto rects = columns(p, body);
	auto f = new Fields(p, landscape ? rects[0] : body, 123);
	f.info("Основной шрифт", "Open Sans");
	f.step("Размер текста", to!string(view.fontSize) ~ " px",
			UiAction.fontMinus, UiAction.fontPlus);
	f.cycle("Межстрочный", format("%.1f", view.lineHeight), UiAction.leading);
	f.step("Поля", to!string(view.margin) ~ " px", UiAction.marginMinus, UiAction.marginPlus);
	f.info("Моноширинный", "JetBrains Mono");
	f.cycle("Подсветка кода", view.codeContrast
			? "Оттенки" : "Чёрный", UiAction.contrast);

	Rect preview = landscape ? rects[1] : Rect(body.x, f.cursor + p.px(30),
			body.w, max(0, body.bottom - f.cursor - p.px(60)));
	if (preview.h >= p.px(200)) {
		p.frame(preview, lineShade);
		p.text(Rect(preview.x + p.px(34), preview.y + p.px(18), preview.w - p.px(68), p.px(78)),
				"Пример документа", 49, ink, TextAlign.left, true);
		const textSize = max(22, min(72, cast(int) view.fontSize));
		const lead = cast(int)(textSize * max(1.1, min(2.0, view.lineHeight)));
		const paragraph = Rect(preview.x + p.px(34), preview.y + p.px(108),
				preview.w - p.px(68), min(p.px(330), preview.h / 2));
		p.wrapped(paragraph, "Схемы, формулы и исходный код размещаются внутри страницы.",
				textSize, ink, false, false, lead);
		const code = Rect(preview.x + p.px(34), paragraph.bottom + p.px(22),
				preview.w - p.px(68), min(p.px(108), max(0,
					preview.bottom - paragraph.bottom - p.px(50))));
		if (code.h > 0) {
			p.fill(code, wash);
			p.fill(Rect(code.x, code.y, p.px(6), code.h), ink);
			p.text(code.inset(p.px(24), 0), "auto value = 42;", textSize, ink,
					TextAlign.left, view.codeContrast, true);
		}
	}
	footer(p, [
		FooterAction("Сбросить", UiAction.reset),
		FooterAction("Применить", UiAction.apply)
	]);
}

void drawSettings(Painter p, ref const UiView view)
{
	header(p, "Настройки");
	const 
	body = settingsBody(p, view);
	const landscape = p.geometry.width > p.geometry.height;
	auto rects = columns(p, body);
	auto display = new Fields(p, landscape ? rects[0] : body, 118);
	display.title("ЧТЕНИЕ И ДИСПЛЕЙ");
	display.cycle("Режим чтения", view.paged
			? "Постранично" : "Прокрутка", UiAction.togglePaged);
	display.cycle("Полное обновление",
			to!string(view.refreshEvery) ~ " стр.", UiAction.refreshEvery);
	display.cycle("Сохранение позиции", view.autoSave
			? "Включено" : "Выключено", UiAction.toggleAutoSave);

	auto engine = landscape ? new Fields(p, rects[1], 118) : display;
	engine.title("РЕНДЕРИНГ И КЕШ");
	engine.cycle("Фоновые задачи", to!string(view.parallelTasks),
			UiAction.parallelTasks);
	engine.cycle("Переиспользовать JS", view.warmMermaid
			? "Включено" : "Выключено", UiAction.warmMermaid);
	engine.cycle("Лимит кеша", to!string(view.cacheMiB) ~ " МиБ", UiAction.cacheLimit);
	engine.wide("Очистить кеш", UiAction.clearCache);
	footer(p, [FooterAction("Готово", UiAction.apply)]);
}
