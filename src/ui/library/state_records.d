module ui.library.state_records;

import ui.library.persistence : validString, validStatePath;

enum size_t maxRecents = 64;
enum size_t maxBookmarks = 256;
private enum size_t maxTitle = 512;
private enum double maxOffset = 4_294_967_295.0;

struct Recent {
	string path, title;
	int section;
	double progress;
}

struct Bookmark {
	string path, title;
	size_t section;
	double offset;
	ulong contentHash;
}

bool validRecent(const ref Recent item)
{
	return validStatePath(item.path) && validString(item.title, maxTitle)
		&& item.section >= 0 && item.progress >= 0 && item.progress <= 1;
}

bool validBookmark(const ref Bookmark item)
{
	return validStatePath(item.path) && validString(item.title, maxTitle)
		&& item.offset >= 0 && item.offset <= maxOffset;
}
