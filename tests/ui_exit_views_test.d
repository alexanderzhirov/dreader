/// Exit buttons must be fully drawn, stay inside the screen and map to exit.
/// Settings deliberately has no exit control; its footer applies preferences.
module ui_exit_views_test;

import ui.contract : UiView, UiPage, UiAction, UiItem;
import ui.views.renderer : UiRenderer;
import ui.widgets.geometry : Rect, ScreenGeometry;
import ui.widgets.painter : wash;
import ui.views.media : mediaViewport;
import ui.reading.zoom : zoomPresets;
import std.path : buildPath;
import std.stdio : writeln;

private void button(UiRenderer renderer, ScreenGeometry g, Rect box, UiAction action)
{
	assert(!box.empty && box.intersect(g.screen) == box, "control outside the screen");
	foreach (x; [box.x, box.x + box.w / 2, box.right - 1])
		foreach (y; [box.y, box.y + box.h / 2, box.bottom - 1])
			assert(renderer.hit(x, y).action == action, "control hit target displaced");
	// The border painted at the corners must coincide with the touch target.
	const pixels = renderer.surface.pixels;
	foreach (x; [box.x, box.right - 1])
		foreach (y; [box.y, box.bottom - 1])
			assert(pixels[cast(size_t) y * g.width + x] != 255, "control border missing");
}

/// State and action labels must not look pressed before touch-down. Sample
/// inside the border, outside the inset caption, and verify its restoration.
private void idleButton(UiRenderer renderer, ScreenGeometry g, Rect box, UiAction action)
{
	button(renderer, g, box, action);
	assert(!renderer.isPressed, "opened screen retained a pressed control");
	const y = box.y + box.h / 2, x = box.x + g.px(8);
	const pixel = cast(size_t) y * g.width + x;
	assert(renderer.surface.pixels[pixel] == 255, "idle button has a filled background");
	assert(renderer.pressAt(box.x + box.w / 2, y) && renderer.isPressed);
	assert(renderer.surface.pixels[pixel] == 0, "button background did not invert on press");
	assert(renderer.releasePress() && !renderer.isPressed);
	assert(renderer.surface.pixels[pixel] == 255, "button background did not return to paper");
}

private void footerButtons(UiRenderer renderer, ScreenGeometry g, scope const(UiAction)[] actions)
{
	const r = g.footer;
	const gap = g.px(12), margin = g.px(24);
	const w = (r.w - 2 * margin - gap * cast(int)(actions.length - 1)) / cast(int) actions.length;
	foreach (i, action; actions)
		idleButton(renderer, g, Rect(r.x + margin + cast(int) i * (w + gap),
				r.y + g.px(13), w, r.h - g.px(26)), action);
}

/// The reading header keeps rotation in the corner it has in the object
/// views, so a turn made there is undone with the same tap; the bookmark
/// and then the screenshot control lie to its left.
private void readingHeaderButtons(UiRenderer renderer, ScreenGeometry g)
{
	static immutable UiAction[3] order = [
		UiAction.screenshot, UiAction.addBookmark, UiAction.rotate
	];
	int[3] left = int.max, right = -1;
	foreach (y; 0 .. g.header.h)
		foreach (x; 0 .. g.width)
			foreach (i, action; order)
				if (renderer.hit(x, y).action == action) {
					if (x < left[i])
						left[i] = x;
					if (x > right[i])
						right[i] = x;
				}
	foreach (i; 0 .. order.length)
		assert(right[i] >= 0, "reading header misses a control");
	assert(right[2] == g.width - 1, "rotate must take the header corner");
	assert(right[1] < left[2], "the bookmark must lie left of rotate");
	assert(right[0] < left[1], "the screenshot must lie left of the bookmark");
}

/// Every screen offers the screenshot control inside the top panel, with
/// an inked icon and without touching the back button.
private void screenshotControl(UiRenderer renderer, ScreenGeometry g)
{
	const header = g.header;
	int left = int.max, right = -1;
	foreach (y; 0 .. header.h)
		foreach (x; 0 .. g.width)
			if (renderer.hit(x, y).action == UiAction.screenshot) {
				if (x < left)
					left = x;
				if (x > right)
					right = x;
			}
	assert(right >= 0, "missing screenshot control");
	assert(left >= g.px(124) && right < g.width,
			"screenshot control overlaps back or leaves the screen");
	size_t ink;
	foreach (y; 0 .. header.h - g.px(3))
		foreach (x; left .. right + 1)
			if (renderer.surface.pixels[cast(size_t) y * g.width + x] < 240)
				++ink;
	assert(ink > 0, "screenshot icon not drawn");
}

