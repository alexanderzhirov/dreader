/// Isolated cache writer for one actual local chart, formula or code block.
/// Invoked via direct low-priority exec from the reader; no shell or network.
module native_media_worker;

import pbengine.script : useBytecodeCacheIn, moduleCacheStats;
import pbengine.jsbridge.pack_bytecode : precompileModulePack;
import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;

import reader.native_media;
import reader.js_engine : jsEngineName, consumeJsEngineArgument;
import reader.native_diagrams.worker_source : WorkerSource;
import drawio_worker : renderDrawioBlock;
import js_profile : WorkerJsProfile;
import worker_gc_policy : logWorkerGcPolicy;
import pbengine.script.memory_profile : setMemoryObserver, memoryCheckpoint,
	MemoryObserver, setHeapBudgetObserver, HeapBudgetObserver;
import native_mermaid_worker : runMermaidWorker;

version (D_BetterC) {
} else {
	import warm_mermaid_worker : runWarmMermaidWorker;
	import warm_highlight_worker : runWarmHighlightWorker;
	import reader.native_diagrams.warm_protocol : warmWorkerArgument;
	import reader.native_media.warm_highlight : warmHighlightArgument;
}
import renderers : WorkerAssets, renderChart, renderMath, renderHighlight, renderInlineMath;
import cached_media : verifiedCacheHit;
import core.stdc.stdio : printf, fprintf, stderr;
import core.stdc.string : strlen, strcmp;
import std.string : fromStringz, toStringz;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC;
import core.sys.posix.sys.resource : rusage, getrusage, RUSAGE_SELF;

private bool unsignedValue(T)(const(char)* raw, out T value) nothrow @nogc
{
	static assert(T.min == 0);
	if (raw is null || !raw[0])
		return false;
	foreach (c; raw[0 .. strlen(raw)]) {
		if (c < '0' || c > '9')
			return false;
		const digit = cast(T)(c - '0');
		if (value > (T.max - digit) / 10)
			return false;
		value = value * 10 + digit;
	}
	return true;
}

private bool parseKind(const(char)* raw, out MediaKind kind) nothrow @nogc
{
	if (!strcmp(raw, "chart"))
		kind = MediaKind.chart;
	else if (!strcmp(raw, "math"))
		kind = MediaKind.math;
	else if (!strcmp(raw, "highlight"))
		kind = MediaKind.highlight;
	else if (!strcmp(raw, "inline-math"))
		kind = MediaKind.inlineMath;
	else if (!strcmp(raw, "drawio"))
		kind = MediaKind.drawio;
	else
		return false;
	return true;
}

private double nowMs() nothrow @nogc
{
	timespec t;
	if (clock_gettime(CLOCK_MONOTONIC, &t) != 0)
		return -1;
	return cast(double) t.tv_sec * 1000 + t.tv_nsec / 1_000_000.0;
}

private int fail(const(char)* stage, const(char)* detail) nothrow @nogc
{
	fprintf(stderr, "native.media RESULT status=FAIL stage=%s detail=%s\n",
			stage, detail is null ? "" : detail);
	return 1;
}

/// Package time: `--precompile-bytecode PACK OUT_DIR` writes the bytecode of
/// every module of a local pack, compiled by this very build, for shipping
/// read-only next to the pack.
private int precompileBytecode(const(char)* pack, const(char)* output)
{
	if (pack[0] != '/' || output[0] != '/')
		return fail("arguments", "absolute paths required");
	size_t modules, bytes;
	string error;
	if (!precompileModulePack(pack.fromStringz.idup, output.fromStringz.idup,
			modules, bytes, error))
		return fail("precompile", error.toStringz);
	printf("native.bytecode PRECOMPILE status=OK modules=%zu bytes=%zu\n", modules, bytes);
	return 0;
}

