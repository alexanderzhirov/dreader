/// A real Markdown/DOM/layout/reader/touch regression: no synthetic hit
/// regions, no browser URL handler, and no screenshots standing in for hits.
module ui_links_test;
import ui.controller : UiController;
import ui.contract : UiAction, UiPage;
import ui.paths : UiPaths;
import ui.platform.device : UiEvent, UiEventKind;
import ui.widgets.geometry : readerRect;
import dreader.session : ViewLink, SearchResults, ViewObject, ViewObjectKind;
import ui.library.catalog : FileCatalog;
import ui.navigation.links : LinkTargetKind, resolveLink;
import std.file : write, mkdirRecurse, symlink;
import std.path : buildPath;
import std.stdio : writeln;
import std.format : format;
import std.algorithm.searching : canFind;
import std.array : replace;
import core.thread : Thread;
import core.time : msecs;

private struct Point {
	int x, y;
}

private Point pointFor(UiController app, const ViewLink link)
{
	const view = readerRect(app.surface.width, app.surface.height);
	assert(link.box.visibleHeight && link.box.width);
	return Point(view.x + link.box.x + cast(int)(link.box.width / 2),
			view.y + cast(int)(link.box.visibleTop + link.box.visibleHeight / 2));
}

private ViewLink linkFor(UiController app, string target)
{
	foreach (ref const link; app.reading.session.visibleLinks)
		if (link.href == target)
			return link;
	assert(0, "Missing visible link: " ~ target);
}

private void tap(UiController app, const ViewLink link)
{
	const localX = link.box.x + cast(int)(link.box.width / 2);
	const localY = cast(int)(link.box.visibleTop + link.box.visibleHeight / 2);
	const hit = app.reading.session.linkAt(localX, localY);
	assert(hit.node == link.node && hit.section == link.section && hit.href == link.href);
	const p = pointFor(app, link);
	const old = app.surface.pixels.dup;
	app.event(UiEvent(UiEventKind.press, p.x, p.y));
	assert(app.surface.pixels == old, "A link must not invert a document area on press");
	app.event(UiEvent(UiEventKind.tap, p.x, p.y));
	assert(app.page == UiPage.reading);
}

private void tap(UiController app, string target)
{
	tap(app, linkFor(app, target));
}

private void rejected(UiController app, const ViewLink link)
{
	const old = app.reading.path, pos = app.reading.session.position;
	const surface = app.reading.session.surface.pixels.dup;
	tap(app, link);
	assert(app.reading.path == old && app.reading.session.position == pos);
	assert(app.reading.session.surface.pixels == surface);
	assert(app.errorMessage.length);
}

private void rejected(UiController app, string target)
{
	rejected(app, linkFor(app, target));
}

/// Pixels darker than `below` of the current frame inside a rectangle.
private size_t ink(UiController app, int x0, int y0, int x1, int y1, ubyte below = 128)
{
	size_t count;
	const s = app.surface;
	foreach (y; y0 .. y1)
		foreach (x; x0 .. x1)
			if (s.pixels[cast(size_t) y * s.width + x] < below)
				++count;
	return count;
}
/// Runs `action` with standard output redirected; returns what it printed.
private string captured(scope void delegate() action)
{
	import core.sys.posix.unistd : dup, dup2, close;
	import std.stdio : File, stdout;
	import std.file : readText, tempDir;

	const path = buildPath(tempDir, format("ui-links-%s.log", cast(size_t)&action));
	stdout.flush();
	const saved = dup(1);
	{
		auto sink = File(path, "w");
		dup2(sink.fileno, 1);
	}
	{
		scope (exit) {
			stdout.flush();
			dup2(saved, 1);
			close(saved);
		}
		action();
	}
	return readText(path);
}
/// Polls until background work is done; false after `seconds`.
private bool settles(UiController app, uint seconds)
{
	foreach (_; 0 .. seconds * 50) {
		app.event(UiEvent(UiEventKind.timer));
		if (!app.busy)
			return true;
		Thread.sleep(20.msecs);
	}
	return false;
}
/// A code block whose highlighting runs as background work.
/// Each name gets its own code, so no test finds its highlight cached.
private string codeDocument(string docs, string name)
{
	const path = buildPath(docs, name ~ ".md");
	write(path, "# Код\n\n```python\ndef " ~ name.replace("-",
			"_") ~ "(value):\n    return value * 2\n```\n\nТекст.\n");
	return path;
}

