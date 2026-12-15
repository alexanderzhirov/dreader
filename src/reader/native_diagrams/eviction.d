// Bounded LRU-like eviction of our private cache filename namespace.
module reader.native_diagrams.eviction;

import reader.native_diagrams.io : view, readAll, ReadStatus;
import reader.native_diagrams.record : cacheNameLength, isCacheName, recordLength,
	RecordHeader, parseHeader, maxVersionBytes, maxDiagramSourceBytes, maxDiagramSvgBytes;
import core.stdc.errno : errno, EINTR, ENOENT;
import reader.native_diagrams.retained : RecentSet;
import core.stdc.stdio : rename;
import core.stdc.string : strcmp;
import core.sys.linux.sys.file : flock, LOCK_EX;
import core.sys.posix.dirent : DIR, opendir, readdir, closedir, dirfd;
import core.sys.posix.fcntl : AT_SYMLINK_NOFOLLOW, openat, open, O_DIRECTORY,
	O_RDONLY, O_NOFOLLOW, O_NONBLOCK, O_CLOEXEC;
import core.sys.posix.sys.stat : stat_t, fstatat, fstat, S_ISREG, futimens;
import core.sys.posix.unistd : unlinkat, close;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_REALTIME;

/// Conservative upper bound used to reserve room for speculative output.
enum ulong maximumCacheRecordBytes = recordLength + maxVersionBytes
	+ maxDiagramSourceBytes + maxDiagramSvgBytes;

struct CacheLimits {
	ulong maxBytes = 64UL * 1024 * 1024;
	uint maxEntries = 128;
}

package pure nothrow @nogc @safe bool validLimits(CacheLimits limits)
{
	// Allow custom tighter limits, but keep the scan workspace bounded.
	return limits.maxEntries > 0 && limits.maxEntries <= 1024
		&& limits.maxBytes > 0 && limits.maxBytes <= 1024UL * 1024 * 1024;
}

private struct Candidate {
	char[cacheNameLength + 1] name = 0;
	ulong size, device, inode;
	long seconds, nanoseconds;
}

private long mtimeSec(const ref stat_t metadata) nothrow @nogc
{
	static if (__traits(hasMember, stat_t, "st_mtim"))
		return cast(long) metadata.st_mtim.tv_sec;
	else
		return cast(long) metadata.st_mtime;
}

private long mtimeNsec(const ref stat_t metadata) nothrow @nogc
{
	static if (__traits(hasMember, stat_t, "st_mtim"))
		return metadata.st_mtim.tv_nsec;
	else static if (__traits(hasMember, stat_t, "st_mtimensec"))
		return cast(long) metadata.st_mtimensec;
	else
		return 0;
}

private Candidate candidateFor(const(char)[] name, const ref stat_t metadata) nothrow @nogc
{
	Candidate candidate;
	foreach (i, c; name)
		candidate.name[i] = c;
	candidate.size = cast(ulong) metadata.st_size;
	candidate.device = cast(ulong) metadata.st_dev;
	candidate.inode = cast(ulong) metadata.st_ino;
	candidate.seconds = mtimeSec(metadata);
	candidate.nanoseconds = mtimeNsec(metadata);
	return candidate;
}

// Total order, including coarse timestamps on FAT; deterministic ties.
private bool older(const ref Candidate a, const ref Candidate b) nothrow @nogc
{
	if (a.seconds != b.seconds)
		return a.seconds < b.seconds;
	if (a.nanoseconds != b.nanoseconds)
		return a.nanoseconds < b.nanoseconds;
	return strcmp(a.name.ptr, b.name.ptr) < 0;
}

