/// Native D foreground application. Commands operate on immutable view rows,
/// and background polling never waits for JavaScript execution.
module ui.controller.app;

import ui.contract;
import ui.paths : UiPaths;
import ui.library.catalog : FileCatalog, FileEntry;
import ui.library.index : DocumentIndex, IndexResult;
import ui.library.state : LibraryState, Recent, Bookmark;
import ui.settings.preferences : Preferences, PreferencesStore;
import ui.settings.edit : editPreferences;
import ui.settings.cache_control : clearCache;
import ui.navigation.items;
import ui.navigation.links : LinkTargetKind, resolveLink;
import ui.reading.session : ReadingSession;
import ui.reading.media : InspectedObject;
import ui.views.renderer : UiRenderer;
import ui.views.lists : listCapacity;
import ui.screenshot : saveScreenshot;
import ui.widgets.geometry : readerRect;
import ui.platform.device : PocketBookDisplay, UiEvent, UiEventKind;
import dreader.session : NativeSessionTick, SearchResults, ViewObjectKind;
import pbengine.surface : GraySurface;
import std.path : buildPath, baseName;
import std.format : format;
import std.algorithm.comparison : min, max;
import std.math : abs;
import std.string : fromStringz;
import core.time : MonoTime, msecs;
import ui.views.splash : splashVersionLine;
import core.memory : GC;
import ui.log : logLine, flushLogs;
import ui.controller.navigation : PageNavigation;
import ui.controller.document_actions : DocumentActions;
import ui.controller.presentation : Presentation;
import ui.controller.input : InputHandling;

final class UiController {
	private UiPaths paths;
	private FileCatalog files;
	private DocumentIndex documentIndex;
	private FileEntry[] indexedFiles;
	private bool allDocuments, indexIncomplete;
	private LibraryState library;
	private PreferencesStore settings;
	private Preferences prefs, draft;
	private ReadingSession reader;
	private InspectedObject media;
	private UiRenderer painter;
	private PocketBookDisplay display;
	private UiPage current = UiPage.library;
	private UiPage lastPresentedPage;
	private bool presented;
	private UiPage settingsReturn = UiPage.library;
	private string message, query, notice;
	private FileEntry[] listedFiles;
	private Bookmark[] listedMarks;
	private SearchResults results;
	private UiItem[] rows;
	private size_t offset;
	private uint width, height;
	private bool started, exiting, clearArmed;
	private string openingFile;
	private bool splashActive, splashOnScreen;
	private MonoTime splashShownAt, noticeShownAt;

	this(UiPaths paths, PocketBookDisplay display = null, string file = null)
	{
		this.paths = paths;
		this.display = display;
		openingFile = file;
		// The device shows the launch splash; headless harnesses opt in.
		splashMillis = display is null ? 0 : 1500;
		reader = new ReadingSession(paths);
		documentIndex = new DocumentIndex;
		media = new InspectedObject;
		painter = new UiRenderer;
		results = new SearchResults;
	}

	/// Launch splash duration; 0 disables it.
	uint splashMillis;
	/// How long a notice (a saved screenshot) stays under the top panel.
	uint noticeMillis = 3000;

	/// Background work, indexing or a notice waiting to leave needs ticks.
	@property bool timerNeeded()
	{
		return busy || indexing || notice.length;
	}

	/// The launch splash is on screen (input or its timer ends it).
	@property bool splashing() const
	{
		return splashActive;
	}

	@property UiPage page() const
	{
		return current;
	}

	@property bool busy()
	{
		return reader.isOpen && reader.session.busy;
	}

	@property bool indexing() const
	{
		return documentIndex.running;
	}

	@property const(GraySurface)* surface() const
	{
		return painter.surface;
	}

	@property ReadingSession reading()
	{
		return reader;
	}

	@property Preferences preferences() const
	{
		return prefs;
	}

	@property string errorMessage() const
	{
		return message;
	}

	@property string noticeText() const
	{
		return notice;
	}
	/// The object open in the diagram/table/code view (tests, diagnostics).
	@property const(InspectedObject) inspection() const
	{
		return media;
	}

	UiHit hit(int x, int y) const
	{
		return painter.hit(x, y);
	}

