/// Local packed ECMAScript resources. The pack has no executable filesystem
/// resolver: only the already validated module names are registered in JsVm.
module pbengine.modules.pack;

import pbengine.js : JsVm;
import core.stdc.stdio : FILE, fread, fgetc, ferror, fclose, fseek, SEEK_CUR, EOF;
import core.sys.posix.stdio : fdopen;
import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcmp;
import core.sys.posix.fcntl : open, O_RDONLY, O_NOFOLLOW, O_NONBLOCK, O_CLOEXEC;
import core.sys.posix.unistd : close;
import core.sys.posix.sys.stat : stat_t, fstat, S_ISREG;

public import pbengine.modules.types;

package struct Reader {
	FILE* file;
	int fd;
	size_t remaining, position;
nothrow @nogc:
	bool read(void* bytes, size_t count)
	{
		if (count > remaining)
			return false;
		if (count && fread(bytes, 1, count, file) != count)
			return false;
		remaining -= count;
		position += count;
		return true;
	}

	bool skip(size_t n)
	{
		// Pack lengths are bounded to 32 MiB; even a 32-bit C long
		// can safely represent every relative seek.
		if (n > remaining || fseek(file, cast(int) n, SEEK_CUR) != 0)
			return false;
		remaining -= n;
		position += n;
		return true;
	}

	bool complete()
	{
		stat_t st;
		return !remaining && fgetc(file) == EOF && !ferror(file) && fstat(fd,
				&st) == 0 && S_ISREG(st.st_mode) && st.st_size == position;
	}

	bool readU32(out uint value)
	{
		ubyte[4] b;
		if (!read(b.ptr, b.length))
			return false;
		value = cast(uint) b[0] | cast(uint) b[1] << 8 | cast(uint) b[2] << 16 | cast(uint) b[3] << 24;
		return true;
	}
}

package bool fail(ref ModulePackDiagnostic d, ModulePackError problem, size_t offset, uint index = 0) @nogc nothrow
{
	d = ModulePackDiagnostic(problem, index, offset);
	return false;
}

package bool openPackReader(const(char)* path, out Reader r, out ModulePackDiagnostic diagnostic) @nogc nothrow
{
	if (path is null || path[0] != '/')
		return fail(diagnostic, ModulePackError.path, 0);
	const fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0)
		return fail(diagnostic, ModulePackError.file, 0);
	stat_t st;
	if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
		close(fd);
		return fail(diagnostic, ModulePackError.file, 0);
	}
	if (st.st_size < 12 || st.st_size > maxPackBytes) {
		close(fd);
		return fail(diagnostic, ModulePackError.limit, 0);
	}
	auto file = fdopen(fd, "rb");
	if (file is null) {
		close(fd);
		return fail(diagnostic, ModulePackError.file, 0);
	}
	r = Reader(file, fd, cast(size_t) st.st_size, 0);
	return true;
}

/// Streaming reader bounds every entry and total file size. addModule copies
/// both names and sources. If registration fails, the caller must discard
/// the VM (its registry may contain the successfully read prefix).
bool registerModulePack(JsVm vm, const(char)* path, out ModulePackStats stats,
		out ModulePackDiagnostic diagnostic, const(char)[] requiredEntry) @nogc nothrow
{
	if (!requiredEntry.length || requiredEntry.length > maxModuleName)
		return fail(diagnostic, ModulePackError.format, 0);
	if (!vm.isOpen || vm.registeredModules)
		return fail(diagnostic, ModulePackError.registry, 0);
	Reader r;
	if (!openPackReader(path, r, diagnostic))
		return false;
	scope (exit)
		fclose(r.file);
	char[8] magic;
	uint count;
	if (!r.read(magic.ptr, magic.length) || memcmp(magic.ptr, "PBMOD01\n".ptr,
			8) != 0 || !r.readU32(count))
		return fail(diagnostic, ModulePackError.format, r.position);
	if (!count || count > maxPackModules)
		return fail(diagnostic, ModulePackError.limit, r.position);
	bool entryFound;
	foreach (uint i; 0 .. count) {
		uint nameLength, sourceLength;
		if (!r.readU32(nameLength) || !r.readU32(sourceLength))
			return fail(diagnostic, ModulePackError.format, r.position, i);
		if (!nameLength || nameLength > maxModuleName || !sourceLength
				|| sourceLength > maxModuleBytes)
			return fail(diagnostic, ModulePackError.limit, r.position, i);
		if (nameLength > r.remaining || sourceLength > r.remaining - nameLength)
			return fail(diagnostic, ModulePackError.format, r.position, i);
		char[1024] name;
		if (!r.read(name.ptr, nameLength))
			return fail(diagnostic, ModulePackError.format, r.position, i);
		auto source = cast(char*) malloc(sourceLength);
		if (source is null)
			return fail(diagnostic, ModulePackError.allocation, r.position, i);
		scope (exit)
			free(source);
		if (!r.read(source, sourceLength))
			return fail(diagnostic, ModulePackError.format, r.position, i);
		if (!vm.addModule(name[0 .. nameLength], source[0 .. sourceLength]))
			return fail(diagnostic, ModulePackError.registry, r.position, i);
		if (nameLength == requiredEntry.length && memcmp(name.ptr,
				requiredEntry.ptr, nameLength) == 0)
			entryFound = true;
		++stats.modules;
		stats.sourceBytes += sourceLength;
	}
	if (!r.complete())
		return fail(diagnostic, ModulePackError.trailingBytes, r.position, count);
	if (!entryFound)
		return fail(diagnostic, ModulePackError.format, r.position, count);
	stats.packBytes = r.position;
	return true;
}
