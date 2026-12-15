// A book root is traversed component-by-component via directory descriptors.
// Image files cannot escape it through symlinks, ../ or local URL schemes.
module reader.resources.book;

import reader.resources.path : decodeLocalPath, maxLocalPathBytes, maxPathComponentBytes;
import reader.resources.file : ResourceFile, ResourceStatus;
import core.stdc.string : strlen;
import core.stdc.errno : errno, ENOENT, ELOOP, ENOTDIR, EINTR;
import core.sys.posix.fcntl : open, openat, O_RDONLY, O_DIRECTORY, O_NOFOLLOW,
	O_NONBLOCK, O_CLOEXEC;
import core.sys.posix.unistd : closeFd = close;
import std.algorithm.comparison : equal;

private enum directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC;
private enum fileFlags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC;

private bool component(const(char)[] part, ref char[maxPathComponentBytes + 1] buffer) nothrow @nogc
{
	if (!part.length || part.length > maxPathComponentBytes || (part.length == 2
			&& part[0] == '.' && part[1] == '.'))
		return false;
	foreach (i, c; part) {
		if (!c || c == '/')
			return false;
		buffer[i] = c;
	}
	buffer[part.length] = 0;
	return true;
}

private bool dot(const(char)[] part) pure nothrow @nogc @safe
{
	return !part.length || (part.length == 1 && part[0] == '.');
}

private int openRelative(int root, const(char)[] path, bool directory, out ResourceStatus status) nothrow @nogc
{
	int parent = root;
	scope (exit)
		if (parent != root)
			closeFd(parent);
	size_t start;
	foreach (i; 0 .. path.length + 1) {
		if (i != path.length && path[i] != '/')
			continue;
		auto part = path[start .. i];
		start = i + 1;
		if (dot(part)) {
			if (i == path.length && !directory) {
				status = ResourceStatus.blocked;
				return -1;
			}
			continue;
		}
		char[maxPathComponentBytes + 1] name;
		if (!component(part, name)) {
			status = ResourceStatus.blocked;
			return -1;
		}
		const last = i == path.length;
		const flags = last && !directory ? fileFlags : directoryFlags;
		int next;
		do {
			next = openat(parent, name.ptr, flags);
		}
		while (next < 0 && errno == EINTR);
		if (next < 0) {
			status = errno == ENOENT ? ResourceStatus.missing : errno == ELOOP
				|| errno == ENOTDIR ? ResourceStatus.blocked : ResourceStatus.ioError;
			return -1;
		}
		if (parent != root)
			closeFd(parent);
		parent = next;
		// Ownership of final descriptor transfers to caller.
		if (last) {
			parent = root;
			status = ResourceStatus.ok;
			return next;
		}
	}
	// Directory consisting of only dots/slashes: duplicate the root through
	// openat so ownership remains unambiguous.
	if (directory) {
		const next = openat(parent, ".", directoryFlags);
		status = next >= 0 ? ResourceStatus.ok : ResourceStatus.ioError;
		return next;
	}
	status = ResourceStatus.blocked;
	return -1;
}

final class BookResources {
	private int root = -1;
	~this() nothrow @nogc
	{
		close();
	}

nothrow @nogc:
	bool configured() const
	{
		return root >= 0;
	}

	void close()
	{
		if (root >= 0)
			closeFd(root);
		root = -1;
	}

	ResourceStatus configure(const(char)* absoluteDirectory)
	{
		close();
		if (absoluteDirectory is null || absoluteDirectory[0] != '/')
			return ResourceStatus.blocked;
		const length = strlen(absoluteDirectory);
		if (!length || length > maxLocalPathBytes)
			return ResourceStatus.limit;
		// Open the first absolute component with NOFOLLOW before using
		// descriptor-relative traversal for the remainder. This checks
		// every ancestor just as opening / then openat() would, and avoids
		// QEMU's SDK prefix translation of a bare "/" descriptor.
		const path = absoluteDirectory[1 .. length];
		size_t start;
		foreach (i; 0 .. path.length + 1) {
			if (i != path.length && path[i] != '/')
				continue;
			const part = path[start .. i];
			start = i + 1;
			if (dot(part))
				continue;
			char[maxPathComponentBytes + 1] name;
			if (!component(part, name))
				return ResourceStatus.blocked;
			char[maxPathComponentBytes + 2] first;
			first[0] = '/';
			foreach (j; 0 .. part.length + 1)
				first[j + 1] = name[j];
			int base;
			do {
				base = open(first.ptr, directoryFlags);
			}
			while (base < 0 && errno == EINTR);
			if (base < 0)
				return errno == ENOENT ? ResourceStatus.missing : errno == ELOOP
					|| errno == ENOTDIR ? ResourceStatus.blocked : ResourceStatus.ioError;
			scope (exit)
				closeFd(base);
			ResourceStatus result;
			root = openRelative(base, i < path.length ? path[i + 1 .. $] : null, true, result);
			return result;
		}
		// Absolute root or only explicit current-directory components.
		root = open("/", directoryFlags);
		return root >= 0 ? ResourceStatus.ok : ResourceStatus.ioError;
	}

	ResourceStatus openFile(const(char)[] localUrl, ref ResourceFile output)
	{
		output.close();
		if (!configured())
			return ResourceStatus.invalid;
		char[maxLocalPathBytes + 1] path;
		size_t used;
		if (!decodeLocalPath(localUrl, path[], used))
			return ResourceStatus.blocked;
		ResourceStatus result;
		auto fd = openRelative(root, path[0 .. used], false, result);
		if (fd < 0)
			return result;
		return output.adopt(fd);
	}
}