	bool start(uint w, uint h)
	{
		if (started)
			return true;
		if (!paths.prepare())
			return false;
		width = w;
		height = h;
		if (!painter.open(paths.regular, paths.mono, w, h))
			return false;
		// The splash is on screen while the rest of the startup runs.
		if (splashMillis)
			showSplash();
		files = new FileCatalog(paths.documents);
		if (!files.ready)
			return false;
		if (paths.documents == "/mnt")
			files.enter("/mnt/ext1");
		library = new LibraryState(buildPath(paths.state, "library.json"));
		settings = new PreferencesStore(buildPath(paths.state, "preferences.json"));
		if (!library.load())
			message = "Не удалось загрузить историю";
		if (!settings.load(prefs))
			message = "Настройки восстановлены по умолчанию";
		draft = prefs;
		reader.adopt(prefs);
		started = true;
		logLine!"UI_START width=%s height=%s workers=%s"(width, height, prefs.parallelTasks);
		go(UiPage.library);
		if (openingFile.length)
			openFile(openingFile);
		if (!splashActive)
			redraw(true);
		else if (display !is null)
			display.setPolling(true); // the timer ends the splash
		return true;
	}

	private void showSplash()
	{
		if (!presentSplash())
			return; // a splash that cannot be drawn never blocks the launch
		splashActive = splashOnScreen = true;
		splashShownAt = MonoTime.currTime;
		logLine!"UI_SPLASH shown width=%s height=%s"(width, height);
	}

	private bool presentSplash()
	{
		if (!painter.renderSplash(splashVersionLine))
			return false;
		if (display !is null)
			display.present(painter.surface, true, prefs.refreshEvery);
		return true;
	}

	private void repaintSplash(string reason)
	{
		if (presentSplash())
			logLine!"UI_SPLASH repaint reason=%s"(reason);
	}

	private bool splashExpired() const
	{
		return MonoTime.currTime - splashShownAt >= splashMillis.msecs;
	}

	private void finishSplash(string reason)
	{
		if (!splashActive)
			return;
		splashActive = false;
		if (display !is null)
			display.discardHeldInput(); // held input never acts on the next screen
		logLine!"UI_SPLASH end reason=%s elapsed_ms=%s"(reason,
				(MonoTime.currTime - splashShownAt).total!"msecs");
		redraw(true);
	}

	bool capture(string filename)
	{
		import std.string : toStringz;

		return painter.surface !is null && painter.surface.writePng(filename.toStringz);
	}

	/// Action dispatch also forms a deterministic host-test API.
	void command(UiAction action, size_t index = 0, int x = 0, int y = 0)
	{
		if (!started || exiting || action == UiAction.none)
			return;
		painter.releasePress();
		logLine!"UI_COMMAND page=%s action=%s index=%s"(cast(uint) current, cast(uint) action,
				index);
		if (action != UiAction.clearCache) {
			message = null;
			clearArmed = false;
		}
		notice = null;
		if (action == UiAction.screenshot) {
			takeScreenshot();
			redraw();
			return;
		}
		if ((current == UiPage.appearance || current == UiPage.settings)
				&& editPreferences(draft, action)) {
			redraw();
			return;
		}
		if ((current == UiPage.diagram || current == UiPage.table
				|| current == UiPage.code) && media.command(action, index)) {
			redraw();
			return;
		}
		switch (action) {
		case UiAction.back:
			back();
			break;
		case UiAction.library:
			save();
			go(UiPage.library);
			break;
		case UiAction.libraryToggle:
			toggleLibrary();
			break;
		case UiAction.files:
			go(UiPage.files);
			break;
		case UiAction.menu:
			go(reader.isOpen ? UiPage.menu : UiPage.library);
			break;
		case UiAction.settings:
			showSettings(UiPage.settings);
			break;
		case UiAction.appearance:
			showSettings(UiPage.appearance);
			break;
		case UiAction.outline:
			if (reader.isOpen)
				go(UiPage.outline);
			break;
		case UiAction.search:
			if (reader.isOpen)
				go(UiPage.search);
			break;
		case UiAction.bookmarks:
			if (reader.isOpen)
				go(UiPage.bookmarks);
			break;
		case UiAction.addBookmark:
			addMark();
			break;
		case UiAction.removeBookmark:
			if (reader.isOpen
					&& library.removeBookmark(reader.path, index)) {
				if (!library.save())
					message = "Не удалось сохранить закладки";
				go(UiPage.bookmarks);
			}
			break;
		case UiAction.selectItem:
			select(index);
			break;
		case UiAction.leaveApp:
			exit();
			break;
		case UiAction.previous:
			pageStep(-1);
			break;
		case UiAction.next:
			pageStep(1);
			break;
		case UiAction.listPrevious:
			listMove(-1);
			break;
		case UiAction.listNext:
			listMove(1);
			break;
		case UiAction.inputText:
			if (display !is null)
				display.requestText("Поиск", query);
			break;
		case UiAction.clearSearch:
			searchText("");
			return;
		case UiAction.apply:
			applySettings();
			break;
		case UiAction.clearCache:
			cleanCache();
			break;
		case UiAction.mediaAt:
			inspect(x, y);
			break;
		case UiAction.rotate:
			if (display !is null)
				display.setLandscape(width <= height);
			else
				resize(height, width);
			break;
		case UiAction.source:
			if (media.showSource())
				go(UiPage.code);
			else
				message = "Исходный текст недоступен";
			break;
		default:
			break;
		}
		redraw();
	}

