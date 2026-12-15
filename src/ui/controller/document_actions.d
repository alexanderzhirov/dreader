/// Actions on the open document and its library state: open, save,
/// bookmarks, search, links, object inspection and settings application.
module ui.controller.document_actions;

package(ui.controller):

mixin template DocumentActions() {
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

	private string sectionTitle()
	{
		if (!reader.isOpen)
			return "";
		const(char)[] s = reader.session.model.sections[reader.session.position.section].titleText;
		if (s.length && s[$ - 1] == '\0')
			s = s[0 .. $ - 1];
		return s.length ? s.idup : "Без названия";
	}

	private void updateRecents()
	{
		if (!reader.isOpen)
			return;
		library.remember(Recent(reader.path, baseName(reader.path),
				cast(int) reader.session.position.section, reader.progress));
		if (!library.save())
			message = "Не удалось сохранить историю";
	}

	private void save()
	{
		if (!reader.isOpen)
			return;
		const saved = reader.save();
		updateRecents();
		if (!saved)
			message = reader.error;
	}

	private void readingError()
	{
		message = reader.session.error.fromStringz.idup;
		if (!message.length)
			message = reader.error;
	}

	private void closeDocument()
	{
		if (reader.isOpen) {
			save();
			reader.close();
		}
		media.close();
		results.clear();
		query = null;
	}

	bool openFile(string path)
	{
		auto resolved = files.resolveFile(path);
		if (!resolved.length) {
			message = "Файл недоступен";
			return false;
		}
		closeDocument();
		if (!reader.open(resolved, width, height, prefs)) {
			message = reader.error;
			go(UiPage.files);
			return false;
		}
		message = null;
		updateRecents();
		go(UiPage.reading);
		return true;
	}

	void searchText(string value)
	{
		query = value;
		results.clear();
		message = null;
		if (value.length && reader.isOpen && !reader.session.search(value, results, 256))
			readingError();
		go(UiPage.search);
		redraw();
	}

	private void addMark()
	{
		if (!reader.isOpen)
			return;
		auto r = reader.session;
		const position = r.position;
		if (library.addBookmark(Bookmark(reader.path, sectionTitle(),
				position.section, position.offset, r.model.contentHash)) && library.save())
			message = "Закладка добавлена";
		else
			message = "Не удалось сохранить закладку";
		go(UiPage.reading);
	}

	private bool followLink(int x, int y)
	{
		const rect = readerRect(width, height);
		if (!rect.contains(x, y))
			return false;
		const link = reader.session.linkAt(x - rect.x, y - rect.y);
		if (!link.node)
			return false;
		if (link.toggle) {
			// A details summary ("Ответ"): open or close the block in place.
			const ok = reader.session.toggleDetails(link);
			if (ok)
				message = null;
			else
				readingError();
			logLine!"UI_DETAILS ok=%s"(cast(uint) ok);
			return true;
		}
		auto target = resolveLink(files, reader.path, link.href);
		bool ok;
		final switch (target.kind) {
		case LinkTargetKind.blocked:
			message = "Ссылка недоступна: только локальные Markdown";
			break;
		case LinkTargetKind.fragment:
			ok = reader.session.gotoFragment(target.fragment);
			if (!ok)
				readingError();
			break;
		case LinkTargetKind.document:
			if (target.path == reader.path) {
				ok = target.fragment.length
					? reader.session.gotoFragment(target.fragment) : reader.session.gotoSection(0);
				if (!ok)
					readingError();
			} else {
				save();
				ok = reader.openLinked(target.path, target.fragment, width, height, prefs);
				if (ok) {
					media.close();
					results.clear();
					query = null;
				} else
					message = reader.error;
			}
			break;
		}
		if (ok) {
			message = null;
			updateRecents();
			go(UiPage.reading);
		}
		logLine!"UI_LINK kind=%s ok=%s"(cast(uint) target.kind, cast(uint) ok);
		return true; // recognized but blocked links must not trigger paging
	}

	private void inspect(int x, int y, bool longTap = false)
	{
		if (!reader.isOpen)
			return;
		auto rect = readerRect(width, height);
		if (rect.contains(x, y)) {
			auto object = reader.session.objectAt(x - rect.x, y - rect.y);
			if (object.kind != ViewObjectKind.none) {
				if (media.open(reader.session, object)) {
					go(media.page);
					return;
				}
				if (media.sourceText.length && media.showSource()) {
					go(media.page);
					return;
				}
				message = "Объект ещё недоступен";
				return;
			}
		}
		go(UiPage.menu);
	}

	private void applySettings()
	{
		if (!reader.reconfigure(width, height, draft)) {
			message = reader.error;
			return;
		}
		prefs = draft;
		if (!settings.save(prefs))
			message = "Не удалось сохранить настройки";
		go(settingsReturn);
	}

	private void cleanCache()
	{
		if (!clearArmed) {
			clearArmed = true;
			message = "Нажмите ещё раз для очистки кеша";
			return;
		}
		clearArmed = false;
		const old = reader.path, had = reader.isOpen;
		auto pos = had ? reader.session.position : typeof(reader.session.position).init;
		if (had)
			reader.close();
		size_t removed;
		if (clearCache(paths.cache, removed))
			message = format("Удалено записей: %d", removed);
		else
			message = "Не удалось очистить кеш";
		if (had) {
			if (reader.open(old, width, height, prefs))
				reader.session.gotoSection(pos.section, pos.offset);
			else
				message = reader.error;
		}
	}
}
