/// One isolated low-priority native Mermaid job. No reference renderer.
/// Successful output is stored atomically by the independent reader cache.
module native_mermaid_worker;

import pbengine.script : useBytecodeCacheIn, moduleCacheStats;
import reader.native_diagrams : DiagramCache, CacheStatus, SvgData, CacheLimits,
	nativeDiagramVersion;
import reader.native_diagrams.limits_cli : parseCacheLimits;
import reader.native_diagrams.worker_source : WorkerSource;
import pbengine.mermaid : MermaidSession;
import mermaid_publish : publishMermaidSvg;
import reader.native_diagrams.warm_protocol : WarmStatus;
import pbengine.js_result : JsResult;
import pbengine.script.memory_profile : memoryCheckpoint;
import pbengine.svg : SvgViewport;
import pbengine.font : Font;
import core.stdc.stdio : printf, fprintf, stderr;
import core.stdc.string : strcmp;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC;
import core.sys.posix.sys.resource : rusage, getrusage, RUSAGE_SELF;

private double nowMs() @nogc nothrow
{
	timespec t;
	if (clock_gettime(CLOCK_MONOTONIC, &t) != 0)
		return 0;
	return cast(double) t.tv_sec * 1000 + t.tv_nsec / 1_000_000.0;
}

private int fail(const(char)* stage, const(char)* detail) @nogc nothrow
{
	fprintf(stderr, "native.diagram RESULT status=FAIL stage=%s detail=%s\n", stage, detail);
	return 1;
}

int runMermaidWorker(int argc, char** argv)
{
	const preserveCache = (argc == 6 || argc == 8) && !strcmp(argv[argc - 1], "--preserve-cache");
	if (preserveCache)
		--argc;
	if (argc != 5 && argc != 7)
		return fail("arguments",
				"worker PACK FONT SOURCE_FILE CACHE_DIR [MAX_BYTES MAX_ENTRIES] [--preserve-cache] (absolute paths)");
	foreach (i; 1 .. 5)
		if (argv[i][0] != '/')
			return fail("arguments", "absolute paths required");
	CacheLimits limits;
	if (argc == 7 && !parseCacheLimits(argv[5], argv[6], limits))
		return fail("arguments", "invalid cache retention limits");
	auto file = new WorkerSource;
	if (!file.load(argv[3]))
		return fail("source", "invalid local source/read");
	const input = file.text;
	const length = input.length;
	auto cache = new DiagramCache;
	if (!cache.configure(argv[4], nativeDiagramVersion, limits))
		return fail("cache", "configuration");
	useBytecodeCacheIn(argv[4], argv[1]);
	SvgData prior;
	if (cache.load(input, prior) == CacheStatus.hit) {
		printf("native.diagram RESULT status=HIT source_bytes=%zu svg_bytes=%zu\n",
				length, prior.text.length);
		return 0;
	}
	Font font;
	if (!font.open(argv[2], 20))
		return fail("font", "local face");
	auto session = new MermaidSession;
	scope (exit) {
		session.close();
		memoryCheckpoint("mermaid_session_released");
	}
	auto t = nowMs();
	memoryCheckpoint("mermaid_prepare_begin");
	if (!session.prepare(argv[1], font, SvgViewport(0, 0, 1296, 1872))) {
		fprintf(stderr, "native.diagram prepare stage=%u pack=%u\n",
				cast(uint) session.stage, cast(uint) session.packError.problem);
		return fail("prepare", session.errorCString);
	}
	auto prepare = nowMs();
	memoryCheckpoint("mermaid_prepare_end");
	memoryCheckpoint("mermaid_library_begin");
	if (!session.loadLibrary())
		return fail("module", session.errorCString);
	auto loaded = nowMs();
	memoryCheckpoint("mermaid_library_end");
	JsResult svg;
	memoryCheckpoint("mermaid_render_begin");
	if (!session.render(input, svg))
		return fail("render", session.errorCString);
	auto rendered = nowMs();
	memoryCheckpoint("mermaid_render_end");
	// Share exactly the same validation/publication with the warm worker.
	const(char)* detail;
	const status = publishMermaidSvg(cache, input, svg.text, font, detail, preserveCache);
	if (status != WarmStatus.success)
		return fail(status == WarmStatus.validate ? "validate" : "cache", detail);
	rusage usage;
	getrusage(RUSAGE_SELF, &usage);
	printf(
			"native.diagram quickjs instruction_counters=unavailable bytecode_counters=unavailable\n");
	const modules = moduleCacheStats;
	printf("native.diagram modules cached=%zu bundled=%zu compiled=%zu\n",
			modules.cached, modules.bundled, modules.compiled);
	printf("native.diagram RESULT status=OK source_bytes=%zu svg_bytes=%zu prepare_ms=%.3f module_ms=%.3f render_ms=%.3f validation_commit_ms=%.3f geometry_queries=%zu peak_rss_kib=%ld\n",
			length, svg.text.length, prepare - t, loaded - prepare,
			rendered - loaded, nowMs() - rendered, session.geometryQueries, usage.ru_maxrss);
	return 0;
}
