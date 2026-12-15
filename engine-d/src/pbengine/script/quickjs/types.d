/// Shared embedding contract for the QuickJS build. Engine-specific
/// counters are not fabricated: they are marked unavailable by worker logs.
module pbengine.script.quickjs.types;
struct Span {
	size_t start, end;
}

enum ErrorKind : ubyte {
	syntax,
	type,
	reference,
	range,
	uri,
	unsupported,
	resourceLimit
}

final class JsError : Exception {
	immutable ErrorKind kind;
	immutable Span span;
	string sourceModule;
	Span sourceSpan;
	bool engineException;
	this(ErrorKind kind, Span span, string message)
	{
		this.kind = kind;
		this.span = span;
		sourceSpan = span;
		super(message);
	}
}

struct Program {
	string source;
}

Program parse(string source)
{
	return Program(source);
}

struct ExecutionLimits {
	// Bounded host callbacks and the module registry use these limits;
	// QuickJS itself meters native allocations, stack and the deadline.
	size_t instructions = 200_000, allocationBytes = 16 * 1024 * 1024;
	size_t callDepth = 64, expressionDepth = 256, arrayLength = 16_384;
	size_t objectProperties = 4096, stringLength = 1_048_576, bindings = 4096;
	size_t validationSteps = 500_000, arguments = 1024, maxJobs = 1024;
	size_t continuations = 32, moduleAstNodes = 250_000, moduleTokens = 500_000;
	size_t maxModules = 256, maxModuleBytes = 16 * 1024 * 1024, regularRegexInput = 131_072;
	size_t memoryLimit = 0;
	size_t stackLimit = 512 * 1024;
	uint deadlineSeconds = 120;
}
