/// Bounded, read-only indexing of local Markdown filenames. The foreground
/// receives an immutable snapshot; opening a book still resolves its path
/// through FileCatalog. No document contents are read during indexing.
module ui.library.index;

import ui.library.catalog : FileCatalog, FileEntry, isMarkdownName, maxCatalogPathBytes;
import core.atomic : atomicLoad, atomicStore;
import core.sync.mutex : Mutex;
import core.thread : Thread;
import std.algorithm.sorting : sort;
import std.file : DirEntry, SpanMode, dirEntries, isDir;
import std.path : baseName, buildPath;

struct IndexLimits {
	size_t entries = 50_000, documents = 4096, directories = 4096;
	uint depth = 32;
}

struct IndexResult {
	FileEntry[] files;
	size_t visited;
	bool incomplete;
}

private struct Directory {
	string path;
	uint depth;
	bool storageRoot;
}

private bool systemFolder(string name) pure nothrow
{
	return name == "system" || name == "applications" || name == "LOST.DIR" || name == "$RECYCLE.BIN";
}

/// On PocketBook /mnt may expose other system volumes: only ext1/ext2 are
/// user storage. Exclude firmware/application folders at these volume roots.
IndexResult scanDocuments(string root, IndexLimits limits = IndexLimits.init,
		bool delegate() cancelled = null)
{
	IndexResult result;
	auto catalog = new FileCatalog(root);
	if (!catalog.ready) {
		result.incomplete = true;
		return result;
	}
	bool stop()
	{
		return cancelled !is null && cancelled();
	}

	Directory[] pending;
	if (catalog.rootPath == "/mnt") {
		foreach (volume; ["ext1", "ext2"]) {
			const path = buildPath(catalog.rootPath, volume);
			try {
				if (isDir(path) && catalog.enter(path) && catalog.directory == path)
					pending ~= Directory(path, 0, true);
			} catch (Exception) {
			}
		}
	} else {
		const path = catalog.rootPath;
		pending ~= Directory(path, 0, path == "/mnt/ext1" || path == "/mnt/ext2");
	}
	size_t directories;
	while (pending.length) {
		if (stop() || directories++ >= limits.directories) {
			result.incomplete = true;
			break;
		}
		const dir = pending[$ - 1];
		pending.length--;
		if (!catalog.enter(dir.path) || catalog.directory != dir.path) {
			result.incomplete = true;
			continue;
		}
		try {
			foreach (DirEntry entry; dirEntries(dir.path, SpanMode.shallow, false)) {
				if (stop() || result.visited >= limits.entries) {
					result.incomplete = true;
					return result;
				}
				++result.visited;
				try {
					const name = baseName(entry.name);
					if (!name.length || name[0] == '.' || entry.isSymlink)
						continue;
					if (entry.isDir) {
						if (dir.storageRoot && systemFolder(name))
							continue;
						if (dir.depth >= limits.depth || pending.length >= limits.directories
								|| entry.name.length > maxCatalogPathBytes) {
							result.incomplete = true;
							continue;
						}
						pending ~= Directory(entry.name, dir.depth + 1, false);
						continue;
					}
					if (!isMarkdownName(name) || !entry.isFile)
						continue;
					const path = catalog.resolveFile(entry.name);
					if (!path.length) {
						result.incomplete = true;
						continue;
					}
					if (result.files.length >= limits.documents) {
						result.incomplete = true;
						return result;
					}
					result.files ~= FileEntry(name.idup, path, false);
				} catch (Exception) {
					result.incomplete = true;
				}
			}
		} catch (Exception) {
			result.incomplete = true;
		}
	}
	return result;
}

/// One low-cost directory traversal thread, independent of reader/JS/InkView.
/// The UI thread is sole owner of start/take/stop. Publication is synchronized.
final class DocumentIndex {
	private Mutex gate;
	private Thread worker;
	private shared bool stopping;
	private bool completed;
	private IndexResult published;
	private string root;

	this()
	{
		gate = new Mutex;
	}

	@property bool running() const
	{
		return worker !is null;
	}

	bool start(string directory)
	{
		if (running)
			return false;
		root = directory;
		completed = false;
		published = IndexResult.init;
		atomicStore(stopping, false);
		try {
			worker = new Thread(&run);
			worker.start();
			return true;
		} catch (Exception) {
			worker = null;
			return false;
		}
	}

	private void run()
	{
		IndexResult result;
		try {
			result = scanDocuments(root, IndexLimits.init, () => atomicLoad(stopping));
		} catch (Exception) {
			result.incomplete = true;
		}
		result.files.sort!((a, b) => a.name == b.name ? a.path < b.path : a.name < b.name);
		synchronized (gate) {
			published = result;
			completed = true;
		}
	}

	bool take(out IndexResult result)
	{
		if (!running)
			return false;
		synchronized (gate) {
			if (!completed)
				return false;
			result = published;
			published = IndexResult.init;
			completed = false;
		}
		worker.join();
		worker = null;
		root = null;
		return true;
	}

	void stop()
	{
		if (!running)
			return;
		atomicStore(stopping, true);
		worker.join();
		worker = null;
		root = null;
		synchronized (gate) {
			published = IndexResult.init;
			completed = false;
		}
	}
}