/// The device sends a show right after the start, which already presented
/// the splash: no second full refresh. Only a show after a hide repaints it,
/// and that show also resumes background work paused by the hide.
private void splashShow(string root, string docs)
{
	const path = codeDocument(docs, "splash-show");
	auto app = new UiController(UiPaths.fromRoot(root, docs), null, path);
	app.splashMillis = 1500;
	string log = captured(() {
		assert(app.start(720, 960) && app.splashing);
		app.event(UiEvent(UiEventKind.show));
	});
	assert(!log.canFind("UI_SPLASH repaint"), "The first show does not repaint the splash");
	log = captured(() {
		app.event(UiEvent(UiEventKind.suspend));
		app.event(UiEvent(UiEventKind.show));
	});
	assert(log.canFind("UI_SPLASH repaint reason=show"), "A show after a hide repaints the splash");
	app.event(UiEvent(UiEventKind.tap, 360, 480));
	assert(!app.splashing && app.page == UiPage.reading);
	assert(settles(app, 60), "Background work resumes after a hide during the splash");
	app.shutdown();
}

/// Input-driven polls (a rotation) never paint the reader over the splash.
private void splashKeepsScreen(string root, string docs)
{
	const path = codeDocument(docs, "splash-keeps");
	auto app = new UiController(UiPaths.fromRoot(root, docs), null, path);
	app.splashMillis = 60_000;
	assert(app.start(720, 960) && app.splashing);
	const splash = app.surface.pixels.dup;
	foreach (_; 0 .. 150) {
		app.event(UiEvent(UiEventKind.rotate));
		assert(app.surface.pixels == splash, "The splash stays until it ends");
		Thread.sleep(20.msecs);
	}
	app.event(UiEvent(UiEventKind.tap, 360, 480));
	assert(!app.splashing && app.page == UiPage.reading && settles(app, 60));
	app.shutdown();
}

/// The launch splash: drawn first; any input skips it without acting on
/// the next screen (no press feedback either); the timer ends it after its
/// time; a rotation redraws it; a document opened at launch follows it.
private void launchSplash(string root, string docs)
{
	auto app = new UiController(UiPaths.fromRoot(root, docs));
	assert(app.splashMillis == 0, "Headless controllers start without a splash");
	app.splashMillis = 1500;
	assert(app.start(720, 960));
	assert(app.splashing, "The splash is shown at launch");
	// Icon box: 560 of 1404 short-edge units, top at 22 % of the height.
	const icon = (720 * 560 + 702) / 1404, top = 960 * 22 / 100;
	assert(ink(app, (720 - icon) / 2, top, (720 + icon) / 2, top + icon) > icon * icon / 40,
			"The splash shows the icon");
	// The version line is mid-gray (0x80).
	assert(ink(app, 0, 960 - (150 * 720 + 702) / 1404, 720, 960 - (90 * 720 + 702) / 1404, 200) > 0,
			"The splash shows the version line");
	const splash = app.surface.pixels.dup;
	app.event(UiEvent(UiEventKind.press, 360, 480));
	assert(app.surface.pixels == splash, "No press feedback on the splash");
	app.event(UiEvent(UiEventKind.tap, 360, 480));
	assert(!app.splashing && app.page == UiPage.library && !app.reading.isOpen,
			"A tap ends the splash and does not act on the library");
	assert(app.surface.pixels != splash);
	app.shutdown();

	app = new UiController(UiPaths.fromRoot(root, docs));
	app.splashMillis = 1;
	assert(app.start(720, 960) && app.splashing);
	Thread.sleep(5.msecs);
	app.event(UiEvent(UiEventKind.timer));
	assert(!app.splashing && app.page == UiPage.library, "The timer ends the splash");
	app.shutdown();

	app = new UiController(UiPaths.fromRoot(root, docs));
	app.splashMillis = 1500;
	assert(app.start(720, 960) && app.resize(960, 720) && app.splashing,
			"A rotation keeps the splash");
	assert(app.surface.width == 960 && ink(app, 0, 0, 960, 720) > 0);
	app.event(UiEvent(UiEventKind.back));
	assert(!app.splashing && app.page == UiPage.library, "A key ends the splash");
	app.shutdown();

	const path = buildPath(docs, "edges.md");
	app = new UiController(UiPaths.fromRoot(root, docs), null, path);
	app.splashMillis = 1500;
	assert(app.start(720, 960) && app.splashing);
	app.event(UiEvent(UiEventKind.next));
	assert(!app.splashing && app.page == UiPage.reading && app.reading.path == path,
			"A document opened at launch appears after the splash");
	app.shutdown();
}

