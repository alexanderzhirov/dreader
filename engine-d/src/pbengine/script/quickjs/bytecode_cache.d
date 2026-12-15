/// On-disk cache of compiled QuickJS module bytecode for the local packs.
///
/// A cold worker otherwise parses and compiles every pack module it imports
/// (about a third of a cold Mermaid render). The first compilation of each
/// module is written with the public `JS_WriteObject`; later processes read
/// it with `JS_ReadObject`. Nothing outside the reader's own cache directory
/// is read, and any mismatch (key, length, CRC32, QuickJS format version or
/// a non-module value) silently falls back to compiling the source and
/// rewriting the entry. Files are replaced atomically (temporary + rename).
///
/// The key covers the module name, its exact source bytes and the target
/// pointer size, so entries never cross packs, sources or architectures;
/// QuickJS rejects bytecode of another format version itself. The
/// directory is bounded: more than `maxEntries` files reset it.
///
/// A second, read-only directory may ship next to a pack (generated at
/// package time by `precompileModules` with the target worker): a fresh
/// install or a wiped cache then loads every pack module without compiling
/// it. It is consulted after the writable cache and is never written.
module pbengine.script.quickjs.bytecode_cache;
import pbengine.script.quickjs.abi;
import pbengine.script.quickjs.owned;
import std.digest.crc : crc32Of;
import core.stdc.stdio : snprintf;
import core.sys.posix.fcntl : open, O_RDONLY, O_WRONLY, O_CREAT, O_EXCL, O_CLOEXEC;
import core.sys.posix.unistd : read, write, close, unlink, getpid;
import core.sys.posix.stdio : rename;
import core.sys.posix.sys.stat : stat_t, fstat, mkdir, S_ISREG, S_ISDIR;
import core.sys.posix.dirent : DIR, opendir, readdir, closedir;

private enum ubyte[8] magic = ['P', 'B', 'Q', 'J', 'S', 'B', 'C', '1'];
private enum size_t headerBytes = 32;
private enum size_t maxEntries = 256;
private enum size_t maxPayloadBytes = 64 * 1024 * 1024;

/// Per-process cache directory chosen by the worker (empty: disabled).
private string directory;
/// Read-only bytecode shipped next to the pack (empty: none).
private string bundled;

/// Where the modules of this process came from.
struct ModuleCacheStats {
	size_t cached; // loaded from the writable cache
	size_t bundled; // loaded from the shipped read-only directory
	size_t compiled; // compiled from source
}

private ModuleCacheStats counters;
@property ModuleCacheStats moduleCacheStats() nothrow @nogc
{
	return counters;
}

