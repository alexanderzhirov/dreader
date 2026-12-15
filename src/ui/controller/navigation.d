/// Page transitions, list rows and paging of the DReader foreground.
module ui.controller.navigation;

package(ui.controller):

mixin template PageNavigation() {
	import ui.contract;
	import ui.library.catalog : FileEntry;
	import ui.library.state : Recent, Bookmark;
	import ui.views.lists : listCapacity;
	import ui.widgets.geometry : readerRect;
	import ui.navigation.items;
	import ui.navigation.links : LinkTargetKind, resolveLink;
	import ui.settings.cache_control : clearCache;
	import dreader.session : ViewObjectKind;
	import std.path : baseName;
	import std.format : format;
	import std.math : abs;
	import std.string : fromStringz;
	import ui.log : logLine;

	private void updateRows()
	{
		rows = null;
		switch (current) {
		case UiPage.library:
			rows = allDocuments ? indexedItems(indexedFiles,
					library.recent, files.rootPath) : recentItems(library.recent);
			break;
		case UiPage.files:
			listedFiles = files.entries;
			rows = fileItems(listedFiles);
			if (files.directory != files.rootPath)
				rows = UiItem("На уровень выше", "",
						UiAction.selectItem, size_t.max, false, true) ~ rows;
			if (files.truncated)
				message = "Показаны не все записи";
			break;
		case UiPage.outline:
			rows = outlineItems(reader.session);
			break;
		case UiPage.search:
			rows = searchItems(reader.session, results);
			break;
		case UiPage.bookmarks:
			listedMarks = reader.isOpen ? library.bookmarks(reader.path) : null;
			rows = bookmarkItems(listedMarks);
			break;
		default:
			break;
		}
	}

	private void go(UiPage page)
	{
		current = page;
		offset = 0;
		clearArmed = false;
		updateRows();
	}

	private void toggleLibrary()
	{
		if (current != UiPage.library)
			return;
		allDocuments = !allDocuments;
		if (allDocuments && !indexing) {
			indexedFiles = null;
			indexIncomplete = false;
			if (!documentIndex.start(files.rootPath)) {
				indexIncomplete = true;
				message = "Не удалось начать поиск документов";
			}
		}
		go(UiPage.library);
	}

	private void select(size_t index)
	{
		switch (current) {
		case UiPage.library:
			if (allDocuments) {
				if (index < indexedFiles.length)
					openFile(indexedFiles[index].path);
			} else if (index < library.recent.length)
				openFile(library.recent[index].path);
			break;
		case UiPage.files:
			if (index == size_t.max) {
				files.up();
				go(UiPage.files);
				break;
			}
			if (index < listedFiles.length) {
				auto entry = listedFiles[index];
				if (entry.directory) {
					if (files.enter(entry.path))
						go(UiPage.files);
					else
						message = "Папка недоступна";
				} else
					openFile(entry.path);
			}
			break;
		case UiPage.outline:
			if (reader.isOpen) {
				bool ok = reader.session.model.headingCount
					? reader.session.gotoHeading(index) : reader.session.gotoSection(index);
				if (ok)
					go(UiPage.reading);
				else
					readingError();
			}
			break;
		case UiPage.search:
			if (index < results.count) {
				if (reader.session.jump(results.hits[index]))
					go(UiPage.reading);
				else
					readingError();
			}
			break;
		case UiPage.bookmarks:
			if (index < listedMarks.length) {
				auto mark = listedMarks[index];
				if (mark.contentHash != reader.session.model.contentHash) {
					message = "Документ изменён";
					break;
				}
				if (reader.session.gotoSection(mark.section, mark.offset))
					go(UiPage.reading);
				else
					readingError();
			}
			break;
		default:
			break;
		}
	}

	private void listMove(int direction)
	{
		const count = listCapacity(current, width, height);
		offset = direction < 0 ? (offset >= count ? offset - count : 0) : (
				offset + count < rows.length ? offset + count : offset);
	}

	private void pageStep(int direction)
	{
		if (current == UiPage.reading) {
			if (!reader.step(direction))
				readingError();
		} else if (current == UiPage.code) {
			media.command(direction > 0 ? UiAction.panDown : UiAction.panUp);
		} else if (current == UiPage.diagram || current == UiPage.table) {
			media.command(direction > 0 ? UiAction.panDown : UiAction.panUp);
		} else if (current != UiPage.menu && current != UiPage.settings
				&& current != UiPage.appearance)
			listMove(direction);
	}

	private void back()
	{
		switch (current) {
		case UiPage.library:
			exit();
			break;
		case UiPage.files:
			if (files.directory != files.rootPath && files.up())
				go(UiPage.files);
			else
				go(UiPage.library);
			break;
		case UiPage.reading:
			save();
			go(UiPage.library);
			break;
		case UiPage.settings:
		case UiPage.appearance:
			go(settingsReturn);
			break;
		case UiPage.diagram:
		case UiPage.table:
		case UiPage.code:
			if (media.sourceMode && media.object.kind != ViewObjectKind.code) {
				media.sourceMode = false;
				media.fit();
				go(media.page);
			} else {
				media.close();
				go(UiPage.reading);
			}
			break;
		default:
			go(reader.isOpen ? UiPage.reading : UiPage.library);
			break;
		}
	}

	private void showSettings(UiPage target)
	{
		if (current == target)
			return;
		settingsReturn = current == UiPage.menu ? UiPage.reading : current;
		draft = prefs;
		go(target);
	}
}
