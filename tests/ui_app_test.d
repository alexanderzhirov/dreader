/// Real document/worker/UI integration, with PNGs from the same painter
/// as InkView. No synthetic success result stands in for a rendered object.
module ui_app_test;
import ui.controller : UiController;
import ui.contract : UiAction, UiPage;
import ui.paths : UiPaths;
import ui.platform.device : UiEvent, UiEventKind;
import ui.platform.events : InputMapper;
import ui.platform.abi : evtPointerDown, evtPointerUp, evtPointerMove, evtPointerCancel;
import ui.widgets.geometry : readerRect;
import dreader.session : ViewObject, ViewObjectKind, SearchResults;
import pbengine.surface : GraySurface;
import std.file : write, mkdir, dirEntries, SpanMode, read;
import std.array : array;
import ui.reading.zoom : zoomPresets;
import std.format : format;
import core.thread : Thread;
import core.time : MonoTime, msecs, seconds;
import std.stdio : writeln;
import std.path : buildPath;
import std.algorithm.comparison : max, min;

private struct TouchPoint {
	int x, y;
}

// Exercise the actual hit map rather than duplicate the screen layout here.
// Each press is sampled while the pointer is still down, before activation.
private TouchPoint locateControl(UiController app, UiAction action, size_t index = 0)
{
	for (int y = 8; y < app.surface.height; y += 16)
		for (int x = 8; x < app.surface.width; x += 16) {
			const h = app.hit(x, y);
			if (h.action == action && h.index == index)
				return TouchPoint(x, y);
		}
	assert(0, format("missing control %s[%d] on %s", action, index, app.page));
}

private void assertReaderPressUntouched(UiController app)
{
	const view = readerRect(app.surface.width, app.surface.height);
	const old = app.surface.pixels.dup;
	const pos = app.reading.session.position;
	// Both the invisible tap-to-page edges and central document area are
	// gesture targets, not painted controls. Swiping must not flash them.
	foreach (point; [
		TouchPoint(view.x + 4, view.y + view.h / 2),
		TouchPoint(view.x + view.w / 2, view.y + view.h / 2),
		TouchPoint(view.right - 4, view.y + view.h / 2)
	]) {
		app.event(UiEvent(UiEventKind.press, point.x, point.y));
		assert(app.page == UiPage.reading && app.surface.pixels == old
				&& app.reading.session.position == pos, "document touch flashed or navigated");
		app.event(UiEvent(UiEventKind.pressCancel, point.x, point.y));
		assert(app.surface.pixels == old, "gesture cancellation changed the document");
	}
}

