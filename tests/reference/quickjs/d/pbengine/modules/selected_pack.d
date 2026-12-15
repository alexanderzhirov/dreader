// Verified subset of a pinned local module pack. Unknown or changed layouts
// retain the full parser path; only the built-in, exact dependency closure
// can omit independent roots from the source registry.
module pbengine.modules.selected_pack;

import pbengine.js : JsVm;
import pbengine.modules.pack : Reader, openPackReader, fail, ModulePackDiagnostic,
	ModulePackStats, ModulePackError, maxModuleName, maxModuleBytes;
import core.stdc.stdio : fclose;
import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcmp;
import std.digest.sha : SHA256;

package(pbengine) struct KnownModule {
	string name;
	uint sourceBytes;
	ubyte[32] sourceSha256;
	bool selected;
}

package(pbengine) enum KnownPackResult : ubyte {
	applied,
	mismatch,
	failed
}

private struct StagedSource {
	char* bytes;
}

/// The caller describes the exact installed sequence of module names and
/// source lengths, and the SHA-256 of each selected module. Mismatches never
/// partially mutate the VM, so callers can then register the generic pack.
/// No JS-triggered filesystem loads or bytecode are introduced.
package(pbengine) KnownPackResult tryKnownModuleSubset(JsVm vm, const(char)* path,
		const(KnownModule)[] layout, out ModulePackStats stats, out ModulePackDiagnostic diagnostic) @nogc nothrow
{
	enum maxKnownModules = 32;
	if (!vm.isOpen || vm.registeredModules || !layout.length || layout.length > maxKnownModules) {
		fail(diagnostic, ModulePackError.registry, 0);
		return KnownPackResult.failed;
	}
	bool hasSelection;
	foreach (i, ref item; layout) {
		hasSelection |= item.selected;
		foreach (ref previous; layout[0 .. i])
			if (previous.name == item.name) {
				fail(diagnostic, ModulePackError.registry, 0, cast(uint) i);
				return KnownPackResult.failed;
			}
	}
	if (!hasSelection) {
		fail(diagnostic, ModulePackError.registry, 0);
		return KnownPackResult.failed;
	}
	Reader r;
	if (!openPackReader(path, r, diagnostic))
		return KnownPackResult.failed;
	scope (exit)
		fclose(r.file);

	uint count;
	char[8] magic;
	if (!r.read(magic.ptr, magic.length) || memcmp(magic.ptr, "PBMOD01\n".ptr,
			8) != 0 || !r.readU32(count) || count != layout.length)
		return KnownPackResult.mismatch;

	// Small C-boundary scratch buffers are staged only for requested sources.
	// JsVm still owns immutable copies, precisely as in the generic reader.
	StagedSource[maxKnownModules] staged;
	scope (exit)
		foreach (ref source; staged[0 .. layout.length])
			free(source.bytes);
	foreach (i, ref item; layout) {
		uint nameBytes, sourceBytes;
		if (!r.readU32(nameBytes) || !r.readU32(sourceBytes)
				|| nameBytes != item.name.length || sourceBytes != item.sourceBytes
				|| !nameBytes || nameBytes > maxModuleName
				|| !sourceBytes || sourceBytes > maxModuleBytes
				|| nameBytes > r.remaining || sourceBytes > r.remaining - nameBytes)
			return KnownPackResult.mismatch;
		char[maxModuleName] name = void;
		if (!r.read(name.ptr, nameBytes) || memcmp(name.ptr, item.name.ptr, nameBytes) != 0)
			return KnownPackResult.mismatch;
		if (item.selected) {
			auto source = cast(char*) malloc(sourceBytes);
			if (source is null) {
				fail(diagnostic, ModulePackError.allocation, r.position, cast(uint) i);
				return KnownPackResult.failed;
			}
			staged[i].bytes = source;
			if (!r.read(source, sourceBytes))
				return KnownPackResult.mismatch;
			SHA256 hash;
			hash.put(cast(const(ubyte)[]) source[0 .. sourceBytes]);
			if (hash.finish() != item.sourceSha256)
				return KnownPackResult.mismatch;
		} else if (!r.skip(sourceBytes))
			return KnownPackResult.mismatch;
	}
	if (!r.complete())
		return KnownPackResult.mismatch;
	foreach (i, ref item; layout)
		if (item.selected) {
			if (!vm.addModule(item.name, staged[i].bytes[0 .. item.sourceBytes])) {
				fail(diagnostic, ModulePackError.registry, r.position, cast(uint) i);
				return KnownPackResult.failed;
			}
			++stats.modules;
			stats.sourceBytes += item.sourceBytes;
		}
	stats.packBytes = r.position;
	return KnownPackResult.applied;
}
