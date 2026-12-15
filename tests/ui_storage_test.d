/// Host/ARM tests for the UI's persistent state and bounded local catalog.
import core.sys.posix.stdlib : mkdtemp;
import std.file : mkdir, rmdirRecurse, write, readText, symlink, exists;
import std.path : buildPath;
import std.string : fromStringz;
import std.stdio : writeln;
import ui.library.catalog : FileCatalog;
import ui.library.index : DocumentIndex, IndexResult, IndexLimits, scanDocuments;
import core.thread : Thread;
import core.time : dur, MonoTime;
import std.algorithm.searching : canFind;
import ui.library.state : LibraryState, Recent, Bookmark;
import ui.settings.preferences : Preferences, PreferencesStore;

void main()
{
	char[] pattern = "/tmp/dreader-ui-test-XXXXXX\0".dup;
	auto temp = mkdtemp(pattern.ptr);
	assert(temp !is null);
	auto directory = temp.fromStringz.idup;
	scope (exit)
		rmdirRecurse(directory);

	auto documents = buildPath(directory, "docs");
	auto child = buildPath(documents, "Каталог");
	auto document = buildPath(documents, "Первый.MD");
	auto statePath = buildPath(directory, "library.json");
	auto preferencesPath = buildPath(directory, "preferences.json");
	mkdir(documents);
	mkdir(child);
	write(document, "# Разделы");
	write(buildPath(documents, "b.Markdown"), "# Two");
	write(buildPath(documents, "ignored.txt"), "text");
	write(buildPath(documents, ".hidden.md"), "hidden");
	auto foreign = buildPath(directory, "outside.md");
	write(foreign, "# Outside");
	symlink(foreign, buildPath(documents, "escape.md"));
	symlink(directory, buildPath(documents, "escape-dir"));

	auto catalog = new FileCatalog(documents);
	assert(catalog.ready && catalog.rootPath == documents);
	auto listing = catalog.entries();
	assert(!catalog.truncated && listing.length == 3);
	assert(listing[0].directory && listing[0].path == child);
	assert(!catalog.enter("escape-dir") && !catalog.up());
	assert(catalog.resolveFile("escape.md") is null);
	assert(catalog.resolveFile(foreign) is null);
	assert(catalog.resolveFile("ignored.txt") is null);
	assert(catalog.resolveFile("Первый.MD") == document);
	assert(catalog.enter(child) && catalog.directory == child);
	assert(catalog.up() && catalog.directory == documents);

	// Recursive collection is read-only, bounded, and skips hidden paths
	// and symlinks even when ordinary directory navigation can see them.
	auto nested = buildPath(child, "Вложенный.markdown");
	auto hiddenFolder = buildPath(child, ".hidden");
	write(nested, "# Nested");
	write(buildPath(child, "ignored.png"), "not an image");
	mkdir(hiddenFolder);
	write(buildPath(hiddenFolder, "hidden.md"), "hidden");
	auto indexResult = scanDocuments(documents);
	assert(!indexResult.incomplete && indexResult.files.length == 3);
	assert(indexResult.files.canFind!(e => e.path == nested));
	assert(!indexResult.files.canFind!(e => e.path == foreign));
	auto limited = scanDocuments(documents, IndexLimits(1, 4096, 4096, 32));
	assert(limited.incomplete && limited.visited == 1);
	bool halt()
	{
		return true;
	}

	assert(scanDocuments(documents, IndexLimits.init, &halt).incomplete);
	auto index = new DocumentIndex;
	scope (exit)
		index.stop();
	assert(index.start(documents) && index.running && !index.start(documents));
	IndexResult published;
	const until = MonoTime.currTime + dur!"seconds"(5);
	while (!index.take(published)) {
		assert(MonoTime.currTime < until, "index worker timed out");
		Thread.sleep(dur!"msecs"(5));
	}
	assert(!index.running && !published.incomplete && published.files.length == 3);
	assert(index.start(documents));
	index.stop();
	assert(!index.running);
	writeln("UI_LIBRARY_INDEX_PASS");

	auto library = new LibraryState(statePath);
	assert(library.load && library.recent.length == 0);
	assert(library.remember(Recent(document, "Первый", 1, .28)));
	assert(library.remember(Recent(foreign, "Outside", 0, .17)));
	assert(library.remember(Recent(document, "Первый", 2, .56)));
	assert(library.recent.length == 2 && library.recent[0].section == 2);
	assert(!library.remember(Recent("relative.md", "Invalid", 0, 0)));
	assert(!library.remember(Recent(document, "Invalid", 0, double.nan)));
	assert(library.addBookmark(Bookmark(document, "Текущий", 2, 35.5, ulong.max)));
	assert(library.addBookmark(Bookmark(document, "Ранее", 1, 42.25, ulong.max)));
	assert(library.addBookmark(Bookmark(foreign, "Other book", 0, 0, 42)));
	assert(library.addBookmark(Bookmark(document,
			"Новый заголовок", 2, 35.5, ulong.max)));
	assert(library.bookmarks(document).length == 2);
	assert(library.bookmarks(document)[0].title == "Новый заголовок");
	assert(!library.addBookmark(Bookmark(document, "Invalid", 0, double.nan, 1)));
	assert(library.save());
	auto restored = new LibraryState(statePath);
	assert(restored.load && restored.recent == library.recent);
	assert(restored.bookmarks(document) == library.bookmarks(document));
	assert(restored.removeBookmark(document, 1) && restored.bookmarks(document).length == 1);
	assert(!restored.removeBookmark(document, 1));
	assert(restored.bookmarks(foreign).length == 1);
	write(statePath, `{"version": 1, "recent": {"bad": true}, "bookmarks":[]}`);
	assert(!restored.load && restored.recent.length == 2);
	assert(restored.save && restored.load);

	Preferences prefs;
	auto store = new PreferencesStore(preferencesPath);
	assert(store.load(prefs) && prefs == Preferences.init);
	prefs.fontSize = 46;
	prefs.margin = 42;
	prefs.lineHeight = 1.8;
	prefs.refreshEvery = 9;
	prefs.warmMermaid = false;
	prefs.paged = false;
	prefs.autoSave = false;
	assert(store.save(prefs));
	Preferences reload;
	assert(store.load(reload) && reload == prefs);
	auto validFile = readText(preferencesPath);
	reload.parallelTasks = 100;
	assert(!store.save(reload) && readText(preferencesPath) == validFile);
	write(preferencesPath, `{"version":1,"fontSize":0}`);
	assert(!store.load(reload) && reload == Preferences.init);
	write(preferencesPath, "[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[");
	assert(!store.load(reload));
	assert(store.save(prefs));
	auto stateSymlink = buildPath(directory, "state-link.json");
	symlink(statePath, stateSymlink);
	assert(!(new LibraryState(stateSymlink)).load);
	assert(readText(statePath).length);
	writeln("UI_STORAGE_TEST PASS");
}
