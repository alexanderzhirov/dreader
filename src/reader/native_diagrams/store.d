/// Physical content-addressed cache record storage. Atomic publication and
/// exact source/identity/checksum validation are unchanged.
module reader.native_diagrams.store;

import reader.native_diagrams.record;
import reader.native_diagrams.io;
import reader.native_diagrams.eviction : CacheLimits, validLimits,
	publishAndPrune, touchVerifiedHit;
import core.stdc.errno : errno, ENOENT, ELOOP;
import core.sys.posix.fcntl : open, O_RDONLY, O_NOFOLLOW, O_NONBLOCK, O_CLOEXEC;
import core.sys.posix.sys.stat : stat_t, stat, fstat, S_ISDIR, S_ISREG;
import core.sys.posix.stdlib : mkstemp;
import core.sys.posix.unistd : close, unlink, fsync, read;

import reader.native_diagrams.record_data : CacheStatus, SvgData;
import std.array : uninitializedArray;
import core.exception : OutOfMemoryError;

/// Owns a configured directory and shared retention policy. Each caller
/// supplies its exact identity fingerprint as a bounded borrowed slice.
/// Instances are lane/thread-confined; interprocess publication remains
/// serialized by the directory lock.
final class CacheRecordStore {
	private string cacheDirectory;
	private const(char)* reason;
	private CacheLimits retention;
	private bool evictionComplete = true;
nothrow:
	@nogc bool configured() const
	{
		return cacheDirectory.length != 0;
	}

	@nogc const(char)* directory() const
	{
		return cacheDirectory.ptr;
	}

	@nogc const(char)* error() const
	{
		return reason is null ? "" : reason;
	}

	@nogc bool lastEvictionComplete() const
	{
		return evictionComplete;
	}

	@nogc CacheLimits limits() const
	{
		return retention;
	}

	bool configure(const(char)* absoluteDir, CacheLimits limits = CacheLimits.init)
	{
		reason = null;
		cacheDirectory = null;
		evictionComplete = true;
		if (!absolute(absoluteDir) || !validLimits(limits))
			return fail("Invalid native cache configuration");
		size_t length;
		while (length <= pathLimit - 80 && absoluteDir[length])
			++length;
		if (length > pathLimit - 80)
			return fail("Invalid cache path");
		auto path = absoluteDir[0 .. length];
		while (path.length > 1 && path[$ - 1] == '/')
			path = path[0 .. $ - 1];
		// Keep a single NUL-terminated immutable path; no per-lookup copy,
		// allocation or stat call is necessary.
		auto owned = path.idup ~ "\0";
		stat_t metadata;
		if (stat(owned.ptr, &metadata) != 0 || !S_ISDIR(metadata.st_mode))
			return fail("Native cache directory does not exist or is not a directory");
		cacheDirectory = owned;
		retention = limits;
		return true;
	}

	@nogc private bool fail(const(char)* message)
	{
		reason = message;
		return false;
	}

	@nogc private bool sourceValid(const(char)[] identity, const(char)[] source) const
	{
		return configured() && identity.length && identity.length <= maxVersionBytes
			&& source.length && source.length <= maxDiagramSourceBytes;
	}

	@nogc bool pathFor(const(char)[] identity, const(char)[] source, char[] output) const
	{
		if (!sourceValid(identity, source))
			return false;
		char[cacheNameLength] name;
		makeCacheName(cacheKey(identity, source), name);
		return makePath(output, directory(), name);
	}

	@nogc private CacheStatus readStatus(ReadStatus status)
	{
		if (status == ReadStatus.ioError) {
			reason = "Cannot read native diagram cache";
			return CacheStatus.ioError;
		}
		reason = "Truncated native diagram cache";
		return CacheStatus.invalid;
	}