/// Page edges turn pages even over a full-width object (a wide table); the
/// object still opens from its center, and a link at the edge still wins.
private void edgeTapsTurnPages(string root, string docs)
{
	const path = buildPath(docs, "edges.md");
	string text = "# Края\n\n[В конец](#end)\n\n| Первая колонка | Вторая колонка | Третья колонка |\n|---|---|---|\n";
	foreach (i; 0 .. 8)
		text ~= format("| строка %d с длинным текстом | значение с длинным текстом | ещё одно длинное значение |\n",
				i);
	foreach (i; 0 .. 80)
		text ~= "\nАбзац текста для нескольких страниц документа.\n";
	text ~= "\n<a id=\"end\"></a>\nКонец.\n";
	write(path, text);
	auto app = new UiController(UiPaths.fromRoot(root, docs), null, path);
	assert(app.start(720, 960));
	scope (exit)
		app.shutdown();
	if (!app.preferences.paged) {
		app.command(UiAction.settings);
		app.command(UiAction.togglePaged);
		app.command(UiAction.apply);
	}
	// From the very first page "previous" has nowhere to go.
	assert(app.reading.session.gotoSection(0, 0));
	app.event(UiEvent(UiEventKind.show));
	const view = readerRect(app.surface.width, app.surface.height);
	ViewObject table;
	foreach (ref const item; app.reading.session.visibleObjects)
		if (item.kind == ViewObjectKind.table) {
			table = item;
			break;
		}
	assert(table.node, "The wide table must be a visible object");
	const y = cast(int)(table.box.visibleTop + table.box.visibleHeight / 2);
	const left = table.box.x + 8, right = table.box.x + cast(int) table.box.width - 8;
	// Both edge points lie on the table and inside the page-turn edges.
	assert(left < view.w / 6 && right > view.w - view.w / 6, format("table %s..%s", left, right));
	assert(app.reading.session.objectAt(left, y).kind == ViewObjectKind.table);
	assert(app.reading.session.objectAt(right, y).kind == ViewObjectKind.table);
	const start = app.reading.session.position;
	app.event(UiEvent(UiEventKind.tap, view.x + left, view.y + y));
	assert(app.page == UiPage.reading, "A left-edge tap over a table must not open it");
	assert(app.reading.session.position == start,
			format("start %s after previous %s", start, app.reading.session.position));
	app.event(UiEvent(UiEventKind.tap, view.x + right, view.y + y));
	assert(app.page == UiPage.reading, "A right-edge tap over a table must not open it");
	assert(app.reading.session.position.offset > start.offset, "The right edge turns the page");
	app.command(UiAction.previous);
	assert(app.reading.session.position == start);
	app.event(UiEvent(UiEventKind.tap,
			view.x + cast(int)(table.box.x + table.box.width / 2), view.y + y));
	assert(app.page == UiPage.table, "The table still opens from its center");
	app.command(UiAction.back);
	assert(app.page == UiPage.reading);
	// A link starting at the left margin keeps priority over the edge.
	const link = linkFor(app, "#end");
	const linkX = link.box.x + 4, linkY = cast(int)(link.box.visibleTop + link.box.visibleHeight / 2);
	assert(linkX < view.w / 6, "The link must start in the left edge");
	assert(app.reading.session.linkAt(linkX, linkY).href == "#end");
	app.event(UiEvent(UiEventKind.tap, view.x + linkX, view.y + linkY));
	assert(app.page == UiPage.reading);
	assert(app.reading.session.position.offset > start.offset, "The edge link is followed");
}