/// The quick zoom presets lie in one row between the object and the
/// footer, below the object viewport and inside the screen.
private void zoomPresetRow(UiRenderer renderer, ScreenGeometry g)
{
	const area = mediaViewport(g);
	assert(!area.empty, "object viewport collapsed");
	foreach (preset; zoomPresets) {
		bool found;
		foreach (y; area.bottom .. g.footer.y)
			foreach (x; 0 .. g.width)
				if (!found && renderer.hit(x, y).action == UiAction.zoomTo
						&& renderer.hit(x, y).index == preset)
					found = true;
		assert(found, "missing quick zoom preset");
	}
}

/// Square arrow buttons start the control row under the object; each is a
/// neutral idle button with an inked arrow in its center.
private void arrowButtons(UiRenderer renderer, ScreenGeometry g)
{
	const area = mediaViewport(g);
	const y = area.bottom + g.px(8) + g.px(64) + g.px(10), side = g.px(104), gap = g.px(12);
	static immutable UiAction[4] moves = [
		UiAction.panLeft, UiAction.panUp, UiAction.panDown, UiAction.panRight
	];
	foreach (i, action; moves) {
		const box = Rect(g.body.x + cast(int) i * (side + gap), y, side, side);
		idleButton(renderer, g, box, action);
		assert(renderer.surface.pixels[cast(size_t)(box.y + box.h / 2) * g.width + box.x + box.w / 2] < 128,
				"arrow icon missing");
	}
}

private Rect preferenceButton(ScreenGeometry g, Rect column, int logicalRowHeight, int rowY)
{
	const w = column.w * 45 / 100;
	return Rect(column.right - w, rowY + g.px(17), w, g.px(logicalRowHeight) - g.px(34));
}

private void settingsButtons(UiRenderer renderer, ScreenGeometry g)
{
	auto left = g.body, right = left;
	const landscape = g.width > g.height, gap = g.px(44);
	if (landscape) {
		left.w = (left.w - gap) / 2;
		right.x = left.right + gap;
		right.w = left.w;
	}
	const rows = g.px(118), title = g.px(68);
	const first = left.y + title;
	idleButton(renderer, g, preferenceButton(g, left, 118, first), UiAction.togglePaged);
	idleButton(renderer, g, preferenceButton(g, left, 118, first + 2 * rows),
			UiAction.toggleAutoSave);
	const engine = landscape ? right.y + title : first + 3 * rows + title;
	idleButton(renderer, g, preferenceButton(g, right, 118, engine + rows), UiAction.warmMermaid);
}

/// Compare every pixel to ensure no document/neighboring controls flash.
private void inverted(UiRenderer renderer, ScreenGeometry g, Rect box, scope const(ubyte)[] original)
{
	assert(!box.empty && g.screen.intersect(box) == box);
	const pixels = renderer.surface.pixels;
	foreach (y; 0 .. g.height)
		foreach (x; 0 .. g.width) {
			const i = cast(size_t) y * g.width + x;
			assert(pixels[i] == (box.contains(x, y) ? 255 - original[i] : original[i]),
					"press changed pixels outside the target or failed to invert");
		}
}

private void pressButton(UiRenderer renderer, ScreenGeometry g, Rect box, ref const UiView view)
{
	const original = renderer.surface.pixels.dup;
	const x = box.x + box.w / 2, y = box.y + box.h / 2;
	const before = renderer.hit(x, y);
	assert(renderer.pressAt(x, y) && renderer.isPressed);
	inverted(renderer, g, box, original);
	assert(renderer.hit(x, y) == before);
	assert(!renderer.pressAt(x, y), "repeating contact inverted twice");
	assert(renderer.render(view) && renderer.isPressed, "repaint lost active button");
	inverted(renderer, g, box, original);
	assert(renderer.releasePress() && !renderer.isPressed);
	assert(renderer.surface.pixels == original, "release left residual pixels");
	assert(!renderer.releasePress(), "repeated release modified pixels");
}