// Real scroll-mode regression, separate from the screenshot document. The
// first two sections fit individually on a page, the third is taller than
// multiple viewports, and 22 more short sections exercise window traversal.
// Plain code and tables make distinct geometry markers without waiting for JS.
private void testContinuous(UiController app, string docsDir)
{
	const path = buildPath(docsDir, "continuous-fixture.md");
	string markdown = "# Первая короткая секция\n\n```text\nFIRST SECTION MARKER\n```\n\n" ~ "## Вторая короткая секция\n\n| Поле | Значение |\n| --- | --- |\n| SECOND | TABLE MARKER |\n\n" ~ "## Длинная секция\n\n";
	foreach (i; 0 .. 60)
		markdown ~= format("Строка %d. Непрерывная прокрутка перемещает текст на точное расстояние.\n\n",
				i);
	foreach (i; 0 .. 22) {
		markdown ~= format("## Дополнительная секция %d\n\n", i);
		markdown ~= "Этот короткий раздел содержит собственный текст.\n\n" ~ "Следующий абзац проверяет переход между соседними разделами.\n\n";
		switch (i % 3) {
		case 0:
			markdown ~= "```text\nPLAIN CODE\n```\n\n";
			break;
		case 1:
			markdown ~= "| A | B |\n| --- | --- |\n| 1 | 2 |\n\n";
			break;
		case 2:
			markdown ~= "Короткий текст между соседними разделами.\n\n";
			break;
		default:
			assert(0);
		}
	}
	write(path, markdown);
	assert(!app.preferences.paged, "scroll preference was not restored");
	assert(app.openFile(path), app.errorMessage);
	app.event(UiEvent(UiEventKind.show));
	assert(app.page == UiPage.reading);
	auto session = app.reading.session;
	const viewport = readerRect(1404, 1872);
	const h = cast(uint) viewport.h, w = cast(uint) viewport.w;
	assert(session.model.sectionCount == 25);
	assert(session.position.section == 0 && session.position.offset == 0);
	assert(session.surface.width == w && session.surface.height == h);
	assert(!app.busy, "plain scroll fixture must not need background JS");
	assertReaderPressUntouched(app);

	ViewObject marker(ViewObjectKind kind, size_t section)
	{
		foreach (ref const obj; session.visibleObjects)
			if (obj.kind == kind && obj.section == section)
				return cast(ViewObject) obj;
		assert(0, format("missing visible %s for section %d", kind, section));
	}

	const code = marker(ViewObjectKind.code, 0);
	const table = marker(ViewObjectKind.table, 1);
	assert(code.box.y < table.box.y && table.box.visibleHeight > 0,
			"two short adjacent sections must share one viewport");
	// The code frame spans the text column exactly like a table's borders:
	// the first and last non-white columns of a row through each match.
	uint[2] inkSpan(uint row)
	{
		const line = session.surface.pixels[cast(size_t) row * w .. cast(size_t)(row + 1) * w];
		uint[2] span = [w, 0];
		foreach (x, shade; line)
			if (shade < 0xf0) {
				if (span[0] == w)
					span[0] = cast(uint) x;
				span[1] = cast(uint) x;
			}
		return span;
	}

	const codeSpan = inkSpan(code.box.visibleTop + code.box.visibleHeight / 2);
	const tableSpan = inkSpan(table.box.visibleTop + table.box.visibleHeight / 2);
	assert(codeSpan == tableSpan, format("code frame %s, table %s", codeSpan, tableSpan));
	const boundary = session.contentHeight;
	assert(boundary > 73 && boundary + 23 < h && table.box.y >= cast(int) boundary);
	// Hit a table in the next section even while the active top position is
	// still section zero. The preview must use that object's true section.
	app.event(UiEvent(UiEventKind.tap,
			viewport.x + table.box.x + cast(int)(table.box.width / 2),
			viewport.y + cast(int)(table.box.visibleTop + table.box.visibleHeight / 2)));
	assert(app.page == UiPage.table, "visible next-section table could not be inspected");
	app.command(UiAction.back);
	assert(app.page == UiPage.reading && session.position.section == 0
			&& session.position.offset == 0);
	// Compare the real preview raster with the same table when its section
	// owns the top of the viewport. A mistaken section-local NodeId lookup
	// could otherwise display an unrelated paragraph as a table.
	GraySurface adjacentPreview, ownPreview;
	scope (exit) {
		adjacentPreview.dispose();
		ownPreview.dispose();
	}
	string source, language;
	assert(session.inspectObject(table, adjacentPreview, source, language));
	assert(session.gotoSection(1, 0));
	assert(session.inspectObject(marker(ViewObjectKind.table, 1), ownPreview, source, language));
	assert(adjacentPreview.width == ownPreview.width
			&& adjacentPreview.height == ownPreview.height
			&& adjacentPreview.pixels == ownPreview.pixels);
	assert(session.gotoSection(0, 0));
	app.event(UiEvent(UiEventKind.show));

	uint crossings;
	void swipeAndCheck(int delta)
	{
		assert(delta != 0 && delta < cast(int) h && delta > -cast(int) h);
		const before = session.position;
		auto old = session.surface.pixels.dup;
		assert(old.length == cast(size_t) w * h);
		app.event(UiEvent(UiEventKind.swipe, viewport.x + viewport.w / 2,
				viewport.y + viewport.h / 2, 0, -delta));
		const after = session.position;
		auto now = session.surface.pixels;
		assert(now.length == old.length);
		const distance = cast(size_t)(delta > 0 ? delta : -delta) * w;
		const overlap = old.length - distance;
		// All common rows, not merely the numeric position, must match.
		// This catches blank end-of-section gaps, skipped headings and
		// clipped/stretched bitmaps when the gesture crosses a boundary.
		if (delta > 0)
			assert(now[0 .. overlap] == old[distance .. $],
					format("forward pixel overlap failed: %s -> %s, delta=%d", before, after, delta));
		else
			assert(now[distance .. $] == old[0 .. overlap],
					format("backward pixel overlap failed: %s -> %s, delta=%d",
						before, after, delta));
		assert(now != old, "swipe did not change the viewport pixels");
		if (after.section != before.section)
			++crossings;
	}

	swipeAndCheck(73);
	assert(session.position.section == 0 && session.position.offset == 73);
	assert(marker(ViewObjectKind.code, 0).box.y == code.box.y - 73);
	assert(marker(ViewObjectKind.table, 1).box.y == table.box.y - 73);
	const across = cast(int) boundary - 73 + 23;
	swipeAndCheck(across);
	assert(session.position.section == 1 && session.position.offset == 23,
			"forward swipe lost its pixel remainder at the section boundary");
	swipeAndCheck(-across);
	assert(session.position.section == 0 && session.position.offset == 73,
			"backward swipe did not restore the original logical position");

	// Every entry point (physical key, viewport edge and horizontal swipe)
	// shares the shorter scroll-mode increment, not a full page advance.
	assert(session.gotoSection(2, 0));
	app.event(UiEvent(UiEventKind.show));
	assert(session.contentHeight > 2 * h && session.position.section == 2);
	const increment = max(1u, h / 4);
	app.event(UiEvent(UiEventKind.next));
	assert(session.position.section == 2 && session.position.offset == increment);
	app.event(UiEvent(UiEventKind.tap, viewport.right - 4, viewport.y + viewport.h / 2));
	assert(session.position.section == 2 && session.position.offset == 2 * increment);
	app.event(UiEvent(UiEventKind.swipe, viewport.x + viewport.w / 2,
			viewport.y + viewport.h / 2, -180, 0));
	assert(session.position.section == 2 && session.position.offset == 3 * increment);
	app.event(UiEvent(UiEventKind.previous));
	assert(session.position.section == 2 && session.position.offset == 2 * increment);
	swipeAndCheck(117);
	assert(session.position.section == 2 && session.position.offset == 2 * increment + 117);

	// Exercise window rebuilding well beyond the initially loaded section.
	assert(session.gotoSection(9, 0));
	app.event(UiEvent(UiEventKind.show));
	assert(session.position.section == 9);
	foreach (i; 0 .. 8)
		swipeAndCheck(173);
	assert(session.position.section > 9);
	foreach (i; 0 .. 8)
		swipeAndCheck(-173);
	assert(session.position.section == 9 && session.position.offset == 0);
	assert(crossings >= 4);

	// The final short section must not create a mostly empty last page.
	// Clamp the top to the last full continuous viewport; advancing farther
	// stays stationary, while moving away from the end is still pixel-exact.
	assert(session.gotoSection(session.model.sectionCount - 1, 0));
	app.event(UiEvent(UiEventKind.show));
	assert(session.atDocumentEnd);
	const endPosition = session.position;
	auto endPixels = session.surface.pixels.dup;
	app.event(UiEvent(UiEventKind.swipe, viewport.x + viewport.w / 2,
			viewport.y + viewport.h / 2, 0, -117));
	assert(session.atDocumentEnd && session.position == endPosition
			&& session.surface.pixels == endPixels, "scroll moved beyond document end");
	swipeAndCheck(-117);
	assert(!session.atDocumentEnd);
	swipeAndCheck(117);
	assert(session.atDocumentEnd && session.position == endPosition
			&& session.surface.pixels == endPixels);

	// Search/restore use section-qualified anchors in a stitched viewport.
	auto matches = new SearchResults;
	assert(session.gotoSection(0, 0));
	assert(session.search("TABLE MARKER", matches) && matches.count == 1
			&& matches.hits[0].section == 1);
	assert(session.jump(matches.hits[0]) && session.position.section == 1);
	const stored = session.position;
	assert(session.saveBookmark() && session.gotoSection(2, 0));
	session.loadBookmark();
	assert(session.position == stored, "continuous bookmark lost section-relative offset");
	app.event(UiEvent(UiEventKind.show));

	// Switching back to paged mode restores isolated short sections and the
	// original 90%-viewport page step for long sections.
	app.command(UiAction.settings);
	app.command(UiAction.togglePaged);
	app.command(UiAction.apply);
	assert(app.preferences.paged && app.page == UiPage.reading);
	session = app.reading.session;
	assert(session.gotoSection(0, 0));
	app.event(UiEvent(UiEventKind.show));
	assert(session.maxScroll == 0, "short section unexpectedly taller than a page");
	foreach (ref const obj; session.visibleObjects)
		assert(obj.kind != ViewObjectKind.table, "paged view leaked a later section");
	app.event(UiEvent(UiEventKind.next));
	assert(session.position.section == 1 && session.position.offset == 0);
	assert(session.gotoSection(2, 0));
	app.event(UiEvent(UiEventKind.show));
	app.event(UiEvent(UiEventKind.next));
	assert(session.position.section == 2 && session.position.offset == cast(uint)(h * 0.9)
			&& session.position.offset > increment);
	writeln("UI_SCROLL_TEST PASS sections=25 crossings=", crossings, " pixel_overlap=1 short_sections=1 next_section_preview=1 physical_edge_swipe=1 paged_restored=1 clamped_end=1 search_bookmark=1");
}

