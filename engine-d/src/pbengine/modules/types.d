/// Representation-independent local module pack diagnostics.
module pbengine.modules.types;

enum size_t maxPackBytes = 32 * 1024 * 1024, maxModuleName = 1024, maxModuleBytes = 16 * 1024 * 1024;
enum uint maxPackModules = 4096;
enum ModulePackError : ubyte {
	none,
	path,
	file,
	format,
	limit,
	allocation,
	registry,
	trailingBytes
}

struct ModulePackStats {
	uint modules;
	size_t sourceBytes, packBytes;
}

struct ModulePackDiagnostic {
	ModulePackError problem;
	uint moduleIndex;
	size_t byteOffset;
}