/// Whether `path` (absolute) names an existing directory; with `create`
/// a missing last component is created first.
private bool directoryAt(const(char)[] path, bool create) nothrow @nogc
{
	if (!path.length || path[0] != '/' || path.length > 3000)
		return false;
	char[4096] z;
	z[0 .. path.length] = path[];
	z[path.length] = 0;
	if (create)
		mkdir(z.ptr, octal700);
	stat_t metadata;
	const fd = open(z.ptr, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		return false;
	scope (exit)
		close(fd);
	return fstat(fd, &metadata) == 0 && S_ISDIR(metadata.st_mode);
}

/// Uses `path` (absolute, created if missing) for compiled module bytecode
/// in this process. Returns false and leaves the cache disabled otherwise.
bool useBytecodeDirectory(const(char)[] path) nothrow
{
	directory = null;
	if (!directoryAt(path, true))
		return false;
	try
		directory = path.idup;
	catch (Exception)
		return false;
	return true;
}
/// Also loads compiled modules from `path` (absolute, existing, read-only),
/// the bytecode shipped with a pack. False when there is none.
bool useBundledBytecode(const(char)[] path) nothrow
{
	bundled = null;
	if (!directoryAt(path, false))
		return false;
	try
		bundled = path.idup;
	catch (Exception)
		return false;
	return true;
}

private enum uint octal700 = 448;

@property bool bytecodeCacheEnabled() nothrow @nogc
{
	return directory.length != 0;
}

private ulong fnv(const(ubyte)[] bytes, ulong hash) pure nothrow @nogc
{
	foreach (b; bytes) {
		hash ^= b;
		hash *= 0x100000001B3;
	}
	return hash;
}

private ulong entryKey(const(char)[] name, const(char)[] source) pure nothrow @nogc
{
	ulong hash = 0xCBF29CE484222325;
	hash = fnv(cast(const(ubyte)[]) name, hash);
	static immutable ubyte[2] target = [0, cast(ubyte)(void*).sizeof];
	hash = fnv(target[], hash);
	return fnv(cast(const(ubyte)[]) source, hash);
}

private void putLe(ubyte[] target, ulong value) pure nothrow @nogc
{
	foreach (i, ref b; target)
		b = cast(ubyte)(value >> (8 * i));
}

private ulong getLe(const(ubyte)[] source) pure nothrow @nogc
{
	ulong value;
	foreach (i, b; source)
		value |= cast(ulong) b << (8 * i);
	return value;
}

private bool entryPath(const(char)[] dir, ulong key, char[] buffer, out const(char)* path) nothrow @nogc
{
	const n = snprintf(buffer.ptr, buffer.length, "%.*s/%016llx.qbc",
			cast(int) dir.length, dir.ptr, key);
	if (n <= 0 || n >= buffer.length)
		return false;
	path = buffer.ptr;
	return true;
}

private bool readAll(int fd, ubyte[] target) nothrow @nogc
{
	size_t done;
	while (done < target.length) {
		const n = read(fd, target.ptr + done, target.length - done);
		if (n <= 0)
			return false;
		done += n;
	}
	return true;
}

private bool writeAll(int fd, const(ubyte)[] source) nothrow @nogc
{
	size_t done;
	while (done < source.length) {
		const n = write(fd, source.ptr + done, source.length - done);
		if (n <= 0)
			return false;
		done += n;
	}
	return true;
}

/// A compiled module for (`name`, `source`), or false (caller compiles):
/// the writable cache first, then the bytecode shipped with the pack.
bool loadCompiledModule(JSContext* ctx, const(char)[] name,
		const(char)[] source, out JSValue compiled) nothrow
{
	const key = entryKey(name, source);
	if (directory.length && loadEntry(ctx, directory, key, source, compiled)) {
		++counters.cached;
		return true;
	}
	if (bundled.length && loadEntry(ctx, bundled, key, source, compiled)) {
		++counters.bundled;
		return true;
	}
	return false;
}

private bool loadEntry(JSContext* ctx, const(char)[] dir, ulong key,
		const(char)[] source, out JSValue compiled) nothrow
{
	char[4096] buffer;
	const(char)* path;
	if (!entryPath(dir, key, buffer[], path))
		return false;
	const fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		return false;
	scope (exit)
		close(fd);
	stat_t metadata;
	if (fstat(fd, &metadata) != 0 || !S_ISREG(metadata.st_mode)
			|| metadata.st_size < headerBytes || metadata.st_size - headerBytes > maxPayloadBytes)
		return false;
	ubyte[headerBytes] header;
	if (!readAll(fd, header[]))
		return false;
	const length = cast(size_t) getLe(header[24 .. 28]);
	if (header[0 .. 8] != magic || getLe(header[8 .. 16]) != key
			|| getLe(header[16 .. 24]) != source.length || length != metadata.st_size - headerBytes)
		return false;
	ubyte[] payload;
	try
		payload = new ubyte[length];
	catch (Exception)
		return false;
	if (!readAll(fd, payload) || getLe(crc32Of(payload)[]) != getLe(header[28 .. 32]))
		return false;
	auto value = JS_ReadObject(ctx, payload.ptr, payload.length, readObjBytecode);
	if (isException(value)) {
		freeRaw(ctx, JS_GetException(ctx)); // stale format: compile instead
		return false;
	}
	if (rawTag(value) != Tag.moduleValue) {
		freeRaw(ctx, value);
		return false;
	}
	compiled = value;
	return true;
}

/// Removes every entry when the directory holds more than `maxEntries`.
private void bound() nothrow @nogc
{
	char[4096] z;
	if (directory.length + 1 >= z.length)
		return;
	z[0 .. directory.length] = directory[];
	z[directory.length] = 0;
	auto stream = opendir(z.ptr);
	if (stream is null)
		return;
	size_t count;
	for (auto entry = readdir(stream); entry !is null; entry = readdir(stream))
		if (entry.d_name[0] != '.')
			++count;
	closedir(stream);
	if (count <= maxEntries)
		return;
	stream = opendir(z.ptr);
	if (stream is null)
		return;
	scope (exit)
		closedir(stream);
	char[4096] file;
	for (auto entry = readdir(stream); entry !is null; entry = readdir(stream)) {
		if (entry.d_name[0] == '.')
			continue;
		const n = snprintf(file.ptr, file.length, "%s/%s", z.ptr, entry.d_name.ptr);
		if (n > 0 && n < file.length)
			unlink(file.ptr);
	}
}

/// Stores a freshly compiled (not yet evaluated) module. Failures only
/// mean the next process compiles again.
void storeCompiledModule(JSContext* ctx, const(char)[] name, const(char)[] source, JSValue compiled) nothrow
{
	++counters.compiled;
	if (!bytecodeCacheEnabled || rawTag(compiled) != Tag.moduleValue)
		return;
	bound();
	size_t written;
	writeEntry(ctx, directory, name, source, compiled, written);
}

/// Writes one compiled module as an entry of `dir`; `written` is its size.
private bool writeEntry(JSContext* ctx, const(char)[] dir, const(char)[] name,
		const(char)[] source, JSValue compiled, out size_t written) nothrow
{
	size_t size;
	auto bytes = JS_WriteObject(ctx, &size, compiled, writeObjBytecode);
	if (bytes is null) {
		freeRaw(ctx, JS_GetException(ctx));
		return false;
	}
	scope (exit)
		js_free(ctx, bytes);
	if (!size || size > maxPayloadBytes)
		return false;
	const payload = bytes[0 .. size];
	const key = entryKey(name, source);
	ubyte[headerBytes] header;
	header[0 .. 8] = magic[];
	putLe(header[8 .. 16], key);
	putLe(header[16 .. 24], source.length);
	putLe(header[24 .. 28], size);
	header[28 .. 32] = crc32Of(payload)[];
	char[4096] finalBuffer, temporary;
	const(char)* path;
	if (!entryPath(dir, key, finalBuffer[], path))
		return false;
	const n = snprintf(temporary.ptr, temporary.length, "%s.%d.tmp", path, cast(int) getpid());
	if (n <= 0 || n >= temporary.length)
		return false;
	const fd = open(temporary.ptr, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, octal600);
	if (fd < 0)
		return false;
	const ok = writeAll(fd, header[]) && writeAll(fd, payload);
	if (close(fd) != 0 || !ok || rename(temporary.ptr, path) != 0) {
		unlink(temporary.ptr);
		return false;
	}
	written = headerBytes + size;
	return true;
}

private enum uint octal600 = 384;

/// Compiles module sources into entries of `outDirectory` (created if
/// missing) without linking or running them: the package-time generator of
/// the read-only bytecode shipped next to a pack. Same key and format as
/// the runtime cache, so it must run in a process of the target build (the
/// key includes the pointer size); nothing is bounded or evicted.
///
/// QuickJS resolves a module's imports while compiling it, so the modules
/// are compiled through a loader over the given sources, exactly as the
/// runtime loader (modules.d) compiles a cache miss: the entries carry the
/// same normalized names it will look up.
bool precompileModules(const(char)[] outDirectory, scope const(string)[] names,
		scope const(string)[] sources, out size_t modules, out size_t bytes, out string error) nothrow
{
	if (names.length != sources.length) {
		error = "module names and sources differ";
		return false;
	}
	if (!directoryAt(outDirectory, true)) {
		error = "cannot create the output directory";
		return false;
	}
	Precompilation state;
	state.outDirectory = outDirectory;
	try
		foreach (i, name; names)
			state.sources[name] = sources[i];
			catch (Exception) {
				error = "module table";
				return false;
			}
	auto runtime = JS_NewRuntime();
	if (runtime is null) {
		error = "cannot create a QuickJS runtime";
		return false;
	}
	scope (exit)
		JS_FreeRuntime(runtime);
	JS_SetModuleLoaderFunc2(runtime, null, &precompileLoader, null, &state);
	auto ctx = JS_NewContext(runtime);
	if (ctx is null) {
		error = "cannot create a QuickJS context";
		return false;
	}
	scope (exit)
		JS_FreeContext(ctx);
	foreach (name; names) {
		if (name in state.done)
			continue; // already compiled as an import
		if (compileForPack(ctx, state, name) !is null)
			continue;
		auto thrown = Owned(ctx, JS_GetException(ctx));
		size_t length;
		const(char)* text = JS_ToCStringLen2(ctx, &length, thrown.value, 0);
		try
			error = "QuickJS cannot compile pack module " ~ name ~ ": " ~ (text is null
					? "unknown error" : text[0 .. length].idup);
		catch (Exception)
			error = "QuickJS cannot compile a pack module";
		if (text !is null)
			JS_FreeCString(ctx, text);
		return false;
	}
	modules = state.modules;
	bytes = state.bytes;
	return true;
}

private struct Precompilation {
	const(char)[] outDirectory;
	string[string] sources;
	bool[string] done;
	size_t modules, bytes;
}

/// Compiles `name` from the pack (its imports through the loader) and
/// writes its entry; null leaves a pending QuickJS exception.
private JSModuleDef* compileForPack(JSContext* ctx, ref Precompilation state, string name) nothrow
{
	import std.string : toStringz;

	auto source = name in state.sources;
	if (source is null) {
		JS_ThrowReferenceError(ctx, "Module is not in the local pack");
		return null;
	}
	try
		state.done[name] = true;
	catch (Exception) {
		JS_ThrowTypeError(ctx, "module table");
		return null;
	}
	auto compiled = Owned(ctx, JS_Eval(ctx, (*source).toStringz,
			source.length, name.toStringz, evalModule | evalCompileOnly));
	if (isException(compiled.value))
		return null;
	size_t written;
	if (rawTag(compiled.value) != Tag.moduleValue || !writeEntry(ctx,
			state.outDirectory, name, *source, compiled.value, written)) {
		JS_ThrowTypeError(ctx, "cannot write module bytecode");
		return null;
	}
	++state.modules;
	state.bytes += written;
	// The context's module table keeps the module; this reference is free.
	return cast(JSModuleDef*) pointer(compiled.value);
}

private extern (C) JSModuleDef* precompileLoader(JSContext* ctx,
		const(char)* filename, void* opaque, JSValue attributes) nothrow
{
	import std.string : fromStringz;

	try
		return compileForPack(ctx, *cast(Precompilation*) opaque, filename.fromStringz.idup);
	catch (Throwable) {
		JS_ThrowTypeError(ctx, "Local module precompile failure");
		return null;
	}
}
