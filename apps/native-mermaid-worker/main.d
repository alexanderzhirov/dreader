// Legacy standalone entry point; shares implementation with unified local worker.
module native_mermaid_worker_main;
import native_mermaid_worker : runMermaidWorker;
import reader.runtime_entry : RuntimeEntry;
import reader.js_engine : jsEngineName, consumeJsEngineArgument;
import core.stdc.stdio : printf, fprintf, stderr;

private int runChecked(int argc, char** argv)
{
	if (!consumeJsEngineArgument(argc, argv)) {
		fprintf(stderr, "native.diagram engine mismatch\n");
		return 1;
	}
	printf("DREADER_JS_ENGINE=%s\n", jsEngineName.ptr);
	return runMermaidWorker(argc, argv);
}

mixin RuntimeEntry!runChecked;