int main(string[] args)
{
	assert(args.length == 4 || args.length == 5 && args[4] == "--scroll-only");
	auto app = new UiController(UiPaths.fromRoot(args[1], args[2]));
	scope (exit)
		app.shutdown();
	assert(app.start(1404, 1872));
	if (args.length == 5) {
		// Fast foreground-only repro while iterating the section compositor.
		if (app.preferences.paged) {
			app.command(UiAction.settings);
			app.command(UiAction.togglePaged);
			app.command(UiAction.apply);
		}
		testContinuous(app, args[2]);
		return 0;
	}
	void shot(string name)
	{
		assert(app.capture(buildPath(args[3], name)), name);
	}

	void go(UiAction a, size_t index = 0)
	{
		app.command(a, index);
	}

	void ready()
	{
		auto deadline = MonoTime.currTime + 180.seconds;
		while (app.busy && MonoTime.currTime < deadline) {
			app.event(UiEvent(UiEventKind.timer));
			Thread.sleep(25.msecs);
		}
		assert(!app.busy, "background render timeout");
		assert(app.reading.session.queueStats.failed == 0, "real worker failed");
	}

	auto rect = readerRect(1404, 1872);
	bool openKind(ViewObjectKind kind)
	{
		auto session = app.reading.session;
		foreach (i; 0 .. 8) {
			foreach (obj; session.visibleObjects) {
				if (obj.kind != kind)
					continue;
				const x = rect.x + obj.box.x + cast(int) obj.box.width / 2;
				const y = rect.y + cast(int) obj.box.visibleTop + cast(int) obj.box.visibleHeight
					/ 2;
				app.event(UiEvent(UiEventKind.tap, x, y));
				return app.page == UiPage.diagram || app.page == UiPage.code
					|| app.page == UiPage.table;
			}
			if (session.position.offset >= session.maxScroll)
				break;
			go(UiAction.next);
		}
		return false;
	}

	auto input = new InputMapper;
	void touch(int event, TouchPoint point)
	{
		app.event(input.map(event, point.x, point.y));
	}
	// The press must affect only a small region, retain the hit target and
	// not execute the command. Check both cancellation forms; returning to
	// the original point after a drag must not become a second activation.
	TouchPoint controlPress(UiAction action, size_t index = 0)
	{
		const point = locateControl(app, action, index);
		const view = app.page;
		const original = app.surface.pixels.dup;
		const pixel = cast(size_t) point.y * app.surface.width + point.x;
		void down()
		{
			touch(evtPointerDown, point);
			const pressed = app.surface.pixels;
			assert(app.page == view && pressed[pixel] != original[pixel],
					format("no visual feedback for %s[%d] before release", action, index));
			size_t changed;
			foreach (i, shade; pressed)
				if (shade != original[i])
					++changed;
			assert(changed > 0 && changed < pressed.length / 2,
					"press affected unrelated screen area");
			const h = app.hit(point.x, point.y);
			assert(h.action == action && h.index == index, "press changed activation target");
		}

		void restored()
		{
			assert(app.page == view && app.surface.pixels == original,
					format("cancel did not restore pixels for %s[%d]", action, index));
		}

		down();
		touch(evtPointerCancel, point);
		restored();
		touch(evtPointerUp, point);
		restored();
		down();
		const moved = TouchPoint(point.x + (point.x + 64 < app.surface.width ? 64 : -64), point.y);
		touch(evtPointerMove, moved);
		restored();
		touch(evtPointerMove, point);
		touch(evtPointerUp, point);
		restored();
		down();
		return point;
	}

	void assertReleased()
	{
		const pixels = app.surface.pixels.dup;
		app.event(UiEvent(UiEventKind.show));
		assert(app.surface.pixels == pixels, "control remained pressed after page transition");
	}

	assert(app.page == UiPage.library);
	// A physical Menu key on settings must return, not overwrite the return screen.
	go(UiAction.settings);
	app.event(UiEvent(UiEventKind.menu));
	assert(app.page == UiPage.library);
	touch(evtPointerUp, controlPress(UiAction.files));
	assert(app.page == UiPage.files);
	assertReleased();
	shot("02-files.png");
	touch(evtPointerUp, controlPress(UiAction.selectItem, 0));
	assert(app.page == UiPage.reading, app.errorMessage);
	assert(app.reading.session.model.sectionCount >= 2);
	assert(app.busy, "expected visible lazy rendering");
	shot("04-background.png");
	auto old = app.reading.session.position.section;
	// Reading must navigate while workers own the JS; no modal blocking.
	go(UiAction.menu);
	shot("05-menu.png");
	go(UiAction.outline);
	assert(app.page == UiPage.outline);
	shot("06-outline.png");
	go(UiAction.selectItem, 1);
	assert(app.page == UiPage.reading && app.reading.session.position.section != old);
	go(UiAction.menu);
	go(UiAction.outline);
	go(UiAction.selectItem, 0);
	// Stay inside the still-pending full-screen diagram. Only timer events
	// may publish the finished SVG: no reopening or navigation is allowed.
	assert(app.busy, "expected pending diagram before entering preview");
	assert(openKind(ViewObjectKind.diagram), app.errorMessage);
	assert(app.page == UiPage.diagram && app.busy);
	auto pendingPreview = app.surface.pixels.dup;
	ready();
	assert(app.page == UiPage.diagram && app.surface.pixels != pendingPreview,
			"completed diagram did not repaint stationary preview");
	assert(app.reading.session.queueStats.ready > 0);
	shot("10-diagram.png");
	go(UiAction.back);
	assert(app.page == UiPage.reading);
	shot("03-reading.png");
	assertReaderPressUntouched(app);
	go(UiAction.menu);
	{
		// A modal outside tap dismisses the sheet, but its invisible
		// target must never invert the whole underlying reader.
		const point = TouchPoint(rect.x + rect.w / 2, rect.y + 4);
		assert(app.hit(point.x, point.y).action == UiAction.back);
		const before = app.surface.pixels.dup;
		touch(evtPointerDown, point);
		assert(app.page == UiPage.menu && app.surface.pixels == before);
		touch(evtPointerCancel, point);
		assert(app.surface.pixels == before);
	}
	auto outlinePress = controlPress(UiAction.outline);
	// A non-touch back command while the finger is held must clear feedback.
	go(UiAction.back);
	assert(app.page == UiPage.reading);
	touch(evtPointerCancel, outlinePress);
	assertReleased();
	go(UiAction.menu);
	touch(evtPointerUp, controlPress(UiAction.outline));
	assert(app.page == UiPage.outline);
	assertReleased();
	go(UiAction.back);
	assert(app.page == UiPage.reading);
	assert(openKind(ViewObjectKind.diagram), app.errorMessage);
	assert(app.page == UiPage.diagram);
	{
		// A cached Mermaid diagram is painted from its vectors for the
		// visible window: 100% is reading-size text, not a magnified raster.
		const inspected = app.inspection;
		assert(inspected.isVector && inspected.zoom.fitted,
				"cached Mermaid must open as a fitted vector view");
		const fitted = app.surface.pixels.dup;
		foreach (preset; zoomPresets) {
			const point = locateControl(app, UiAction.zoomTo, preset);
			assert(app.hit(point.x, point.y).index == preset);
		}
		touch(evtPointerUp, controlPress(UiAction.zoomTo, 100));
		assert(!inspected.zoom.fitted && inspected.zoom.percent == 100
				&& app.surface.pixels != fitted, "100% preset did not repaint the vector window");
		go(UiAction.zoomIn);
		assert(inspected.zoom.percent == 125);
		go(UiAction.zoomOut);
		go(UiAction.zoomOut);
		assert(inspected.zoom.percent == 75);
		go(UiAction.zoomTo, 400);
		const cx = inspected.zoom.centerX, cy = inspected.zoom.centerY;
		go(UiAction.panRight);
		go(UiAction.panDown);
		assert(inspected.zoom.centerX > cx || inspected.zoom.centerY > cy,
				"pan did not move a 400% view");
		go(UiAction.fit);
		assert(inspected.zoom.fitted && inspected.zoom.centerX == 0.5
				&& app.surface.pixels == fitted, "fit did not restore the exact fitted vector view");
		// The top panel saves exactly the current screen.
		const screens = buildPath(args[2], "screens");
		touch(evtPointerUp, controlPress(UiAction.screenshot));
		auto saved = dirEntries(screens, "dreader-*.png", SpanMode.shallow).array;
		assert(saved.length == 1 && app.noticeText.length
				&& app.surface.pixels != fitted, "screenshot was not saved or confirmed");
		const png = cast(const(ubyte)[]) read(saved[0].name);
		assert(png[16 .. 24] == [0, 0, 5, 124, 0, 0, 7, 80],
				"screenshot is not the full 1404x1872 screen");
		// The confirmation keeps the timer running, outlasts an early tick
		// and leaves on the first tick after its time is up.
		assert(app.timerNeeded, "a notice must keep the timer running");
		app.event(UiEvent(UiEventKind.timer));
		assert(app.noticeText.length && app.surface.pixels != fitted,
				"the notice left before its time");
		app.noticeMillis = 0;
		app.event(UiEvent(UiEventKind.timer));
		assert(!app.noticeText.length && app.surface.pixels == fitted,
				"the notice did not leave on the timer");
		assert(!app.timerNeeded, "an expired notice must not keep the timer running");
		go(UiAction.fit);
		assert(!app.noticeText.length && app.surface.pixels == fitted);
		writeln("UI_ZOOM_TEST PASS vector=1 presets=", zoomPresets.length, " screenshot=1");
	}
	go(UiAction.zoomIn);
	go(UiAction.panRight);
	go(UiAction.source);
	assert(app.page == UiPage.code);
	go(UiAction.back);
	assert(app.page == UiPage.diagram);
	go(UiAction.rotate);
	assert(app.surface.width == 1872 && app.surface.height == 1404);
	shot("14-landscape-diagram.png");
	go(UiAction.rotate);
	go(UiAction.back);
	assert(app.page == UiPage.reading);

	// Start at top again; actual normal-flow observations cover code/table.
	go(UiAction.menu);
	go(UiAction.outline);
	go(UiAction.selectItem, 1);
	ready();
	assert(openKind(ViewObjectKind.code), app.errorMessage);
	assert(app.page == UiPage.code);
	shot("11-code.png");
	go(UiAction.wrap);
	go(UiAction.panDown);
	go(UiAction.back);
	go(UiAction.menu);
	go(UiAction.outline);
	go(UiAction.selectItem, 1);
	assert(openKind(ViewObjectKind.table), app.errorMessage);
	assert(app.page == UiPage.table);
	shot("12-table.png");
	go(UiAction.back);
	assert(app.page == UiPage.reading);
	go(UiAction.menu);
	go(UiAction.search);
	app.searchText("точный");
	assert(app.page == UiPage.search);
	shot("07-search.png");
	go(UiAction.selectItem, 0);
	assert(app.page == UiPage.reading);
	go(UiAction.addBookmark);
	go(UiAction.menu);
	go(UiAction.bookmarks);
	assert(app.page == UiPage.bookmarks);
	shot("08-bookmarks.png");
	go(UiAction.selectItem, 0);
	assert(app.page == UiPage.reading);
	go(UiAction.menu);
	go(UiAction.appearance);
	assert(app.page == UiPage.appearance);
	const oldFont = app.preferences.fontSize;
	shot("09-appearance.png");
	const plus = controlPress(UiAction.fontPlus);
	touch(evtPointerUp, plus);
	touch(evtPointerUp, plus); // stray firmware release must not repeat the action
	go(UiAction.apply);
	assert(app.page == UiPage.reading && app.preferences.fontSize == oldFont + 2);
	go(UiAction.library);
	assert(app.page == UiPage.library);
	shot("01-library.png");
	go(UiAction.settings);
	shot("13-settings.png");
	go(UiAction.refreshEvery);
	go(UiAction.togglePaged);
	go(UiAction.apply);
	assert(app.page == UiPage.library && !app.preferences.paged);
	app.shutdown();
	// Verify durable recents, preferences and bookmarks after process-like restart.
	app = new UiController(UiPaths.fromRoot(args[1], args[2]));
	assert(app.start(1404, 1872));
	assert(app.preferences.fontSize == oldFont + 2 && !app.preferences.paged);
	go(UiAction.selectItem, 0);
	assert(app.page == UiPage.reading);
	go(UiAction.menu);
	go(UiAction.bookmarks);
	go(UiAction.selectItem, 0);
	assert(app.page == UiPage.reading);
	ready();
	testContinuous(app, args[2]);
	// Switch from history to the bounded, recursive document index.
	const folder = buildPath(args[2], "Collection");
	mkdir(folder);
	const indexed = buildPath(folder, "A-index-test.markdown");
	write(indexed, "# New indexed document\n\nNo JavaScript required.\n");
	go(UiAction.library);
	go(UiAction.libraryToggle);
	const indexDeadline = MonoTime.currTime + 10.seconds;
	while (app.indexing && MonoTime.currTime < indexDeadline) {
		app.event(UiEvent(UiEventKind.timer));
		Thread.sleep(10.msecs);
	}
	assert(!app.indexing && app.page == UiPage.library);
	touch(evtPointerUp, controlPress(UiAction.selectItem, 0));
	assert(app.page == UiPage.reading && app.reading.path == indexed);
	go(UiAction.library);
	go(UiAction.libraryToggle);
	go(UiAction.selectItem, 0);
	assert(app.page == UiPage.reading && app.reading.path == indexed);
	writeln("UI_LIBRARY_INDEX_UI_PASS recursive=1 history=1 open=1");
	writeln("UI_PRESS_TEST PASS footer=1 list_row=1 menu=1 body_untouched=1 cancel=1 drag_return=1 single_activation=1 page_transition=1");
	writeln(
			"UI_APP_TEST PASS screens=13 landscape=1 persistence=1 real_worker=1 stationary_preview=1");
	return 0;
}
