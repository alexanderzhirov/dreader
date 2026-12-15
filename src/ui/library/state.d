/// Recents and user-selected bookmarks. Mutations do not perform disk I/O;
/// the controller decides when to flush a snapshot.
module ui.library.state;

public import ui.library.state_records : Recent, Bookmark, maxRecents, maxBookmarks;
import ui.library.state_records : validRecent, validBookmark;
import ui.library.state_codec : decodeLibrary, encodeLibrary;
import ui.library.persistence : readStateJson, writeStateJson, ReadStatus;
import std.json : JSONValue;
import std.algorithm.mutation : remove;

final class LibraryState {
	private string filename;
	private Recent[] entries;
	private Bookmark[] marks;

	this(string filename)
	{
		this.filename = filename;
	}

	@property const(Recent)[] recent() const
	{
		return entries;
	}

	/// A malformed or inaccessible file leaves the previously loaded state
	/// unchanged; missing state represents a new library.
	bool load()
	{
		JSONValue input;
		final switch (readStateJson(filename, input)) {
		case ReadStatus.missing:
			entries = null;
			marks = null;
			return true;
		case ReadStatus.invalid:
			return false;
		case ReadStatus.ok:
			Recent[] recent;
			Bookmark[] bookmarks;
			if (!decodeLibrary(input, recent, bookmarks))
				return false;
			entries = recent;
			marks = bookmarks;
			return true;
		}
	}

	bool save() const
	{
		auto value = encodeLibrary(entries, marks);
		return writeStateJson(filename, value);
	}

	bool remember(Recent item)
	{
		if (!validRecent(item))
			return false;
		foreach (i, ref entry; entries) {
			if (entry.path != item.path)
				continue;
			entries = entries.remove(i);
			break;
		}
		entries = item ~ entries;
		if (entries.length > maxRecents)
			entries.length = maxRecents;
		return true;
	}

	Bookmark[] bookmarks(string path) const
	{
		Bookmark[] result;
		foreach (ref bookmark; marks)
			if (bookmark.path == path)
				result ~= cast(Bookmark) bookmark;
		return result;
	}

	bool addBookmark(Bookmark item)
	{
		if (!validBookmark(item))
			return false;
		foreach (ref mark; marks) {
			if (mark.path != item.path || mark.section != item.section
					|| mark.offset != item.offset || mark.contentHash != item.contentHash)
				continue;
			mark.title = item.title;
			return true;
		}
		if (marks.length == maxBookmarks)
			return false;
		marks ~= item;
		return true;
	}

	bool removeBookmark(string path, size_t index)
	{
		size_t scoped;
		foreach (i, ref bookmark; marks) {
			if (bookmark.path != path)
				continue;
			if (scoped++ != index)
				continue;
			marks = marks.remove(i);
			return true;
		}
		return false;
	}
}