private bool removeCandidate(int directoryFd, const ref Candidate candidate) nothrow @nogc
{
	// Recheck the exact name and inode/type before removal. Never follow or
	// remove a directory, symlink, FIFO, or a newly replaced inode. Writers
	// in the dedicated app-owned cache coordinate via the directory lock.
	const name = view(candidate.name.ptr);
	if (!isCacheName(name))
		return false;
	stat_t current;
	if (fstatat(directoryFd, candidate.name.ptr, &current, AT_SYMLINK_NOFOLLOW) != 0)
		return errno == ENOENT;
	if (!S_ISREG(current.st_mode) || current.st_size < 0
			|| cast(ulong) current.st_dev != candidate.device
			|| cast(ulong) current.st_ino != candidate.inode
			|| cast(ulong) current.st_size != candidate.size)
		return false;
	return unlinkat(directoryFd, candidate.name.ptr, 0) == 0 || errno == ENOENT;
}

private enum Ownership : ubyte {
	other,
	owned,
	ioError
}

private Ownership ownRecord(int directoryFd, const(char)* name, ref stat_t snapshot) nothrow @nogc
{
	// The exact filename is our reserved namespace, but also require our
	// recognizable complete record header. An unrelated/corrupt arbitrary
	// regular file accidentally named like a cache key is left untouched.
	if (snapshot.st_size < recordLength)
		return Ownership.other;
	const fd = openat(directoryFd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0)
		return errno == ENOENT ? Ownership.other : Ownership.ioError;
	scope (exit)
		close(fd);
	stat_t current;
	if (fstat(fd, &current) != 0)
		return Ownership.ioError;
	if (!S_ISREG(current.st_mode))
		return Ownership.other;
	if (current.st_dev != snapshot.st_dev || current.st_ino != snapshot.st_ino
			|| current.st_size != snapshot.st_size)
		return Ownership.ioError;
	char[recordLength] bytes;
	const status = readAll(fd, bytes[]);
	if (status == ReadStatus.ioError)
		return Ownership.ioError;
	if (status != ReadStatus.complete)
		return Ownership.other;
	RecordHeader header;
	if (!parseHeader(bytes, header) || cast(ulong) current.st_size != recordLength + cast(
			ulong) header.versionBytes + header.sourceBytes + header.svgBytes)
		return Ownership.other;
	// Use the freshest timestamp on the verified inode in case a visible
	// reader just refreshed this entry. Full payload validation belongs to
	// load(), not a bounded retention scan.
	snapshot = current;
	return Ownership.owned;
}

/// Streaming first pass retains only the newest K other candidates (K =
/// maxEntries minus the protected file); then remove the oldest retained
/// until total bytes fit as well. Memory never depends on directory size.
private bool prune(DIR* stream, int directoryFd, const(char)* protectedName,
		ulong protectedBytes, CacheLimits limits) nothrow @nogc
{
	RecentSet!(Candidate, older) retained;
	if (!retained.configure(cast(size_t) limits.maxEntries - (protectedName is null ? 0 : 1)))
		return false;
	bool complete = true;
	while (true) {
		errno = 0;
		auto entry = readdir(stream);
		if (entry is null) {
			if (errno != 0)
				complete = false;
			break;
		}
		auto name = view(entry.d_name.ptr);
		if (!isCacheName(name) || (protectedName !is null
				&& strcmp(entry.d_name.ptr, protectedName) == 0))
			continue;
		stat_t metadata;
		if (fstatat(directoryFd, entry.d_name.ptr, &metadata, AT_SYMLINK_NOFOLLOW) != 0) {
			if (errno != ENOENT)
				complete = false;
			continue;
		}
		if (!S_ISREG(metadata.st_mode) || metadata.st_size < 0)
			continue;
		const ownership = ownRecord(directoryFd, entry.d_name.ptr, metadata);
		if (ownership != Ownership.owned) {
			if (ownership == Ownership.ioError)
				complete = false;
			continue;
		}
		auto candidate = candidateFor(name, metadata);
		if (retained.append(candidate))
			continue;
		if (retained.empty) {
			if (!removeCandidate(directoryFd, candidate))
				complete = false;
			continue;
		}
		if (!retained.prepareOldest())
			return false;
		const oldest = retained.oldest();
		if (older(candidate, oldest)) {
			if (!removeCandidate(directoryFd, candidate))
				complete = false;
		} else {
			if (!removeCandidate(directoryFd, oldest))
				complete = false;
			retained.replaceOldest(candidate);
		}
	}
	while (!retained.empty && !retained.fits(protectedBytes, limits.maxBytes)) {
		if (!retained.prepareOldest())
			return false;
		const oldest = retained.oldest();
		if (!removeCandidate(directoryFd, oldest))
			complete = false;
		retained.removeOldest();
	}
	return complete && retained.fits(protectedBytes, limits.maxBytes);
}