	// Geometry-only lookups still validate the record, but do not
	// promote an offscreen object or write cache access metadata.
	CacheStatus load(const(char)[] identity, const(char)[] source,
			ref SvgData result, bool touch = true)
	{
		result.clear();
		reason = null;
		char[pathLimit] path;
		if (!pathFor(identity, source, path[])) {
			reason = "Invalid diagram cache key";
			return CacheStatus.invalid;
		}
		const fd = open(path.ptr, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
		if (fd < 0) {
			if (errno == ENOENT)
				return CacheStatus.miss;
			reason = "Cannot open native diagram cache";
			return errno == ELOOP ? CacheStatus.invalid : CacheStatus.ioError;
		}
		scope (exit)
			close(fd);
		stat_t metadata;
		if (fstat(fd, &metadata) != 0) {
			reason = "Cannot stat native diagram cache";
			return CacheStatus.ioError;
		}
		if (!S_ISREG(metadata.st_mode) || metadata.st_size < recordLength
				|| cast(ulong) metadata.st_size > recordLength + maxVersionBytes
				+ maxDiagramSourceBytes + maxDiagramSvgBytes) {
			reason = "Invalid native diagram cache size or file type";
			return CacheStatus.invalid;
		}
		char[recordLength] bytes;
		auto status = readAll(fd, bytes[]);
		if (status != ReadStatus.complete)
			return readStatus(status);
		RecordHeader h;
		if (!parseHeader(bytes, h)
				|| cast(ulong) metadata.st_size != recordLength + cast(
					ulong) h.versionBytes + h.sourceBytes + h.svgBytes) {
			reason = "Invalid native diagram cache header";
			return CacheStatus.invalid;
		}
		// A valid record for another source/identity means a hash collision,
		// never a cache hit; the next successful render may replace it.
		if (h.versionBytes != identity.length || h.sourceBytes != source.length)
			return CacheStatus.miss;
		bool same;
		status = compareFile(fd, identity, same);
		if (status != ReadStatus.complete)
			return readStatus(status);
		if (!same)
			return CacheStatus.miss;
		status = compareFile(fd, source, same);
		if (status != ReadStatus.complete)
			return readStatus(status);
		if (!same)
			return CacheStatus.miss;

		char[] payload;
		try
			payload = uninitializedArray!(char[])(cast(size_t) h.svgBytes + 1);
		catch (OutOfMemoryError) {
			reason = "Cannot allocate cached SVG";
			return CacheStatus.ioError;
		}
		status = readAll(fd, payload[0 .. h.svgBytes]);
		if (status != ReadStatus.complete)
			return readStatus(status);
		// File length was checked before reading; reject any appended byte
		// from an in-place writer as well (normal writers only rename).
		char[1] extra;
		status = readAll(fd, extra[]);
		if (status == ReadStatus.ioError)
			return readStatus(status);
		if (status == ReadStatus.complete || checksum(identity, source,
				payload[0 .. h.svgBytes]) != h.checksumValue) {
			reason = "Native diagram cache checksum mismatch";
			return CacheStatus.invalid;
		}
		payload[h.svgBytes] = 0;
		// Fresh array and synchronous fd read: transfer sole mutable
		// ownership into an immutable GC-owned payload without a copy.
		result.accept(cast(immutable(char)[]) payload);
		if (touch)
			touchVerifiedHit(fd, metadata);
		return CacheStatus.hit;
	}

	@nogc bool store(const(char)[] identity, const(char)[] source,
			const(char)[] svg, bool preserveExisting = false)
	{
		reason = null;
		evictionComplete = true;
		if (!sourceValid(identity, source) || !svg.length || svg.length > maxDiagramSvgBytes)
			return fail("Invalid source or cached SVG length");
		const recordBytes = cast(ulong) recordLength + identity.length + source.length + svg.length;
		if (recordBytes > retention.maxBytes)
			return fail("Diagram record exceeds total cache byte budget");
		char[pathLimit] target, temporary;
		if (!pathFor(identity, source, target[]) || !makePath(temporary[],
				directory(), ".native-write-XXXXXX"))
			return fail("Native diagram cache path is too long");
		auto fd = mkstemp(temporary.ptr);
		if (fd < 0)
			return fail("Cannot create native diagram cache temporary");
		scope (exit) {
			if (fd >= 0)
				close(fd);
			unlink(temporary.ptr);
		}
		char[recordLength] header;
		makeHeader(RecordHeader(cast(uint) identity.length, cast(uint) source.length,
				cast(uint) svg.length, checksum(identity, source, svg)), header);
		if (!writeAll(fd, header[]) || !writeAll(fd, identity)
				|| !writeAll(fd, source) || !writeAll(fd, svg) || fsync(fd) != 0)
			return fail("Cannot write native diagram cache");
		const closed = close(fd) == 0;
		fd = -1;
		if (!closed || !publishAndPrune(directory(), temporary.ptr, target.ptr,
				recordBytes, retention, evictionComplete, preserveExisting))
			return fail(preserveExisting
					? "Cannot publish speculative diagram without evicting cache"
					: "Cannot publish native diagram cache");
		if (!evictionComplete)
			reason = "Native diagram cache published; eviction incomplete";
		return true;
	}
}