/// A study-guide document: a table of contents of named raw HTML anchors
/// that close their sections, `kbd`, and answers in `details` blocks.
private void studyGuide(string root, string docs)
{
	const path = buildPath(docs, "textbook.md");
	string text = "# Учебник\n\n## Содержание\n\n- [Урок 1](#l01)\n- [Урок 2](#l02)\n\n" ~ "<a id=\"l01\"></a>\n## Урок 1. Зачем\n\nНажмите <kbd>Ctrl+X</kbd>, см. сноску[^s].\n\n" ~ "> [!TIP]\n> Совет урока.\n\n**1. Вопрос?**\n\n" ~ "<details>\n<summary>Ответ</summary>\n\n**Правильный ответ: б)** уникальныйответ\n\n";
	foreach (i; 0 .. 6)
		text ~= "Пояснение к ответу, строка для высоты блока.\n\n";
	text ~= "</details>\n\n<a id=\"l02\"></a>\n## Урок 2. Дальше\n\nТекст урока два.\n\n" ~ "<details>\n<summary>Ответ</summary>\n\nскрытыйтекстдва\n\n</details>\n\n[^s]: Сноска урока.\n";
	write(path, text);
	auto app = new UiController(UiPaths.fromRoot(root, docs));
	assert(app.start(720, 960));
	scope (exit)
		app.shutdown();
	if (!app.preferences.paged) {
		app.command(UiAction.settings);
		app.command(UiAction.togglePaged);
		app.command(UiAction.apply);
	}
	assert(app.preferences.paged);
	assert(app.openFile(path));
	app.event(UiEvent(UiEventKind.show));
	auto session = app.reading.session;
	// The table of contents: each anchor closes its section, so the link
	// reaches the start of the following lesson.
	assert(session.gotoSection(1));
	app.event(UiEvent(UiEventKind.show));
	tap(app, "#l01");
	assert(session.position.section == 2, "TOC anchor did not reach lesson 1");
	// A footnote number leads to the list after the document; its back
	// link returns to the reference.
	assert(session.model.anchorSections.length == 4);
	tap(app, "#fn-1");
	assert(session.position.section == 3, "Footnote reference did not reach the footnote list");
	tap(app, "#fnref-1");
	assert(session.position.section == 2, "Footnote back link did not return to the reference");
	ViewLink summary;
	foreach (ref const link; session.visibleLinks)
		if (link.toggle) {
			summary = link;
			break;
		}
	assert(summary.node, "Answer label is not a visible tap target");
	const closed = session.contentHeight;
	tap(app, summary);
	const open = session.contentHeight;
	assert(open > closed, "Tapping the answer label did not open it");
	ViewLink again;
	foreach (ref const link; session.visibleLinks)
		if (link.toggle) {
			again = link;
			break;
		}
	assert(again.node == summary.node && again.box.visibleTop == summary.box.visibleTop,
			"The label must stay where it was tapped");
	tap(app, again);
	assert(session.contentHeight == closed, "Tapping the label again did not close it");
	// Search reaches text inside a closed answer and reveals it.
	auto hits = new SearchResults;
	assert(session.search("скрытыйтекстдва", hits) && hits.hits.length == 1);
	assert(session.jump(hits.hits[0]) && session.position.section == 3
			&& session.metrics.targetAnchorFound,
			"Search hit inside closed details was not revealed");
	assert(session.gotoSection(1));
	app.event(UiEvent(UiEventKind.show));
	tap(app, "#l02");
	assert(session.position.section == 3, "TOC anchor did not reach lesson 2");
	// Continuous mode: the same label toggles in its own section.
	app.command(UiAction.settings);
	app.command(UiAction.togglePaged);
	app.command(UiAction.apply);
	assert(!app.preferences.paged && session.gotoSection(2));
	app.event(UiEvent(UiEventKind.show));
	ViewLink continuous;
	foreach (ref const link; session.visibleLinks)
		if (link.toggle && link.section == 2) {
			continuous = link;
			break;
		}
	assert(continuous.node, "Continuous answer label missing");
	assert(session.toggleDetails(continuous), "Continuous toggle failed");
}

