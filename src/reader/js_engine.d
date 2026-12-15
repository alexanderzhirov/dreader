/// Script engine identity shared by foreground cache metadata and workers.
/// Does not import the interpreter: the foreground links no JavaScript.
module reader.js_engine;

enum string jsEngineName = "quickjs";
enum ubyte jsEngineProtocolTag = 1;

/// The parent passes this value after Druntime options. Older direct CLI
/// diagnostics can omit it, but production parent/worker pairs validate it.
enum string jsEngineArgument = "--js-engine=" ~ jsEngineName;

bool consumeJsEngineArgument(ref int argc, char** argv) nothrow @nogc
{
	import core.stdc.string : strncmp, strcmp;

	enum prefix = "--js-engine=";
	if (argc < 2 || strncmp(argv[1], prefix.ptr, prefix.length) != 0)
		return true;
	if (strcmp(argv[1], jsEngineArgument.ptr) != 0)
		return false;
	foreach (i; 1 .. argc)
		argv[i] = argv[i + 1]; // includes trailing null
	--argc;
	return true;
}

unittest {
	auto argv = [
		cast(char*) "worker".ptr, cast(char*) jsEngineArgument.ptr,
		cast(char*) "source".ptr, cast(char*) null
	];
	int argc = 3;
	assert(consumeJsEngineArgument(argc, argv.ptr) && argc == 2 && argv[1][0] == 's'
			&& argv[2] is null);
	// A direct invocation without a marker remains valid, but a mismatched
	// production parent may not select an interpreter at runtime.
	assert(consumeJsEngineArgument(argc, argv.ptr) && argc == 2);
	argv[1] = cast(char*) "--js-engine=other".ptr;
	assert(!consumeJsEngineArgument(argc, argv.ptr) && argc == 2);
}
