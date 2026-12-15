module ui.library.state_codec;

import std.json : JSONValue, JSONType;
import ui.library.state_records;
import ui.library.json_fields : field, unsignedField, numberField, textField;

bool decodeLibrary(const ref JSONValue input, out Recent[] recent, out Bookmark[] bookmarks)
{
	ulong formatVersion;
	auto r = field(input, "recent"), b = field(input, "bookmarks");
	if (!unsignedField(input, "version", formatVersion) || formatVersion != 1
			|| r is null || r.type != JSONType.array || r.array.length > maxRecents
			|| b is null || b.type != JSONType.array || b.array.length > maxBookmarks)
		return false;

	foreach (ref entry; r.array) {
		Recent item;
		ulong section;
		if (!textField(entry, "path", item.path) || !textField(entry, "title",
				item.title) || !unsignedField(entry, "section", section)
				|| section > int.max || !numberField(entry, "progress", item.progress))
			return false;
		item.section = cast(int) section;
		if (!validRecent(item))
			return false;
		foreach (existing; recent)
			if (existing.path == item.path)
				return false;
		recent ~= item;
	}
	foreach (ref entry; b.array) {
		Bookmark item;
		ulong section;
		if (!textField(entry, "path", item.path) || !textField(entry, "title",
				item.title) || !unsignedField(entry, "section", section) || section > size_t.max
				|| !numberField(entry, "offset", item.offset)
				|| !unsignedField(entry, "contentHash", item.contentHash))
			return false;
		item.section = cast(size_t) section;
		if (!validBookmark(item))
			return false;
		bookmarks ~= item;
	}
	return true;
}

JSONValue encodeLibrary(const(Recent)[] recent, const(Bookmark)[] bookmarks)
{
	JSONValue[] recents, marks;
	foreach (ref item; recent)
		recents ~= JSONValue([
		"path" : JSONValue(item.path),
		"title" : JSONValue(item.title),
		"section" : JSONValue(item.section),
		"progress" : JSONValue(item.progress)
	]);
	foreach (ref item; bookmarks)
		marks ~= JSONValue([
		"path" : JSONValue(item.path),
		"title" : JSONValue(item.title),
		"section" : JSONValue(cast(ulong) item.section),
		"offset" : JSONValue(item.offset),
		"contentHash" : JSONValue(item.contentHash)
	]);
	return JSONValue([
		"version" : JSONValue(1),
		"recent" : JSONValue(recents),
		"bookmarks" : JSONValue(marks)
	]);
}