int main(string[] args)
{
	assert(args.length == 3);
	const docs = args[2];
	const folder = buildPath(docs, "local");
	mkdirRecurse(folder);
	const source = buildPath(folder, "source.md");
	const target = buildPath(folder, "Другой документ.MARKDOWN");
	const outside = buildPath(docs, "outside.md");
	const symlinkPath = buildPath(folder, "alias.md");
	write(outside, "# Outside\n");
	string targetText = "# Welcome\n\n";
	foreach (_; 0 .. 36)
		targetText ~= "Text before destination.\n\n";
	targetText ~= "## Destination\n\n[Return](source.md#start)\n\n[Missing](#absent)\n";
	write(target, targetText);
	symlink(outside, symlinkPath);

	// Separate pages and a link which really wraps; ordinary trailing
	// text must remain outside of the link's hit box.
	const wrap = "a long visible link with many words repeated over several lines "
		~ "and more words and some more words and more repeated words to wrap";
	const targetUrl = "%D0%94%D1%80%D1%83%D0%B3%D0%BE%D0%B9%20%D0%B4%D0%BE%D0%BA%D1%83%D0%BC%D0%B5%D0%BD%D1%82.MARKDOWN#destination";
	write(source, "# Start\n\n[" ~ wrap ~ "](#target) ordinary end\n\n"
			~ "## Links\n\n[External](https://example.invalid)\n\n" ~ "[Outside](../outside.md)\n\n[Alias](alias.md)\n\n"
			~ "[Wrong fragment](Другой%20документ.MARKDOWN#absent)\n\n"
			~ "[Open target](" ~ targetUrl ~ ")\n\n"
			~ "## Target\n\nThis is the desired heading.\n\n");
	auto app = new UiController(UiPaths.fromRoot(args[1], docs));
	assert(app.start(720, 960));
	scope (exit)
		app.shutdown();
	assert(app.openFile(source));
	app.event(UiEvent(UiEventKind.show));
	assert(app.reading.session.position.section == 0);
	size_t runs;
	int previousY = -1;
	foreach (ref const link; app.reading.session.visibleLinks)
		if (link.href == "#target") {
			++runs;
			assert(cast(int) link.box.visibleTop > previousY);
			previousY = cast(int) link.box.visibleTop;
			assert(app.reading.session.linkAt(link.box.x, previousY).href == "#target");
			assert(app.reading.session.linkAt(link.box.x + cast(int) link.box.width,
					previousY).href != "#target");
		}
	assert(runs >= 2, "Link should cover several wrapped hit regions");
	tap(app, "#target");
	assert(app.reading.session.position.section == 2,
			"Same-document link did not reach real heading");

	// Continuous composition must qualify links from the following
	// section and offset their screen coordinates, not use its local y.
	app.command(UiAction.settings);
	if (app.preferences.paged)
		app.command(UiAction.togglePaged);
	app.command(UiAction.apply);
	assert(!app.preferences.paged);
	assert(app.reading.session.gotoSection(0));
	app.event(UiEvent(UiEventKind.show));
	bool found;
	foreach (ref const link; app.reading.session.visibleLinks)
		if (link.section == 1 && !link.href.length) {
			found = true;
			assert(link.box.visibleTop >= app.reading.session.contentHeight);
		}
	assert(found, "Next section link missing from continuous viewport");

	// Explicit section one has all destinations in reach. Invalid links
	// retain the real preceding document, frame and reading position.
	assert(app.reading.session.gotoSection(1));
	app.event(UiEvent(UiEventKind.show));
	// Unsafe links already have their href removed by Markdown serialization.
	// Their real hit regions are still inert instead of being page taps.
	ViewLink[] blocked;
	foreach (ref const link; app.reading.session.visibleLinks)
		if (!link.href.length)
			blocked ~= link;
	assert(blocked.length == 2);
	foreach (link; blocked)
		rejected(app, link);
	rejected(app, "alias.md");
	rejected(app, "Другой%20документ.MARKDOWN#absent");
	tap(app, targetUrl);
	assert(app.reading.path == target && app.reading.session.atDocumentEnd,
			"Cross-document fragment did not move beyond the long initial section");
	// In continuous mode a short terminal heading may remain with an
	// earlier top position. Its visible link still belongs to section 1.
	assert(linkFor(app, "source.md#start").section == 1);
	rejected(app, "#absent");
	tap(app, "source.md#start");
	assert(app.reading.path == source && app.reading.session.position.section == 0);

	auto catalog = new FileCatalog(docs);
	assert(resolveLink(catalog, source, "//other/f.md").kind == LinkTargetKind.blocked);
	assert(resolveLink(catalog, source, "file:///etc/test.md").kind == LinkTargetKind.blocked);
	assert(resolveLink(catalog, source, "%2e%2e/outside.md").kind == LinkTargetKind.blocked);
	assert(resolveLink(catalog, source, "../outside.md").kind == LinkTargetKind.blocked);
	assert(resolveLink(catalog, source, "a%2f.md").kind == LinkTargetKind.blocked);
	assert(resolveLink(catalog, source, "alias.md").kind == LinkTargetKind.blocked);
	assert(resolveLink(catalog, source, "Другой%20документ.MARKDOWN").path == target);
	const rawFragment = resolveLink(catalog, source,
			"Другой%20документ.MARKDOWN#absent");
	assert(rawFragment.kind == LinkTargetKind.document
			&& rawFragment.path == target && rawFragment.fragment == "#absent");
	// The .app entry point forwards one absolute filename selected by
	// PocketBook's own library. Exercise the controller initialization
	// with that same path, independent of DReader's file-picker navigation.
	app.shutdown();
	app = new UiController(UiPaths.fromRoot(args[1], docs), null, target);
	assert(app.start(720, 960));
	assert(app.page == UiPage.reading && app.reading.path == target);
	app.shutdown();
	studyGuide(args[1], docs);
	edgeTapsTurnPages(args[1], docs);
	launchSplash(args[1], docs);
	splashShow(args[1], docs);
	splashKeepsScreen(args[1], docs);
	writeln("UI_LINKS_TEST PASS wrapped=1 continuous=1 anchors=1 local_documents=1 invalid_preserves=1 offline=1 direct_open=1 study_guide=1 footnotes=1 edges=1 splash=1");
	return 0;
}