	/// Saves exactly what is on screen (press feedback already released).
	private void takeScreenshot()
	{
		const began = MonoTime.currTime;
		const path = saveScreenshot(painter.surface, paths.screens);
		logLine!"UI_SCREENSHOT page=%s path=%s ms=%s ok=%s"(cast(uint) current, path,
				(MonoTime.currTime - began).total!"msecs", cast(uint)(path !is null));
		notice = path is null ? "Не удалось сохранить скриншот"
			: "Скриншот сохранён: screens/" ~ baseName(path);
		noticeShownAt = MonoTime.currTime;
	}

	private bool noticeExpired() const
	{
		return MonoTime.currTime - noticeShownAt >= noticeMillis.msecs;
	}

	bool resize(uint w, uint h)
	{
		if (w == width && h == height)
			return true;
		if (reader.isOpen && !reader.reconfigure(w, h, prefs))
			return false;
		if (!painter.resize(w, h)) {
			// The UI surface keeps the old size: lay the document out for it.
			if (reader.isOpen)
				reader.reconfigure(width, height, prefs);
			return false;
		}
		width = w;
		height = h;
		if (splashActive)
			repaintSplash("rotate");
		else
			redraw(true);
		return true;
	}

	void poll()
	{
		// A notice leaves on the first tick after its time is up.
		if (notice.length && noticeExpired) {
			notice = null;
			redraw();
		}
		IndexResult index;
		if (documentIndex.take(index)) {
			indexedFiles = index.files;
			indexIncomplete = index.incomplete;
			logLine!"UI_LIBRARY_INDEX documents=%s visited=%s incomplete=%s"(indexedFiles.length,
					index.visited, cast(uint) indexIncomplete);
			if (current == UiPage.library && allDocuments) {
				offset = 0;
				updateRows();
				redraw();
			} else if (display !is null)
				display.setPolling(timerNeeded);
		}
		if (!reader.isOpen)
			return;
		const before = reader.session.busy;
		const event = reader.session.tick();
		if (event == NativeSessionTick.error || event == NativeSessionTick.jobFailed) {
			message = event == NativeSessionTick.jobFailed
				? "Не удалось подготовить объект"
				: reader.session.error.fromStringz.idup;
			redraw();
		} else if (event == NativeSessionTick.repainted || before != reader.session.busy) {
			if (media.valid && (current == UiPage.diagram
					|| current == UiPage.table || current == UiPage.code))
				media.refresh(reader.session);
			redraw();
		}
	}

	void exit()
	{
		shutdown();
		if (display !is null)
			display.requestExit();
	}

	void shutdown()
	{
		if (!started || exiting)
			return;
		exiting = true;
		documentIndex.stop();
		closeDocument();
		painter.close();
		started = false;
		logLine!"UI_END status=closed"();
		flushLogs();
	}

	mixin PageNavigation;
	mixin DocumentActions;
	mixin Presentation;
	mixin InputHandling;
}
