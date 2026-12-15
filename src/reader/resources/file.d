// Owning descriptor and bounded read buffers. No paths or network here.
module reader.resources.file;

import core.exception : OutOfMemoryError;
import core.stdc.errno : errno, EINTR;
import core.sys.posix.sys.stat : stat_t, fstat, S_ISREG;
import core.sys.posix.unistd : closeFd = close, pread;
import std.algorithm.comparison : min;

enum size_t maxLocalResourceBytes = 16 * 1024 * 1024;
enum ResourceStatus : ubyte {
	ok,
	blocked,
	missing,
	invalid,
	limit,
	ioError,
	allocation,
	changed
}

struct ResourceIdentity {
	ulong device, inode, size;
	long seconds, nanoseconds;
}

private ResourceIdentity identityOf(const ref stat_t metadata) nothrow @nogc
{
	long seconds, nanoseconds;
	static if (__traits(hasMember, stat_t, "st_mtim")) {
		seconds = cast(long) metadata.st_mtim.tv_sec;
		nanoseconds = cast(long) metadata.st_mtim.tv_nsec;
	} else {
		seconds = cast(long) metadata.st_mtime;
		static if (__traits(hasMember, stat_t, "st_mtimensec"))
			nanoseconds = cast(long) metadata.st_mtimensec;
	}
	return ResourceIdentity(cast(ulong) metadata.st_dev, cast(ulong) metadata.st_ino,
			cast(ulong) metadata.st_size, seconds, nanoseconds);
}

bool sameResource(const ref ResourceIdentity a, const ref ResourceIdentity b) pure nothrow @nogc @safe
{
	return a.device == b.device && a.inode == b.inode && a.size == b.size
		&& a.seconds == b.seconds && a.nanoseconds == b.nanoseconds;
}

/// Immutable borrowed views keep their GC backing alive after another read.
struct ResourceBytes {
	private ubyte[] buffer;
nothrow @nogc:
	void clear()
	{
		buffer = null;
	}

	const(ubyte)[] bytes() const
	{
		return buffer;
	}
}

struct ResourceFile {
	private int descriptor = -1;
	private ResourceIdentity snapshot;
	@disable this(this);
	~this() nothrow @nogc
	{
		close();
	}

nothrow:
	bool valid() const @nogc
	{
		return descriptor >= 0;
	}

	size_t size() const @nogc
	{
		return valid() ? cast(size_t) snapshot.size : 0;
	}

	ResourceIdentity identity() const @nogc
	{
		return snapshot;
	}

	void close() @nogc
	{
		if (descriptor >= 0)
			closeFd(descriptor);
		descriptor = -1;
		snapshot = ResourceIdentity.init;
	}

	package ResourceStatus adopt(int fd) @nogc
	{
		close();
		if (fd < 0)
			return ResourceStatus.ioError;
		descriptor = fd;
		stat_t metadata;
		if (fstat(fd, &metadata) != 0) {
			close();
			return ResourceStatus.ioError;
		}
		if (!S_ISREG(metadata.st_mode)) {
			close();
			return ResourceStatus.blocked;
		}
		if (metadata.st_size <= 0) {
			close();
			return ResourceStatus.invalid;
		}
		if (cast(ulong) metadata.st_size > maxLocalResourceBytes) {
			close();
			return ResourceStatus.limit;
		}
		snapshot = identityOf(metadata);
		return ResourceStatus.ok;
	}

	ResourceStatus readPrefix(size_t maximum, ref ResourceBytes result)
	{
		result.clear();
		if (!valid() || !maximum)
			return ResourceStatus.invalid;
		const bytes = min(size(), maximum);
		ubyte[] buffer;
		try {
			buffer = new ubyte[bytes];
		} catch (OutOfMemoryError) {
			return ResourceStatus.allocation;
		}
		size_t used;
		while (used < bytes) {
			const n = pread(descriptor, buffer.ptr + used, bytes - used, cast(long) used);
			if (n < 0) {
				if (errno == EINTR)
					continue;
				return ResourceStatus.ioError;
			}
			if (!n)
				return ResourceStatus.changed;
			used += cast(size_t) n;
		}
		stat_t metadata;
		if (fstat(descriptor, &metadata) != 0)
			return ResourceStatus.ioError;
		if (!S_ISREG(metadata.st_mode) || metadata.st_size <= 0)
			return ResourceStatus.changed;
		const after = identityOf(metadata);
		if (!sameResource(snapshot, after))
			return ResourceStatus.changed;
		result.buffer = buffer;
		return ResourceStatus.ok;
	}

	ResourceStatus readAll(ref ResourceBytes result)
	{
		return readPrefix(size(), result);
	}
}