private void menuButtons(UiRenderer renderer, ScreenGeometry g, ref const UiView view)
{
	const cols = g.width > g.height ? 3 : 2, rows = (6 + cols - 1) / cols;
	const margin = g.px(44), gap = g.px(20), row = g.px(122);
	const top = g.height - (g.px(114) + row * rows + gap * (rows - 1) + g.px(42));
	const close = Rect(g.width - margin - g.px(102), top + g.px(16), g.px(102), g.px(68));
	const leave = Rect(close.x - gap - g.px(222), close.y, g.px(222), close.h);
	button(renderer, g, leave, UiAction.leaveApp);
	button(renderer, g, close, UiAction.back);
	assert(leave.intersect(close).empty);
	// Adding exit must not obscure any existing reading menu actions.
	static immutable UiAction[6] actions = [
		UiAction.outline, UiAction.search, UiAction.addBookmark,
		UiAction.bookmarks, UiAction.appearance, UiAction.library
	];
	const w = (g.width - 2 * margin - (cols - 1) * gap) / cols;
	foreach (i, action; actions)
		button(renderer, g, Rect(margin + cast(int)(i % cols) * (w + gap),
				top + g.px(114) + cast(int)(i / cols) * (row + gap), w, row), action);
	assert(renderer.hit(0, 0).action == UiAction.back, "modal underlay still active");
	const original = renderer.surface.pixels.dup;
	assert(!renderer.pressAt(0, 0) && renderer.surface.pixels == original,
			"invisible menu-dismiss zone or underneath header flashed");
	pressButton(renderer, g, leave, view);
	// A page transition cancels an outstanding press; never reinvert
	// the old rect on the new page.
	assert(renderer.pressAt(close.x, close.y));
}

private void readingFeedback(UiRenderer renderer, ScreenGeometry g, ref UiView view)
{
	view.page = UiPage.reading;
	assert(renderer.render(view));
	const region = g.reader;
	const original = renderer.surface.pixels.dup;
	const y = region.y + region.h / 2;
	foreach (x; [region.x, region.w / 2, region.right - 1]) {
		assert(renderer.hit(x, y).action != UiAction.none);
		assert(!renderer.pressAt(x, y) && !renderer.isPressed);
		assert(renderer.surface.pixels == original, "invisible swipe or page-tap area flashed");
	}
	assert(!renderer.pressAt(-1, y) && !renderer.pressAt(g.width, y));
	pressButton(renderer, g, Rect(0, 0, g.px(124), g.header.h - g.px(3)), view);
	const top = g.footer.y + g.px(16) + g.px(8) + g.px(4);
	pressButton(renderer, g, Rect(0, top, g.px(146), g.footer.bottom - top), view);
}

private void listFeedback(UiRenderer renderer, ScreenGeometry g, ref UiView view)
{
	view.page = UiPage.bookmarks;
	view.items = [
		UiItem("First", "", UiAction.selectItem, 123, true),
		UiItem("Second", "", UiAction.selectItem, 456)
	];
	assert(renderer.render(view));
	const row = Rect(0, g.reader.y + g.px(180), g.width, g.px(148));
	assert(renderer.surface.pixels[cast(size_t)(row.y + row.h / 2) * g.width + g.px(20)] == wash,
			"selected list row lost its persistent position indicator");
	const deleteBox = Rect(row.right - g.px(132), row.y + g.px(30),
			g.px(132) - g.px(24), row.h - g.px(60));
	assert(renderer.hit(deleteBox.x, deleteBox.y).action == UiAction.removeBookmark);
	pressButton(renderer, g, deleteBox, view);
	// Visible row also gets feedback when the delete sub-control isn't hit.
	const original = renderer.surface.pixels.dup;
	assert(renderer.pressAt(g.px(100), row.y + row.h / 2));
	inverted(renderer, g, row, original);
	// Same screen and position but different row: discard feedback.
	view.listOffset = 1;
	assert(renderer.render(view) && !renderer.isPressed);
	const shifted = renderer.surface.pixels.dup;
	assert(!renderer.releasePress() && renderer.surface.pixels == shifted);
	view.items = null;
	view.listOffset = 0;
}