// The settings UI closes its session and joins all workers before performing
// maintenance. Keep the same publication lock as the writer and pin a real
// directory descriptor without following its final component.
extern (C) private DIR* fdopendir(int fd) nothrow @nogc;
private DIR* lockedMaintenanceDirectory(const(char)* directory) nothrow @nogc
{
	auto path = view(directory);
	if (path.length < 2 || path[0] != '/' || path[$ - 1] == '/')
		return null;
	const fd = open(directory, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC);
	if (fd < 0)
		return null;
	auto stream = fdopendir(fd);
	if (stream is null) {
		close(fd);
		return null;
	}
	int result;
	do
		result = flock(fd, LOCK_EX);
	while (result != 0 && errno == EINTR);
	if (result != 0) {
		closedir(stream);
		return null;
	}
	return stream;
}

/// Clear only verified records in the reserved cache namespace.
/// Other files, subdirectories, symlinks and incomplete records are untouched.
bool clearOwnedCache(const(char)* directory, out size_t removed) nothrow @nogc
{
	auto stream = lockedMaintenanceDirectory(directory);
	if (stream is null)
		return false;
	scope (exit)
		closedir(stream);
	const fd = dirfd(stream);
	if (fd < 0)
		return false;
	bool complete = true;
	enum size_t maxScan = 65_536;
	size_t scanned;
	while (true) {
		errno = 0;
		auto entry = readdir(stream);
		if (entry is null)
			return complete && errno == 0;
		if (scanned++ == maxScan)
			return false;
		auto name = view(entry.d_name.ptr);
		if (!isCacheName(name))
			continue;
		stat_t metadata;
		if (fstatat(fd, entry.d_name.ptr, &metadata, AT_SYMLINK_NOFOLLOW) != 0) {
			if (errno != ENOENT)
				complete = false;
			continue;
		}
		if (!S_ISREG(metadata.st_mode) || metadata.st_size < 0)
			continue;
		const ownership = ownRecord(fd, entry.d_name.ptr, metadata);
		if (ownership == Ownership.ioError)
			complete = false;
		if (ownership != Ownership.owned)
			continue;
		auto candidate = candidateFor(name, metadata);
		if (removeCandidate(fd, candidate))
			++removed;
		else
			complete = false;
	}
}

/// Admission is read-only and bounded. It deliberately protects every
/// existing owned record (including other local media) rather than risking
/// eviction of an unseen record from the active document. Publication
/// repeats this check under its directory lock to close the race with other
/// jobs; the foreground never waits for a publisher.
private bool fitsWithoutEviction(DIR* stream, int fd, const(char)* replacing,
		CacheLimits limits, ulong additionalBytes, uint additionalEntries) nothrow @nogc
{
	if (additionalBytes > limits.maxBytes || additionalEntries > limits.maxEntries)
		return false;
	ulong bytes = additionalBytes;
	uint entries = additionalEntries;
	enum size_t maxScan = 65_536;
	size_t scanned;
	while (true) {
		errno = 0;
		auto item = readdir(stream);
		if (item is null)
			return errno == 0;
		if (scanned++ == maxScan)
			return false;
		if (!isCacheName(view(item.d_name.ptr)) || (replacing !is null
				&& strcmp(item.d_name.ptr, replacing) == 0))
			continue;
		stat_t metadata;
		if (fstatat(fd, item.d_name.ptr, &metadata, AT_SYMLINK_NOFOLLOW) != 0) {
			if (errno == ENOENT)
				continue;
			return false;
		}
		if (!S_ISREG(metadata.st_mode) || metadata.st_size < 0)
			continue;
		final switch (ownRecord(fd, item.d_name.ptr, metadata)) {
		case Ownership.other:
			continue;
		case Ownership.ioError:
			return false;
		case Ownership.owned:
			break;
		}
		const length = cast(ulong) metadata.st_size;
		if (entries >= limits.maxEntries || length > limits.maxBytes - bytes)
			return false;
		++entries;
		bytes += length;
	}
}

