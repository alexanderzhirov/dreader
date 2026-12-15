/// Package-time generation of the QuickJS bytecode shipped next to a local
/// module pack (`<pack directory>/qjs-bytecode`). Every module of the pack
/// is compiled, never linked or run, by the target worker itself, so a fresh
/// install loads pack modules without compiling them (see
/// `pbengine.script.quickjs.bytecode_cache`).
module pbengine.jsbridge.pack_bytecode;

import pbengine.jsbridge.module_pack : NativeModulePack;
import pbengine.script : precompileModules;

/// Writes the bytecode of every module of the pack at `packPath` into
/// `outDirectory`; `modules`/`bytes` count what was written.
bool precompileModulePack(string packPath, string outDirectory, out size_t modules,
		out size_t bytes, out string error)
{
	NativeModulePack pack;
	try
		pack = new NativeModulePack(packPath);
	catch (Exception failure) {
		error = failure.msg;
		return false;
	}
	string[] names, sources;
	foreach (ref entry; pack.sourceEntries) {
		names ~= entry.name;
		sources ~= entry.source;
	}
	return precompileModules(outDirectory, names, sources, modules, bytes, error);
}