private int applicationMain(int argc, char** argv)
{
	if (!consumeJsEngineArgument(argc, argv))
		return fail("arguments", "JS engine mismatch");
	printf("DREADER_JS_ENGINE=%s\n", jsEngineName.ptr);
	logWorkerGcPolicy();
	WorkerJsProfile profile;
	MemoryObserver previous;
	HeapBudgetObserver priorHeap;
	if (WorkerJsProfile.requested()) {
		profile = new WorkerJsProfile;
		previous = setMemoryObserver(&profile.checkpoint);
		if (WorkerJsProfile.lifecycleRequested() || WorkerJsProfile.retentionRequested())
			priorHeap = setHeapBudgetObserver(&profile.budgetCheckpoint);
		memoryCheckpoint("worker_begin");
	}
	scope (exit)
		if (profile !is null) {
			memoryCheckpoint("worker_finished");
			setHeapBudgetObserver(priorHeap);
			setMemoryObserver(previous);
		}
	version (D_BetterC) {
	} else {
		if (argc > 1 && !strcmp(argv[1], warmWorkerArgument.ptr))
			return runWarmMermaidWorker(argc, argv);
		if (argc > 1 && !strcmp(argv[1], warmHighlightArgument.ptr))
			return runWarmHighlightWorker(argc, argv);
	}
	if (argc == 4 && !strcmp(argv[1], "--precompile-bytecode"))
		return precompileBytecode(argv[2], argv[3]);
	if (argc == 5 || argc == 6 || argc == 7 || argc == 8)
		return runMermaidWorker(argc, argv);
	if (argc != 11 && argc != 13 && argc != 15)
		return fail("arguments", "worker PACK REGULAR MONO MATH_FONT_DIR SOURCE_FILE CACHE_DIR KIND WIDTH HEIGHT LANGUAGE [MAX_BYTES MAX_ENTRIES [FONT_SIZE DISPLAY]]");
	foreach (i; 1 .. 7)
		if (argv[i][0] != '/')
			return fail("arguments", "absolute local paths required");
	MediaSpec spec;
	if (!parseKind(argv[7], spec.kind) || !unsignedValue(argv[8],
			spec.width) || !unsignedValue(argv[9], spec.height))
		return fail("arguments", "invalid media type or dimensions");
	spec.language = argv[10][0 .. strlen(argv[10])];
	CacheLimits limits;
	if (argc >= 13 && (!unsignedValue(argv[11], limits.maxBytes)
			|| !unsignedValue(argv[12], limits.maxEntries)))
		return fail("arguments", "invalid cache retention limits");
	if (argc == 15) {
		uint display;
		if (spec.kind != MediaKind.inlineMath || !unsignedValue(argv[13],
				spec.fontSize) || !unsignedValue(argv[14], display) || display > 1)
			return fail("arguments", "invalid inline math font size or display mode");
		spec.displayMath = display != 0;
	}
	if (!validMediaSpec(spec))
		return fail("arguments", "invalid media specification");

	auto file = new WorkerSource;
	if (!file.load(argv[5]) || !validMediaSource(spec, file.text))
		return fail("source", "invalid local media input file or size");
	const input = file.text;
	auto cache = new MediaCache;
	if (!cache.configure(argv[6], limits))
		return fail("cache", cache.error);
	useBytecodeCacheIn(argv[6], argv[1]);
	MediaData prior;
	if (verifiedCacheHit(cache, spec, input, prior)) {
		printf("native.media RESULT status=HIT kind=%.*s source_bytes=%zu payload_bytes=%zu raw=%u\n",
				cast(int) mediaKindName(spec.kind).length, mediaKindName(spec.kind).ptr,
				input.length, prior.pixels.length + prior.markup.length,
				cast(uint) prior.rawFallback);
		return 0;
	}
	prior.clear();
	WorkerAssets assets = WorkerAssets(argv[1], argv[2], argv[3], argv[4]);
	const start = nowMs();
	bool ok, raw;
	final switch (spec.kind) {
	case MediaKind.chart:
		ok = renderChart(assets, spec, input, cache);
		break;
	case MediaKind.math:
		ok = renderMath(assets, spec, input, cache);
		break;
	case MediaKind.highlight:
		ok = renderHighlight(assets, spec, input, cache, raw);
		break;
	case MediaKind.inlineMath:
		ok = renderInlineMath(assets, spec, input, cache, raw);
		break;
	case MediaKind.drawio:
		ok = renderDrawioBlock(assets, spec, input, cache);
		break;
	}
	if (!ok)
		return fail("render", "native media renderer failed (see previous diagnostic)");
	if (!cache.lastEvictionComplete)
		fprintf(stderr, "native.media warning=cache_eviction detail=%s\n", cache.error);
	rusage usage;
	getrusage(RUSAGE_SELF, &usage);
	const modules = moduleCacheStats;
	printf("native.media modules cached=%zu bundled=%zu compiled=%zu\n",
			modules.cached, modules.bundled, modules.compiled);
	printf("native.media RESULT status=%s kind=%.*s source_bytes=%zu total_ms=%.3f peak_rss_kib=%ld\n", raw ? "RAW".ptr
			: "OK".ptr, cast(int) mediaKindName(spec.kind).length,
			mediaKindName(spec.kind).ptr, input.length, nowMs() - start, usage.ru_maxrss);
	return 0;
}