/// No writes or directory locks. A racing publisher can only make this
/// advisory check more conservative; the final admission is atomic.
bool cacheHasRoom(const(char)* directory, CacheLimits limits, ulong bytes, uint entries = 1) nothrow @nogc
{
	if (!validLimits(limits))
		return false;
	const fd = open(directory, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC);
	if (fd < 0)
		return false;
	auto stream = fdopendir(fd);
	if (stream is null) {
		close(fd);
		return false;
	}
	scope (exit)
		closedir(stream);
	return fitsWithoutEviction(stream, fd, null, limits, bytes, entries);
}

/// Enforce an adjusted limit even if the next document only has cache hits.
bool trimOwnedCache(const(char)* directory, CacheLimits limits) nothrow @nogc
{
	if (!validLimits(limits))
		return false;
	auto stream = lockedMaintenanceDirectory(directory);
	if (stream is null)
		return false;
	scope (exit)
		closedir(stream);
	const fd = dirfd(stream);
	return fd >= 0 && prune(stream, fd, null, 0, limits);
}

// Use a Linux directory advisory lock, without extra lock files on the
// reader. Only background cache publishers wait here; ordinary reads do not
// scan or lock the directory. If pruning fails after rename, the valid newly
// published cache entry is retained and the caller gets an explicit warning.
package bool publishAndPrune(const(char)* directory, const(char)* temporary,
		const(char)* target, ulong byteCount, CacheLimits limits, out bool pruned,
		bool preserveExisting = false) nothrow @nogc
{
	auto stream = opendir(directory);
	if (stream is null)
		return false;
	scope (exit)
		closedir(stream);
	const fd = dirfd(stream);
	if (fd < 0)
		return false;
	int lockResult;
	do {
		lockResult = flock(fd, LOCK_EX);
	}
	while (lockResult != 0 && errno == EINTR);
	if (lockResult != 0)
		return false;
	auto targetName = view(target);
	size_t start;
	foreach (i, c; targetName)
		if (c == '/')
			start = i + 1;
	// target's original NUL terminator remains present.
	if (preserveExisting) {
		// No other cache publisher can write while this lock is held.
		// Never replace an unrelated existing record via a speculative
		// hash collision; the explicit visible path may retry normally.
		stat_t existing;
		if (fstatat(fd, targetName.ptr + start, &existing,
				AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT)
			return false;
		if (!fitsWithoutEviction(stream, fd, null, limits, byteCount, 1))
			return false;
	}
	if (rename(temporary, target) != 0)
		return false;
	pruned = preserveExisting || prune(stream, fd, targetName.ptr + start, byteCount, limits);
	return true;
}

// Best-effort LRU touch only for a successfully validated hit. A minimum
// interval avoids repeated metadata writes on ordinary visible-page ticks.
// Touching the opened inode, not the pathname, cannot alter a symlink.
package void touchVerifiedHit(int fd, const ref stat_t metadata) nothrow @nogc
{
	timespec now;
	if (clock_gettime(CLOCK_REALTIME, &now) != 0)
		return;
	const last = mtimeSec(metadata);
	if (cast(long) now.tv_sec < last || cast(long) now.tv_sec - last < 5)
		return;
	timespec[2] times = [now, now];
	futimens(fd, times);
}
