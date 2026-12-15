/// Read exactly one bounded regular local source file without following
/// links. The short-lived worker owns an immutable GC array, not a C heap
/// allocation. Its fd has explicit deterministic lifetime.
module reader.native_diagrams.worker_source;

import reader.native_diagrams.record : maxDiagramSourceBytes;
import core.stdc.errno : errno, EINTR;
import core.sys.posix.fcntl : open, O_RDONLY, O_NOFOLLOW, O_NONBLOCK, O_CLOEXEC;
import core.sys.posix.sys.stat : stat_t, fstat, S_ISREG;
import core.sys.posix.unistd : read, close;
import core.exception : OutOfMemoryError;
import std.array : uninitializedArray;

final class WorkerSource {
	private immutable(char)[] bytes;

	nothrow @nogc const(char)[] text() const
	{
		return bytes;
	}

	nothrow @nogc void clear()
	{
		bytes = null;
	}

	nothrow bool load(const(char)* path)
	{
		clear();
		if (path is null || path[0] != '/')
			return false;
		const fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
		if (fd < 0)
			return false;
		scope (exit)
			close(fd);
		stat_t info;
		if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode)
				|| info.st_size <= 0 || cast(ulong) info.st_size > maxDiagramSourceBytes)
			return false;
		const size = cast(size_t) info.st_size;
		char[] memory;
		try
			memory = uninitializedArray!(char[])(size);
		catch (OutOfMemoryError)
			return false;
		size_t used;
		while (used < size) {
			const n = read(fd, memory.ptr + used, size - used);
			if (n < 0) {
				if (errno == EINTR)
					continue;
				return false;
			}
			if (!n)
				return false;
			used += cast(size_t) n;
		}
		char extra;
		auto n = read(fd, &extra, 1);
		while (n < 0 && errno == EINTR)
			n = read(fd, &extra, 1);
		if (n != 0)
			return false;
		bytes = cast(immutable(char)[]) memory;
		return true;
	}
}
