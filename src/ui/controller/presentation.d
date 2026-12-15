/// Builds immutable view snapshots and presents rendered frames to the
/// display: full/fast waveforms and momentary press feedback.
module ui.controller.presentation;

package(ui.controller):

mixin template Presentation() {
	import ui.contract;
	import ui.library.catalog : FileEntry;
	import ui.library.state : Recent, Bookmark;
	import ui.views.lists : listCapacity;
	import ui.widgets.geometry : readerRect, ScreenGeometry;
	import ui.views.media : mediaViewport;
	import ui.navigation.items;
	import ui.navigation.links : LinkTargetKind, resolveLink;
	import ui.settings.cache_control : clearCache;
	import dreader.session : ViewObjectKind;
	import std.path : baseName;
	import std.format : format;
	import std.math : abs;
	import std.string : fromStringz;
	import ui.log : logLine;
	import core.time : MonoTime;
	import core.memory : GC;

	private UiView snapshot()
	{
		UiView view;
		view.page = current;
		view.message = message;
		view.items = rows;
		view.listOffset = offset;
		const p = (current == UiPage.settings || current == UiPage.appearance) ? draft : prefs;
		view.fontSize = p.fontSize;
		view.margin = p.margin;
		view.lineHeight = p.lineHeight;
		view.codeContrast = p.codeContrast;
		view.autoSave = p.autoSave;
		view.paged = p.paged;
		view.refreshEvery = p.refreshEvery;
		view.parallelTasks = p.parallelTasks;
		view.warmMermaid = p.warmMermaid;
		view.cacheMiB = p.cacheMiB;
		view.landscape = width > height;
		if (reader.isOpen) {
			auto r = reader.session;
			view.title = baseName(reader.path);
			view.subtitle = format("Раздел %d из %d",
					r.position.section + 1, r.model.sectionCount);
			view.progress = reader.progress;
			view.busy = r.busy;
			view.readerSurface = r.surface;
			foreach (mark; library.bookmarks(reader.path))
				if (mark.contentHash == r.model.contentHash
						&& mark.section == r.position.section
						&& abs(mark.offset - r.position.offset) < 1) {
					view.bookmarked = true;
					break;
				}
		}
		if (current == UiPage.library) {
			view.allDocuments = allDocuments;
			if (allDocuments)
				view.status = indexing
					? "Поиск Markdown-документов…" : format("Документов: %d%s",
							indexedFiles.length, indexIncomplete ? " (не все)" : "");
			else
				view.status = "Недавние документы";
		}
		if (current == UiPage.files)
			view.subtitle = files.directory;
		if (current == UiPage.search) {
			view.query = query;
			view.status = format("Найдено: %d%s", results.count,
					results.truncated ? " (ограничено)" : "");
		}
		if (current == UiPage.bookmarks)
			view.status = format("Закладок: %d", listedMarks.length);
		if (current == UiPage.diagram || current == UiPage.table || current == UiPage.code) {
			// Lays out (and for a vector diagram paints) the visible window
			// for the exact object viewport of this screen size.
			media.prepare(reader.isOpen ? reader.session : null,
					mediaViewport(ScreenGeometry(width, height)));
			media.fill(view);
		}
		// Shown again after a hide, an expired notice must not flash.
		view.notice = noticeExpired ? null : notice;
		return view;
	}

	private void redraw(bool full = false)
	{
		if (!started || exiting)
			return;
		const startedAt = MonoTime.currTime;
		auto v = snapshot();
		if (!painter.render(v))
			throw new Exception("Cannot render DReader screen");
		const renderedAt = MonoTime.currTime;
		if (display !is null) {
			// A screen replacement always requests a clean waveform.
			// Same-page updates may use the faster firmware waveform.
			const transition = !presented || lastPresentedPage != current;
			display.present(painter.surface, full || transition, prefs.refreshEvery);
			lastPresentedPage = current;
			presented = true;
			display.setPolling(timerNeeded);
		}
		const end = MonoTime.currTime;
		const gc = GC.stats();
		logLine!"UI_FRAME page=%s size=%sx%s render_us=%s present_us=%s busy=%s gc_used=%s"(
				cast(uint) current, width, height,
				(renderedAt - startedAt).total!"usecs", (end - renderedAt)
					.total!"usecs", cast(uint) busy, gc.usedSize);
	}
	/// Momentary touch feedback changes only the existing UI surface.
	/// No document reflow and no forced full waveform for a pressed button.
	private void presentPress(bool down)
	{
		if (!started || exiting)
			return;
		const began = MonoTime.currTime;
		if (display !is null)
			display.present(painter.surface, false, 0, true);
		logLine!"UI_PRESS page=%s state=%s present_us=%s"(cast(uint) current,
				down ? "down" : "up", (MonoTime.currTime - began).total!"usecs");
	}
}
