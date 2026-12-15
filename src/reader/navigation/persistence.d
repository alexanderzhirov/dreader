// Reading-position file names, validated loads and atomic replacement.
module reader.navigation.persistence;

import core.stdc.errno : errno, EINTR, ENOENT, ELOOP;
import core.stdc.stdio : rename;
import core.sys.posix.fcntl : open, O_RDONLY, O_NOFOLLOW, O_NONBLOCK, O_DIRECTORY, O_CLOEXEC;
import core.sys.posix.sys.stat : fstat, stat_t, S_ISREG;
import core.sys.posix.stdlib : mkstemp;
import core.sys.posix.unistd : read, write, close, fsync, unlink;
import reader.navigation.position : Position, validPosition;
import reader.navigation.record : fingerprint, copyExact, putHex, recordLength,
	makeRecord, parseRecord;
public import reader.navigation.record : PositionLoadResult;

private enum size_t pathLimit = 4096;
private enum string pathPrefix = "position-";
private enum string pathSuffix = ".state";
private enum string tempSuffix = ".tmp.XXXXXX";
private nothrow @nogc const(char)[] boundedCString(const(char)* str)
{
	if (str is null)
		return null;
	foreach (i; 0 .. pathLimit)
		if (str[i] == '\0')
			return str[0 .. i];
	return null;
}

// State directory is private and already created by the caller. Use the
// caller's canonical absolute document path to distinguish copies of books.
// On success the returned buffer contains a NUL-terminated native path.
nothrow @nogc bool makePositionPath(const(char)* stateDir,
		const(char)* absoluteMarkdownPath, ulong contentHash, char[] output)
{
	if (output.length == 0)
		return false;
	output[0] = '\0';
	auto directory = boundedCString(stateDir);
	auto document = boundedCString(absoluteMarkdownPath);
	if (directory.length == 0 || directory[0] != '/' || document.length == 0
			|| document[0] != '/' || document[$ - 1] == '/')
		return false;
	const bool addSlash = directory[$ - 1] != '/';
	const length = directory.length + (addSlash
			? 1 : 0) + pathPrefix.length + 16 + 1 + 16 + pathSuffix.length;
	if (length >= pathLimit || output.length <= length)
		return false;
	size_t at = 0;
	copyExact(output[at .. at + directory.length], directory);
	at += directory.length;
	if (addSlash)
		output[at++] = '/';
	copyExact(output[at .. at + pathPrefix.length], pathPrefix);
	at += pathPrefix.length;
	putHex(output[at .. at + 16], fingerprint(document));
	at += 16;
	output[at++] = '-';
	putHex(output[at .. at + 16], contentHash);
	at += 16;
	copyExact(output[at .. at + pathSuffix.length], pathSuffix);
	at += pathSuffix.length;
	output[at] = '\0';
	return true;
}

private nothrow @nogc bool isFilePath(const(char)[] path)
{
	return path.length > 1 && path[0] == '/' && path[$ - 1] != '/';
}

// Never alter output unless a complete, valid matching record was read.
nothrow @nogc PositionLoadResult loadPosition(const(char)* stateFile,
		ulong contentHash, size_t sectionCount, ref Position output)
{
	auto path = boundedCString(stateFile);
	if (!isFilePath(path))
		return PositionLoadResult.invalid;
	const fd = open(stateFile, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0) {
		if (errno == ENOENT)
			return PositionLoadResult.missing;
		if (errno == ELOOP)
			return PositionLoadResult.invalid;
		return PositionLoadResult.ioError;
	}
	scope (exit)
		close(fd);
	stat_t metadata;
	if (fstat(fd, &metadata) != 0)
		return PositionLoadResult.ioError;
	if (!S_ISREG(metadata.st_mode) || metadata.st_size != recordLength)
		return PositionLoadResult.invalid;
	// Extra byte catches an overlong record even in the face of a concurrent
	// writer. Regular app writers publish via rename, never in-place updates.
	char[recordLength + 1] record;
	size_t used = 0;
	while (used < record.length) {
		auto remaining = record[used .. $];
		const count = read(fd, remaining.ptr, remaining.length);
		if (count == 0)
			break;
		if (count < 0) {
			if (errno == EINTR)
				continue;
			return PositionLoadResult.ioError;
		}
		used += cast(size_t) count;
	}
	return parseRecord(record[0 .. used], contentHash, sectionCount, output);
}

private nothrow @nogc bool writeAll(int fd, const(char)[] input)
{
	while (input.length != 0) {
		const count = write(fd, input.ptr, input.length);
		if (count < 0) {
			if (errno == EINTR)
				continue;
			return false;
		}
		if (count == 0)
			return false;
		input = input[cast(size_t) count .. $];
	}
	return true;
}

// POSIX systems which support directory fsync make the rename durable too.
// Some removable FAT filesystems reject it; the file is already flushed.
private nothrow @nogc void syncParent(const(char)[] path)
{
	char[pathLimit] directory;
	size_t length = path.length;
	while (length > 1 && path[length - 1] != '/')
		--length;
	copyExact(directory[0 .. length], path[0 .. length]);
	directory[length] = '\0';
	const fd = open(directory.ptr, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	if (fd < 0)
		return;
	scope (exit)
		close(fd);
	fsync(fd); // best effort; rename has already succeeded
}

// Atomically replace a valid reading-position record in the same directory.
// A failed write does not publish a partial result or destroy the old state.
nothrow @nogc bool savePosition(const(char)* stateFile, ulong contentHash,
		size_t sectionCount, Position position)
{
	if (!validPosition(position, sectionCount))
		return false;
	auto path = boundedCString(stateFile);
	if (!isFilePath(path) || path.length + tempSuffix.length >= pathLimit)
		return false;
	char[pathLimit] temporary;
	copyExact(temporary[0 .. path.length], path);
	copyExact(temporary[path.length .. path.length + tempSuffix.length], tempSuffix);
	temporary[path.length + tempSuffix.length] = '\0';

	const fd = mkstemp(temporary.ptr);
	if (fd < 0)
		return false;
	bool published = false;
	bool closed = false;
	scope (exit) {
		if (!closed)
			close(fd);
		if (!published)
			unlink(temporary.ptr);
	}

	char[recordLength] record;
	makeRecord(record, contentHash, position);
	if (!writeAll(fd, record[]) || fsync(fd) != 0)
		return false;
	const closeStatus = close(fd);
	closed = true; // don't retry close on Linux (the descriptor is released)
	if (closeStatus != 0 || rename(temporary.ptr, stateFile) != 0)
		return false;
	published = true;
	syncParent(path);
	return true;
}
