/// Bounded local Markdown picker. Paths exposed to the reader are canonical.
module ui.library.catalog;

import core.stdc.stdlib : free;
import core.sys.posix.stdlib : realpath;
import std.algorithm.searching : startsWith;
import std.algorithm.sorting : sort;
import std.ascii : toLower;
import std.file : DirEntry, SpanMode, dirEntries, isDir, isFile;
import std.path : baseName, buildPath, dirName, extension, isAbsolute;
import std.string : fromStringz, toStringz;
import std.utf : validate;

struct FileEntry {
	string name, path;
	bool directory;
}

enum size_t maxCatalogEntries = 4096;
enum size_t maxCatalogPathBytes = 4095;

bool isMarkdownName(string path)
{
	auto suffix = extension(path);
	return suffix.length == 3 && toLower(suffix[1]) == 'm'
		&& toLower(suffix[2]) == 'd' || suffix.length == 9 && asciiEqual(suffix, ".markdown");
}

private bool asciiEqual(string lhs, string rhs) pure nothrow @nogc
{
	if (lhs.length != rhs.length)
		return false;
	foreach (i, c; lhs)
		if (toLower(c) != rhs[i])
			return false;
	return true;
}

/// This boundary accepts only local absolute paths, not URI strings.
private string canonical(string path)
{
	if (!isAbsolute(path) || path.length > maxCatalogPathBytes)
		return null;
	foreach (c; path)
		if (c == '\0')
			return null;
	auto native = realpath(path.toStringz, null);
	if (native is null)
		return null;
	scope (exit)
		free(native);
	auto result = native.fromStringz;
	if (result.length > maxCatalogPathBytes)
		return null;
	try {
		validate(result);
		return result.idup;
	} catch (Exception)
		return null;
}

final class FileCatalog {
	private string root, current;
	private bool incomplete;

	this(string root)
	{
		auto resolved = canonical(root);
		try {
			if (resolved.length && isDir(resolved))
				this.root = current = resolved;
		} catch (Exception) {
		}
	}

	@property string rootPath() const
	{
		return root;
	}

	@property string directory() const
	{
		return current;
	}

	@property bool ready() const
	{
		return root.length != 0;
	}
	/// True if scanning encountered an I/O error or hit the entry ceiling.
	@property bool truncated() const
	{
		return incomplete;
	}

	private bool contains(string path) const
	{
		return ready && path.length && (path == root || root == "/" || path.startsWith(root ~ "/"));
	}

	private string resolve(string path) const
	{
		if (!ready || !path.length)
			return null;
		auto resolved = canonical(isAbsolute(path) ? path : buildPath(current, path));
		return contains(resolved) ? resolved : null;
	}

	bool enter(string path)
	{
		auto resolved = resolve(path);
		try {
			if (!resolved.length || !isDir(resolved))
				return false;
			current = resolved;
			return true;
		} catch (Exception)
			return false;
	}

	bool up()
	{
		if (!ready || root == current)
			return false;
		return enter(dirName(current));
	}

	string resolveFile(string path) const
	{
		auto resolved = resolve(path);
		try {
			if (resolved.length && isMarkdownName(resolved) && isFile(resolved))
				return resolved;
		} catch (Exception) {
		}
		return null;
	}

	/// Only scan one directory. The bound counts even skipped/hidden entries.
	FileEntry[] entries()
	{
		incomplete = false;
		if (!ready || canonical(current) != current)
			return null;
		FileEntry[] result;
		try {
			size_t scanned;
			foreach (DirEntry entry; dirEntries(current, SpanMode.shallow, false)) {
				if (scanned++ == maxCatalogEntries) {
					incomplete = true;
					break;
				}
				auto name = baseName(entry.name);
				if (!name.length || name[0] == '.')
					continue;
				try {
					if (entry.isSymlink)
						continue;
					auto folder = entry.isDir;
					if (!folder && (!isMarkdownName(name) || !entry.isFile))
						continue;
					auto resolved = resolve(entry.name);
					if (resolved.length)
						result ~= FileEntry(name.idup, resolved, folder);
				} catch (Exception) {
					incomplete = true;
				}
			}
		} catch (Exception) {
			incomplete = true;
		}
		result.sort!((a, b) => a.directory != b.directory ? a.directory : a.name < b.name);
		return result;
	}
}