int main(string[] args)
{
	assert(args.length == 2, "pass engine resource directory");
	auto renderer = new UiRenderer;
	scope (exit)
		renderer.close();
	assert(renderer.open(buildPath(args[1], "fonts/OpenSans-Variable.ttf"),
			buildPath(args[1], "fonts/JetBrainsMono-Regular.ttf"), 1404, 1872));
	foreach (dimensions; [
			[1404u, 1872u], [1872u, 1404u], [702u, 936u], [936u, 702u],
			[320u, 240u], [240u, 320u]
		]) {
		assert(renderer.resize(dimensions[0], dimensions[1]));
		const g = ScreenGeometry(dimensions[0], dimensions[1]);
		UiView view;
		view.title = "DReader-test.md";
		view.page = UiPage.menu;
		assert(renderer.render(view));
		menuButtons(renderer, g, view);
		view.page = UiPage.library;
		assert(renderer.render(view) && !renderer.isPressed);
		assert(!renderer.releasePress());
		readingFeedback(renderer, g, view);
		if (g.width >= 702)
			listFeedback(renderer, g, view);
		view.page = UiPage.library;
		assert(renderer.render(view));
		footerButtons(renderer, g, [
			UiAction.libraryToggle, UiAction.files, UiAction.settings,
			UiAction.leaveApp
		]);
		view.page = UiPage.files;
		assert(renderer.render(view));
		footerButtons(renderer, g, [
			UiAction.library, UiAction.back, UiAction.leaveApp
		]);
		view.page = UiPage.settings;
		static immutable string[2] messages = [
			"", "Проверка сообщения в настройках"
		];
		foreach (message; messages) {
			view.message = message;
			assert(renderer.render(view));
			footerButtons(renderer, g, [UiAction.apply]);
			if (!message.length)
				settingsButtons(renderer, g);
			foreach (y; 0 .. g.height)
				foreach (x; 0 .. g.width)
					assert(renderer.hit(x, y).action != UiAction.leaveApp,
							"settings must not contain an exit hit target");
		}
		// The toggles remain neutral for both possible values.
		view.message = null;
		view.paged = view.autoSave = view.warmMermaid = false;
		assert(renderer.render(view));
		settingsButtons(renderer, g);
		view.page = UiPage.appearance;
		assert(renderer.render(view));
		footerButtons(renderer, g, [UiAction.reset, UiAction.apply]);
		view.page = UiPage.search;
		assert(renderer.render(view));
		footerButtons(renderer, g, [UiAction.back, UiAction.inputText]);
		foreach (page; [UiPage.diagram, UiPage.table]) {
			view.page = page;
			view.code = null;
			assert(renderer.render(view));
			footerButtons(renderer, g, [
				UiAction.zoomOut, UiAction.fit, UiAction.zoomIn, UiAction.rotate
			]);
			zoomPresetRow(renderer, g);
			arrowButtons(renderer, g);
			screenshotControl(renderer, g);
		}
		static immutable UiPage[4] headerPages = [
			UiPage.library, UiPage.settings, UiPage.search, UiPage.reading
		];
		foreach (page; headerPages) {
			view.page = page;
			assert(renderer.render(view));
			screenshotControl(renderer, g);
			if (page == UiPage.reading)
				readingHeaderButtons(renderer, g);
		}
		view.page = UiPage.code;
		foreach (wrap; [true, false]) {
			view.wrap = wrap;
			view.code = "auto value = 42;";
			assert(renderer.render(view));
			footerButtons(renderer, g, [
				UiAction.wrap, UiAction.zoomOut, UiAction.zoomIn, UiAction.back
			]);
		}
		assert(renderer.hit(-1, 0).action == UiAction.none);
		assert(renderer.hit(g.width, 0).action == UiAction.none);
		assert(renderer.hit(0, g.height).action == UiAction.none);
	}
	writeln("UI_EXIT_VIEWS_PASS layouts=6");
	writeln("UI_PRESS_VIEWS_PASS layouts=6 pixel_exact=1 repaint=1 modal=1");
	writeln("UI_IDLE_BUTTONS_PASS layouts=6 footer=1 toggles=1 code_wrap=1 search=1");
	writeln("UI_ZOOM_CONTROLS_PASS layouts=6 presets=", zoomPresets.length,
			" arrows=4 screenshot=1");
	return 0;
}
