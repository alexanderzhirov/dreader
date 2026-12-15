/// Explicit host-only loading of a bounded, local PBM module snapshot.
/// The realm itself receives only immutable source names and contents.
module pbengine.jsbridge.module_pack;

import pbengine.script : Interpreter, JsError, ErrorKind;
import pbengine.modules.types : ModulePackStats, ModulePackDiagnostic, ModulePackError;
import core.sys.posix.fcntl : open, O_RDONLY, O_NOFOLLOW, O_NONBLOCK, O_CLOEXEC;
import core.sys.posix.unistd : read, close;
import core.sys.posix.sys.stat : fstat, stat_t, S_ISREG;
import core.stdc.errno : errno, EINTR;
import std.string : toStringz, fromStringz;
import std.algorithm.searching : canFind;
import std.exception : assumeUnique;

private enum size_t maxPackBytes = 32 * 1024 * 1024;
private immutable ubyte[] magic = cast(immutable(ubyte)[]) "PBMOD01\n";

/// Precise local pack diagnostics are carried to worker logs without
/// exposing the filesystem to the interpreter.
final class NativeModulePackError : Exception {
	immutable ModulePackDiagnostic diagnostic;
	this(ModulePackError problem, string message, size_t offset = 0, uint index = 0)
	{
		diagnostic = ModulePackDiagnostic(problem, index, offset);
		super(message);
	}
}

private noreturn failure(ModulePackError problem, string message, size_t offset = 0, uint index = 0)
{
	throw new NativeModulePackError(problem, message, offset, index);
}

private immutable(ubyte)[] localPack(string path)
{
	if (!path.length || path[0] != '/')
		failure(ModulePackError.path, "absolute local module pack path required");
	const fd = open(path.toStringz, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0)
		failure(ModulePackError.file, "cannot open local module pack");
	scope (exit)
		close(fd);
	stat_t metadata;
	if (fstat(fd, &metadata) != 0 || !S_ISREG(metadata.st_mode))
		failure(ModulePackError.file, "invalid local module pack file");
	if (metadata.st_size < 12 || metadata.st_size > maxPackBytes)
		failure(ModulePackError.limit, "local module pack size limit");
	auto bytes = new ubyte[cast(size_t) metadata.st_size];
	for (size_t position; position < bytes.length;) {
		const count = read(fd, bytes.ptr + position, bytes.length - position);
		if (count < 0 && errno == EINTR)
			continue;
		if (count <= 0)
			failure(ModulePackError.file, "short local module pack read", position);
		position += cast(size_t) count;
	}
	ubyte extra;
	do {
		const count = read(fd, &extra, 1);
		if (count < 0 && errno == EINTR)
			continue;
		if (count != 0)
			failure(ModulePackError.file, "local module pack changed while reading", bytes.length);
		break;
	}
	while (true);
	if (fstat(fd, &metadata) != 0 || metadata.st_size != bytes.length)
		failure(ModulePackError.file, "local module pack changed while reading", bytes.length);
	// No mutable alias escapes the loader.
	return cast(immutable(ubyte)[]) bytes;
}

struct ModuleSource {
	string name, source;
}

/// Names and source strings are slices of one immutable GC-owned file
/// snapshot. No per-module duplicate buffer or filesystem resolver exists.
final class NativeModulePack {
	private immutable(ubyte)[] bytes;
	private ModuleSource[] entries;
	private size_t sources;

	this(const(char)* path)
	{
		this(path is null ? null : path.fromStringz.idup);
	}

	this(string path)
	{
		bytes = localPack(path);
		if (bytes[0 .. magic.length] != magic)
			failure(ModulePackError.format, "bad local module pack magic", magic.length);
		size_t position = magic.length;
		uint index;
		uint uint32()
		{
			if (bytes.length - position < 4)
				failure(ModulePackError.format, "truncated local module pack", position, index);
			const data = bytes[position .. position + 4];
			position += 4;
			return cast(uint) data[0] | cast(uint) data[1] << 8 | cast(
					uint) data[2] << 16 | cast(uint) data[3] << 24;
		}

		const count = uint32();
		if (!count || count > 256)
			failure(ModulePackError.limit, "local module pack entry count limit", position);
		entries.reserve(count);
		foreach (i; 0 .. count) {
			index = i;
			const nameBytes = uint32(), sourceBytes = uint32();
			if (!nameBytes || nameBytes > 1024 || !sourceBytes || sourceBytes > 16 * 1024 * 1024)
				failure(ModulePackError.limit,
						"local module pack entry length limit", position, index);
			if (nameBytes > bytes.length - position
					|| sourceBytes > bytes.length - position - nameBytes)
				failure(ModulePackError.format,
						"invalid local module pack entry length", position, index);
			auto name = cast(string) bytes[position .. position + nameBytes];
			position += nameBytes;
			auto source = cast(string) bytes[position .. position + sourceBytes];
			position += sourceBytes;
			entries ~= ModuleSource(name, source);
			sources += sourceBytes;
		}
		if (position != bytes.length)
			failure(ModulePackError.trailingBytes,
					"trailing local module pack bytes", position, count);
	}

	@property size_t moduleCount() const
	{
		return entries.length;
	}

	@property size_t sourceBytes() const
	{
		return sources;
	}

	@property size_t packBytes() const
	{
		return bytes.length;
	}

	const(ModuleSource)[] sourceEntries() const
	{
		return entries;
	}

	/// Statistics describe registered entries, not unrelated roots in a
	/// pinned, independently verified dependency subset.
	ModulePackStats stats(const(string)[] selection = null) const
	{
		ModulePackStats result;
		result.packBytes = bytes.length;
		foreach (ref entry; entries)
			if (selection is null || selection.canFind(entry.name)) {
				++result.modules;
				result.sourceBytes += entry.source.length;
			}
		return result;
	}

	void registerInto(Interpreter vm, string requiredEntry, const(string)[] selection = null)
	{
		bool found;
		// A generic pack is registered in its entirety. A subset is only
		// intended for an embedding-verified exact dependency closure.
		if (selection !is null) {
			foreach (name; selection) {
				bool present;
				foreach (ref entry; entries)
					if (entry.name == name) {
						present = true;
						break;
					}
				if (!present)
					failure(ModulePackError.registry, "selected local module missing");
			}
		}
		foreach (i, ref entry; entries) {
			if (selection !is null && !selection.canFind(entry.name))
				continue;
			try {
				// Copy selected slices off the full file snapshot so that
				// independent unused roots do not remain GC roots.
				if (selection !is null)
					vm.registerModule(assumeUnique(entry.name.dup), assumeUnique(entry.source.dup));
				else
					vm.registerModule(entry.name, entry.source);
			} catch (JsError error) {
				failure(error.kind == ErrorKind.resourceLimit ? ModulePackError.limit
						: ModulePackError.registry, error.msg,
						cast(size_t)(entry.source.ptr - cast(const(char)*) bytes.ptr), cast(uint) i);
			}
			if (entry.name == requiredEntry)
				found = true;
		}
		if (!found)
			failure(ModulePackError.format, "required local module pack entry missing",
					bytes.length, cast(uint) entries.length);
	}
}
