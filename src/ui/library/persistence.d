/// POSIX boundary for bounded JSON state and atomic same-directory replacement.
module ui.library.persistence;

import core.stdc.errno : errno, EINTR, ENOENT;
import core.stdc.stdio : rename;
import core.sys.posix.fcntl : open, O_RDONLY, O_NOFOLLOW, O_NONBLOCK, O_DIRECTORY, O_CLOEXEC;
import core.sys.posix.stdlib : mkstemp;
import core.sys.posix.sys.stat : stat_t, fstat, S_ISREG;
import core.sys.posix.unistd : read, write, close, fsync, unlink;
import std.json : JSONValue, JSONType, JSONOptions, parseJSON, toJSON;
import std.path : dirName, isAbsolute;
import std.string : toStringz;
import std.utf : validate;

enum size_t maxStateBytes = 2 * 1024 * 1024;
enum size_t maxStatePathBytes = 4095;
enum ReadStatus : ubyte {
	ok,
	missing,
	invalid
}

bool validString(string text, size_t limit)
{
	if (text.length > limit)
		return false;
	foreach (c; text)
		if (c == '\0')
			return false;
	try {
		validate(text);
		return true;
	} catch (Exception)
		return false;
}

bool validStatePath(string path)
{
	return path.length > 1 && path[$ - 1] != '/' && isAbsolute(path)
		&& validString(path, maxStatePathBytes);
}

ReadStatus readStateJson(string path, out JSONValue result)
{
	if (!validStatePath(path))
		return ReadStatus.invalid;
	const fd = open(path.toStringz, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0)
		return errno == ENOENT ? ReadStatus.missing : ReadStatus.invalid;
	scope (exit)
		close(fd);
	stat_t metadata;
	if (fstat(fd, &metadata) != 0 || !S_ISREG(metadata.st_mode)
			|| metadata.st_size <= 0 || metadata.st_size > maxStateBytes)
		return ReadStatus.invalid;

	auto bytes = new char[cast(size_t) metadata.st_size + 1];
	size_t used;
	while (used < bytes.length) {
		const count = read(fd, bytes.ptr + used, bytes.length - used);
		if (count == 0)
			break;
		if (count < 0) {
			if (errno == EINTR)
				continue;
			return ReadStatus.invalid;
		}
		used += cast(size_t) count;
	}
	if (used != metadata.st_size)
		return ReadStatus.invalid;
	try {
		auto input = bytes[0 .. used];
		validate(input);
		auto parsed = parseJSON(input, 12, JSONOptions.strictParsing);
		if (parsed.type != JSONType.object)
			return ReadStatus.invalid;
		result = parsed;
		return ReadStatus.ok;
	} catch (Exception)
		return ReadStatus.invalid;
}

private bool writeAll(int fd, const(char)[] bytes) nothrow @nogc
{
	while (bytes.length) {
		const count = write(fd, bytes.ptr, bytes.length);
		if (count < 0) {
			if (errno == EINTR)
				continue;
			return false;
		}
		if (count == 0)
			return false;
		bytes = bytes[cast(size_t) count .. $];
	}
	return true;
}

bool writeStateJson(string path, const ref JSONValue input)
{
	enum suffix = ".tmp.XXXXXX";
	if (!validStatePath(path) || path.length + suffix.length > maxStatePathBytes)
		return false;
	try {
		auto data = input.toJSON(false, JSONOptions.doNotEscapeSlashes) ~ "\n";
		if (data.length > maxStateBytes)
			return false;
		auto temporary = (path ~ suffix ~ "\0").dup;
		const fd = mkstemp(temporary.ptr);
		if (fd < 0)
			return false;
		bool closed, published;
		scope (exit) {
			if (!closed)
				close(fd);
			if (!published)
				unlink(temporary.ptr);
		}
		if (!writeAll(fd, data) || fsync(fd) != 0)
			return false;
		const status = close(fd);
		closed = true;
		if (status != 0 || rename(temporary.ptr, path.toStringz) != 0)
			return false;
		published = true;
		// On FAT this sync may fail; the flushed file is already published.
		const parent = open(dirName(path).toStringz, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
		if (parent >= 0) {
			fsync(parent);
			close(parent);
		}
		return true;
	} catch (Exception)
		return false;
}
