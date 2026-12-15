/// Bounded local Mermaid daemon. The owning reader lane sends one diagram
/// at a time over inherited pipes. Only the real pinned native session is
/// reused; all source/output handling uses the exact existing cache codec.
module warm_mermaid_worker;

import pbengine.script : useBytecodeCacheIn;
import reader.native_diagrams : DiagramCache, CacheStatus, SvgData, CacheLimits,
	nativeDiagramVersion;
import reader.native_diagrams.limits_cli : parseCacheLimits;
import reader.native_diagrams.warm_protocol;
import reader.native_diagrams.warm_channel : WarmChannel, WarmService,
	WarmRetention, serveWarmRequests, elapsedMs;
import pbengine.mermaid : MermaidSession;
import pbengine.js_result : JsResult;
import pbengine.script.memory_profile : memoryCheckpoint;
import pbengine.svg : SvgViewport;
import pbengine.font : Font;
import mermaid_publish : publishMermaidSvg;
import core.time : MonoTime;
import core.stdc.stdio : printf, fprintf, stderr;
import core.stdc.string : strcmp;
import core.sys.posix.sys.resource : getrusage, rusage, RUSAGE_SELF;

/// Owns the loaded Mermaid Realm and its face. The Font lives in this
/// object (stable storage for the prepared DOM callbacks) and is closed
/// explicitly; no resource-owning GC finalizer, and no replacement
/// document with recycled node identities.
private final class WarmMermaidService : WarmService {
	private DiagramCache cache;
	private const(char)* packPath, fontPath;
	private Font font;
	private MermaidSession session;

	this(DiagramCache cache, const(char)* packPath, const(char)* fontPath)
	{
		this.cache = cache;
		this.packPath = packPath;
		this.fontPath = fontPath;
	}

	void close()
	{
		scope (exit)
			font.close();
		if (session !is null) {
			session.close();
			session = null;
			memoryCheckpoint("mermaid_session_released");
		}
	}

	private static WarmReply failure(uint id, WarmStatus status, bool reused,
			const(char)* detail, out const(char)* retire) nothrow @nogc
	{
		retire = "failure";
		fprintf(stderr, "native.diagram RESULT status=FAIL request=%u stage=%u detail=%s\n",
				id, cast(uint) status, detail is null ? "" : detail);
		return WarmReply(id, status, false, reused, true);
	}

	/// Opens the face and loads the pinned library into a new session.
	private WarmStatus loadSession(out const(char)* detail, out double prepareMs, out double moduleMs)
	{
		const start = MonoTime.currTime;
		if (!font.open(fontPath, 20)) {
			detail = "local face";
			return WarmStatus.font;
		}
		session = new MermaidSession;
		memoryCheckpoint("mermaid_prepare_begin");
		if (!session.prepare(packPath, font, SvgViewport(0, 0, 1296, 1872))) {
			detail = session.errorCString;
			return WarmStatus.prepare;
		}
		prepareMs = elapsedMs(start);
		memoryCheckpoint("mermaid_prepare_end");
		const libraryStart = MonoTime.currTime;
		memoryCheckpoint("mermaid_library_begin");
		if (!session.loadLibrary()) {
			detail = session.errorCString;
			return WarmStatus.library;
		}
		moduleMs = elapsedMs(libraryStart);
		memoryCheckpoint("mermaid_library_end");
		return WarmStatus.success;
	}

	WarmReply execute(uint id, const(char)[] input, bool preserveCache, out const(char)* retire)
	{
		SvgData prior;
		if (cache.load(input, prior) == CacheStatus.hit) {
			printf("native.diagram RESULT status=HIT request=%u source_bytes=%zu svg_bytes=%zu\n",
					id, input.length, prior.text.length);
			// There is no valuable loaded library after an initial
			// race-resolved cache hit. Avoid keeping an empty daemon.
			if (session is null)
				retire = "empty";
			return WarmReply(id, WarmStatus.success, true, false, session is null);
		}
		prior.clear();
		const reused = session !is null;
		double prepareMs = 0, moduleMs = 0;
		if (!reused) {
			const(char)* detail;
			const loaded = loadSession(detail, prepareMs, moduleMs);
			if (loaded != WarmStatus.success)
				return failure(id, loaded, false, detail, retire);
		} else if (!font.setSize(20)) {
			return failure(id, WarmStatus.font, true, "local face", retire);
		}
		const queriesBefore = session.geometryQueries;
		const renderStart = MonoTime.currTime;
		JsResult svg;
		memoryCheckpoint("mermaid_render_begin");
		if (!session.render(input, svg))
			return failure(id, WarmStatus.render, reused, session.errorCString, retire);
		const renderMs = elapsedMs(renderStart);
		memoryCheckpoint("mermaid_render_end");
		const validateStart = MonoTime.currTime;
		const(char)* detail;
		const status = publishMermaidSvg(cache, input, svg.text, font, detail, preserveCache);
		if (status != WarmStatus.success)
			return failure(id, status, reused, detail, retire);
		rusage usage;
		const rssOk = getrusage(RUSAGE_SELF, &usage) == 0;
		printf(
				"native.diagram quickjs instruction_counters=unavailable bytecode_counters=unavailable\n");
		printf("native.diagram RESULT status=OK source_bytes=%zu svg_bytes=%zu prepare_ms=%.3f module_ms=%.3f render_ms=%.3f validation_commit_ms=%.3f geometry_queries=%zu peak_rss_kib=%lld request=%u warm=%u\n",
				input.length, svg.text.length, prepareMs, moduleMs, renderMs,
				elapsedMs(validateStart), session.geometryQueries - queriesBefore,
				rssOk ? cast(long) usage.ru_maxrss : -1L, id, cast(uint) reused);
		if (!session.canReuse())
			retire = "quiescence-or-arena";
		return WarmReply(id, WarmStatus.success, false, reused, retire !is null);
	}
}

int runWarmMermaidWorker(int argc, char** argv)
{
	if ((argc != 7 && argc != 9) || strcmp(argv[1], warmWorkerArgument.ptr)
			|| argv[2][0] != '/' || argv[3][0] != '/' || argv[4][0] != '/') {
		fprintf(stderr, "native.diagram warm invalid arguments\n");
		return 1;
	}
	WarmChannel channel;
	if (!channel.open(argv[5], argv[6]))
		return 1;
	CacheLimits limits;
	if (argc == 9 && !parseCacheLimits(argv[7], argv[8], limits))
		return 1;
	auto cache = new DiagramCache;
	if (!cache.configure(argv[4], nativeDiagramVersion, limits)) {
		fprintf(stderr, "native.diagram warm invalid cache configuration\n");
		return 1;
	}
	useBytecodeCacheIn(argv[4], argv[2]);
	auto service = new WarmMermaidService(cache, argv[2], argv[3]);
	scope (exit)
		service.close();
	return serveWarmRequests(channel, service, WarmRetention.init, "native.diagram");
}
