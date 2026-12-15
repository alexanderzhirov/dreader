/// List rows are lightweight snapshots. No renderer receives a DOM pointer.
module ui.navigation.items;
import ui.contract;
import ui.library.catalog : FileEntry;
import ui.library.state : Recent, Bookmark;
import dreader.session : NativeReaderSession, SearchResults, SearchHit;
import pbengine.dom : Document;
import pbengine.html : HtmlDiagnostic;
import dreader.session.text : parseSection;
import std.string : strip, fromStringz;
import std.path : dirName, relativePath;
import std.format : format;
import std.algorithm.comparison : min;

private string titleOf(string title)
{
	if (title.length && title[$ - 1] == '\0')
		title = title[0 .. $ - 1];
	return title.length ? title : "Без названия";
}

UiItem[] recentItems(const(Recent)[] entries)
{
	UiItem[] result;
	foreach (i, entry; entries)
		result ~= UiItem(entry.title, format("Раздел %d · %d%%",
				entry.section + 1, cast(int)(entry.progress * 100)), UiAction.selectItem, i);
	return result;
}
/// Documents sharing a basename are disambiguated by their relative folder.
UiItem[] indexedItems(const(FileEntry)[] entries, const(Recent)[] recent, string root)
{
	const(Recent)*[string] history;
	foreach (ref item; recent)
		history[item.path] = &item;
	UiItem[] result;
	foreach (i, ref entry; entries) {
		auto folder = relativePath(dirName(entry.path), root);
		string detail = folder == "." ? "В корне" : folder;
		if (auto known = entry.path in history)
			detail ~= format(" · %d%%", cast(int)((*known).progress * 100));
		result ~= UiItem(entry.name, detail, UiAction.selectItem, i);
	}
	return result;
}

UiItem[] fileItems(FileEntry[] entries)
{
	UiItem[] result;
	foreach (i, entry; entries)
		result ~= UiItem(entry.name, entry.directory ? "Папка" : "Markdown",
				UiAction.selectItem, i, false, entry.directory);
	return result;
}

UiItem[] outlineItems(NativeReaderSession session)
{
	UiItem[] result;
	if (!session.isOpen)
		return result;
	foreach (i, h; session.model.headings) {
		const depth = min(h.level > 0 ? h.level - 1 : 0, 5u);
		string label;
		foreach (_; 0 .. depth)
			label ~= "  ";
		label ~= titleOf(h.titleText);
		result ~= UiItem(label, format("Раздел %d", h.sectionIndex + 1),
				UiAction.selectItem, i, h.sectionIndex == session.position.section);
	}
	if (!result.length)
		foreach (i, section; session.model.sections)
			result ~= UiItem(titleOf(section.titleText), format("Раздел %d",
					i + 1), UiAction.selectItem, i, i == session.position.section);
	return result;
}

UiItem[] bookmarkItems(Bookmark[] entries)
{
	UiItem[] result;
	foreach (i, item; entries)
		result ~= UiItem(item.title, format("Раздел %d · позиция %.0f",
				item.section + 1, item.offset), UiAction.selectItem, i);
	return result;
}

private string snippet(const Document doc, SearchHit hit)
{
	if (!doc || !doc.node(hit.node))
		return "";
	auto text = doc.text(hit.node);
	const start = min(hit.byteOffset, text.length);
	size_t left = start > 40 ? start - 40 : 0, right = min(text.length, start + 120);
	// UTF-8 byte positions returned by the search engine are exact.
	while (left < start && (cast(ubyte) text[left] & 0xc0) == 0x80)
		++left;
	while (right < text.length && (cast(ubyte) text[right] & 0xc0) == 0x80)
		++right;
	return (left ? "…" : "") ~ text[left .. right].idup ~ (right < text.length ? "…" : "");
}

UiItem[] searchItems(NativeReaderSession session, SearchResults results)
{
	UiItem[] rows;
	if (!session.isOpen)
		return rows;
	// Cache just one parsed section at a time. Search results are ordered
	// by section; no intermediate DOM graph is retained by the UI.
	size_t section = size_t.max;
	Document doc;
	foreach (i, hit; results.hits) {
		if (hit.section != section) {
			section = hit.section;
			doc = null;
			HtmlDiagnostic issue;
			if (!parseSection(session.model, section, doc, issue))
				doc = null;
		}
		rows ~= UiItem(titleOf(session.model.sections[hit.section].titleText),
				snippet(doc, hit), UiAction.selectItem, i);
	}
	return rows;
}
