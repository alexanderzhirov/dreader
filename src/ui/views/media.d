/// Common fullscreen image, SVG diagram and table display: the object, its
/// zoom level, one control row (square arrow buttons and the quick zoom
/// presets) and the zoom footer.
module ui.views.media;

import ui.contract : UiView, UiAction, UiPage;
import ui.reading.zoom : zoomPresets;
import ui.widgets.geometry : Rect, ScreenGeometry;
import ui.widgets.painter : Painter, ink, paper, muted, lineShade, wash;
import ui.widgets.text : TextAlign;
import ui.widgets.icons : Arrow, drawArrow;
import ui.views.common : header, footer, FooterAction, fallback, emptyState;
import std.algorithm.comparison : max;
import std.format : format;

/// The object viewport; the controller lays the object out in exactly
/// this rectangle (vector diagrams are painted for it).
Rect mediaViewport(ScreenGeometry g) pure nothrow
{
	const 
	body = g.body;
	return Rect(body.x, body.y + g.px(18), body.w, max(0, body.h - g.px(216)));
}

/// One outlined group of equal segments; the active one is marked by a
/// bold label and a solid bar (inversion is reserved for touch feedback).
private void zoomSegments(Painter p, Rect box, ref const UiView view)
{
	p.fill(box, paper);
	p.frame(box, muted, p.px(3));
	const count = cast(int) zoomPresets.length;
	foreach (i, preset; zoomPresets) {
		const x = box.x + box.w * cast(int) i / count, right = box.x + box.w * (
				cast(int) i + 1) / count;
		const cell = Rect(x, box.y, right - x, box.h);
		const active = !view.fitted && view.zoom == preset;
		if (i)
			p.vertical(x, box.y + p.px(14), box.bottom - p.px(14), lineShade);
		p.text(Rect(cell.x, cell.y, cell.w, cell.h - p.px(6)), format("%d%%",
				preset), 30, active ? ink : muted, TextAlign.center, active);
		if (active)
			p.fill(Rect(cell.x + cell.w / 4, cell.bottom - p.px(16), cell.w / 2, p.px(6)), ink);
		p.tap(cell.inset(p.px(3), p.px(3)), UiAction.zoomTo, preset, true);
	}
}

void drawMedia(Painter p, ref const UiView view)
{
	const isTable = view.page == UiPage.table;
	header(p, fallback(view.title, isTable ? "Таблица" : "Диаграмма"),
			UiAction.back, "Повернуть", UiAction.rotate);
	const 
	body = p.geometry.body;
	const area = mediaViewport(p.geometry);
	if (view.mediaSurface !is null && view.mediaSurface.valid)
		p.media(area, view.mediaSurface, view.mediaScale, view.mediaCenterX, view.mediaCenterY);
	else if (view.code.length)
		p.wrapped(area, view.code, 34, ink, true);
	else
		emptyState(p, area, view.busy ? "Подготовка…" : "Объект недоступен",
				fallback(view.message, "Вернитесь к документу"));
	const row = Rect(body.x, area.bottom + p.px(8), body.w, p.px(64));
	const level = view.fitted ? format("Вписано  ·  %d%%",
			view.zoom) : format("%d%%", view.zoom);
	p.text(row, fallback(view.message, view.busy
			? "Обработка объектов в фоне…" : level ~ "  ·  Свайп сдвигает"),
			31, muted, TextAlign.center);
	// One row: four square arrow buttons, then the zoom presets filling
	// the rest of the width at the same height.
	const controls = Rect(body.x, row.bottom + p.px(10), body.w, p.px(104));
	const side = controls.h, gap = p.px(12);
	static immutable Arrow[4] arrows = [
		Arrow.left, Arrow.up, Arrow.down, Arrow.right
	];
	static immutable UiAction[4] moves = [
		UiAction.panLeft, UiAction.panUp, UiAction.panDown, UiAction.panRight
	];
	foreach (i, arrow; arrows) {
		const square = Rect(controls.x + cast(int) i * (side + gap), controls.y, side, side);
		p.button(square, "", moves[i]);
		drawArrow(*p.surface, square, arrow, ink);
	}
	const presetsX = controls.x + 4 * (side + gap) + p.px(8);
	zoomSegments(p, Rect(presetsX, controls.y, controls.right - presetsX, controls.h), view);
	footer(p, [
		FooterAction("Меньше", UiAction.zoomOut),
		FooterAction("Вписать", UiAction.fit),
		FooterAction("Больше", UiAction.zoomIn),
		FooterAction(isTable || !view.code.length ? "Повернуть" : "Код",
				isTable || !view.code.length ? UiAction.rotate : UiAction.source)
	]);
}
