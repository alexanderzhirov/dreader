/// Markdown link policy. Resolve local paths only inside the current book
/// directory and the configured document catalog; no URL/shell dispatch.
module ui.navigation.links;
import reader.resources : BookResources, ResourceFile, ResourceStatus,
	decodeLocalPath, maxLocalPathBytes;
import ui.library.catalog : FileCatalog, isMarkdownName;
import std.path : buildNormalizedPath, dirName;
import std.string : toStringz, indexOf;

enum LinkTargetKind : ubyte {
	blocked,
	fragment,
	document
}

struct LinkTarget {
	LinkTargetKind kind;
	string path;
	string fragment;
}

LinkTarget resolveLink(FileCatalog files, string document, scope const(char)[] href)
{
	if (files is null || !document.length || !href.length || href.length > maxLocalPathBytes * 4)
		return LinkTarget.init;
	// indexOf returns a byte index (not a decoded Unicode range count).
	const mark = href.indexOf('#');
	const path = mark < 0 ? href : href[0 .. cast(size_t) mark];
	const fragment = mark < 0 ? null : href[cast(size_t) mark .. $];
	if (!path.length)
		return fragment.length ? LinkTarget(LinkTargetKind.fragment, null,
				fragment.idup) : LinkTarget.init;

	char[maxLocalPathBytes + 1] decoded;
	size_t length;
	if (!decodeLocalPath(path, decoded[], length))
		return LinkTarget.init;
	const relative = decoded[0 .. length].idup;
	if (!isMarkdownName(relative))
		return LinkTarget.init;
	const directory = dirName(document), absolute = buildNormalizedPath(directory, relative);
	// Check every path component against the same descriptor-based policy
	// used for local book images. Symlink, parent traversal and nonregular
	// resources never become a reader destination.
	auto resources = new BookResources;
	scope (exit)
		resources.close();
	ResourceFile target;
	if (resources.configure(directory.toStringz) != ResourceStatus.ok
			|| resources.openFile(path, target) != ResourceStatus.ok)
		return LinkTarget.init;
	const resolved = files.resolveFile(absolute);
	if (!resolved.length || resolved != absolute)
		return LinkTarget.init;
	return LinkTarget(LinkTargetKind.document, resolved, fragment.idup);
}
