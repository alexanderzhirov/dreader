/// Source viewer: UTF-8-safe clipping, physical line numbers, wrapping,
/// horizontal viewport and JetBrains Mono text. No JavaScript in the UI.
module ui.views.code;

import ui.contract : UiView, UiAction;
import ui.widgets.geometry : Rect;
import ui.widgets.painter : Painter, ink, paper, muted, lineShade, wash;
import ui.widgets.text : TextAlign;
import ui.views.common : header, footer, FooterAction, fallback, emptyState;
import pbengine.font : GlyphMetrics;
import std.algorithm.comparison : min, max;
import std.conv : to;
import std.string : lineSplitter;
import std.utf : decode, UTFException;
import std.array : appender;

private size_t advanceScalar(scope const(char)[] input, size_t cursor)
{
	if (cursor >= input.length)
		return input.length;
	immutable start = cursor;
	try {
		auto cp = decode(input, cursor);
		return cursor;
	} catch (UTFException) {
		return start + 1;
	}
}

private size_t skipScalars(scope const(char)[] text, size_t count)
{
	size_t pos;
	foreach (_; 0 .. count) {
		if (pos == text.length)
			break;
		pos = advanceScalar(text, pos);
	}
	return pos;
}

private string expandTabs(scope const(char)[] line)
{
	auto result = appender!string;
	size_t column;
	foreach (ch; line) {
		if (ch == '\t') {
			const width = 4 - column % 4;
			foreach (_; 0 .. width)
				result.put(' ');
			column += width;
		} else {
			result.put(ch);
			// UTF-8 continuation bytes do not consume a display column.
			if ((cast(ubyte) ch & 0xc0) != 0x80)
				++column;
		}
		if (result.data.length >= 128 * 1024)
			break;
	}
	return result.data;
}

/// Returns the number of display rows painted for the given logical row.
private int paintRow(Painter p, Rect box, scope const(char)[] raw, int rowHeight,
		int size, size_t rowNumber, size_t pan, bool wrap, size_t columns, bool contrast)
{
	auto line = expandTabs(raw);
	auto start = wrap ? 0 : skipScalars(line, pan);
	int y = box.y;
	const gutter = p.px(146);
	if (contrast && rowNumber % 2 == 0)
		p.fill(Rect(box.x, y, box.w, rowHeight), 250);
	p.text(Rect(box.x, y, gutter - p.px(18), rowHeight),
			to!string(rowNumber + 1), size, muted, TextAlign.right, false, true);
	if (!line.length)
		return 1;
	if (start >= line.length)
		return 1;
	int rows;
	do {
		if (y + rowHeight > box.bottom)
			break;
		const end = wrap ? start + skipScalars(line[start .. $], columns) : line.length;
		p.text(Rect(box.x + gutter, y, box.w - gutter, rowHeight),
				line[start .. end], size, ink, TextAlign.left, false, true, false);
		y += rowHeight;
		++rows;
		start = end;
	}
	while (wrap && start < line.length);
	return max(1, rows);
}

void drawCode(Painter p, ref const UiView view)
{
	header(p, fallback(view.title, "Исходный код"), UiAction.back,
			"Повернуть", UiAction.rotate);
	const 
	body = p.geometry.body;
	p.text(Rect(body.x, body.y + p.px(12), body.w, p.px(70)),
			fallback(view.language, "Текст") ~ "  ·  JetBrains Mono", 32, muted);
	p.horizontal(body.x, body.right, body.y + p.px(82));

	const zoom = max(25u, min(400u, view.zoom));
	const size = max(18, min(112, cast(int)(32 * zoom / 100)));
	const height = p.px(size * 3 / 2);
	const rowsArea = Rect(body.x, body.y + p.px(98), body.w, max(0, body.h - p.px(280)));
	const gutter = p.px(146);
	p.vertical(rowsArea.x + gutter - p.px(10), rowsArea.y, rowsArea.bottom, lineShade);
	size_t columns = 1;
	if (p.mono.setSize(cast(uint) p.px(size))) {
		GlyphMetrics metric;
		if (p.mono.measureGlyph('M', p.mono.pixelSize, metric))
			columns = cast(size_t) max(1, (rowsArea.w - gutter) / max(1,
					(metric.advance64 + 32) / 64));
	}
	const offset = cast(size_t) max(0, view.panY);
	const hPan = cast(size_t) max(0, view.panX);
	size_t lineNo;
	int y = rowsArea.y;
	if (view.code.length) {
		foreach (line; lineSplitter(view.code)) {
			if (y + height > rowsArea.bottom)
				break;
			if (lineNo >= offset) {
				const rows = paintRow(p, Rect(rowsArea.x, y, rowsArea.w,
						rowsArea.bottom - y), line, height, size, lineNo, hPan,
						view.wrap, columns, view.codeContrast);
				y += height * rows;
			}
			++lineNo;
		}
	} else
		emptyState(p, rowsArea, "Нет исходного текста", view.message);

	const panel = Rect(body.x, body.bottom - p.px(166), body.w, p.px(150));
	const w = panel.w / 4;
	p.button(Rect(panel.x, panel.y, w - p.px(8), panel.h), "Влево", UiAction.panLeft);
	p.button(Rect(panel.x + w, panel.y, w - p.px(8), panel.h), "Вверх", UiAction.panUp);
	p.button(Rect(panel.x + w * 2, panel.y, w - p.px(8), panel.h), "Вниз", UiAction.panDown);
	p.button(Rect(panel.x + w * 3, panel.y, panel.w - w * 3, panel.h),
			"Вправо", UiAction.panRight);
	footer(p, [
		FooterAction(view.wrap ? "Перенос ✓" : "Перенос", UiAction.wrap),
		FooterAction("A−", UiAction.zoomOut),
		FooterAction("A+", UiAction.zoomIn),
		FooterAction("Назад", UiAction.back)
	]);
}
