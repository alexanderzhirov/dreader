/// Bounded local highlight.js daemon. The owning reader lane sends one code
/// block at a time over inherited pipes; the loaded library (seconds to
/// load on PB740) serves every block of a reading session. Output uses the
/// exact one-shot publication path and cache codec.
module warm_highlight_worker;

import pbengine.script : useBytecodeCacheIn, moduleCacheStats;
import reader.native_media : MediaCache, MediaData, MediaSpec, CacheLimits;
import reader.native_media.warm_highlight : warmHighlightArgument, decodeHighlightPayload;
import reader.native_diagrams.limits_cli : parseCacheLimits;
import reader.native_diagrams.warm_protocol : WarmReply, WarmStatus;
import reader.native_diagrams.warm_channel : WarmChannel, WarmService,
	WarmRetention, serveWarmRequests, elapsedMs;
import pbengine.highlight : HighlightSession;
import renderers : loadHighlightSession, publishHighlight;
import cached_media : verifiedCacheHit;
import pbengine.script.memory_profile : memoryCheckpoint;
import core.time : MonoTime;
import core.stdc.stdio : printf, fprintf, stderr;
import core.stdc.string : strcmp;

/// highlight.js keeps no document: a session stays reusable until its
/// retention bounds. Each request runs with a fresh evaluation budget;
/// the compiled-regexp cache is what makes the next block cheap.
enum uint warmHighlightMaxRequests = 256;
/// Explicit-language sessions measured ~60 MiB after several languages;
/// retire well before a heavy session could crowd a warm Mermaid child.
enum size_t warmHighlightPeakRssKiB = 160 * 1024;

private final class WarmHighlightService : WarmService {
	private MediaCache cache;
	private const(char)* packPath;
	private HighlightSession session;

	this(MediaCache cache, const(char)* packPath)
	{
		this.cache = cache;
		this.packPath = packPath;
	}

	void close()
	{
		if (session is null)
			return;
		session.close();
		session = null;
		memoryCheckpoint("highlight_session_released");
	}

	private WarmReply failure(uint id, WarmStatus status, bool reused, out const(char)* retire)
	{
		retire = "failure";
		fprintf(stderr, "native.media RESULT status=FAIL request=%u stage=%u\n",
				id, cast(uint) status);
		return WarmReply(id, status, false, reused, true);
	}

	WarmReply execute(uint id, const(char)[] payload, bool preserveCache, out const(char)* retire)
	{
		MediaSpec spec;
		const(char)[] source;
		// The parent validated the same payload; a mismatch is a bug.
		if (preserveCache || !decodeHighlightPayload(payload, spec, source))
			return failure(id, WarmStatus.prepare, session !is null, retire);
		MediaData prior;
		if (verifiedCacheHit(cache, spec, source, prior)) {
			printf("native.media RESULT status=HIT kind=highlight request=%u source_bytes=%zu\n",
					id, source.length);
			// No library worth keeping after an initial race-resolved hit.
			if (session is null)
				retire = "empty";
			return WarmReply(id, WarmStatus.success, true, false, session is null);
		}
		prior.clear();
		const reused = session !is null;
		double libraryMs = 0;
		if (!reused) {
			const start = MonoTime.currTime;
			session = new HighlightSession;
			const loaded = loadHighlightSession(session, packPath);
			if (loaded != WarmStatus.success)
				return failure(id, loaded, false, retire);
			libraryMs = elapsedMs(start);
			const modules = moduleCacheStats;
			printf("native.media modules cached=%zu bundled=%zu compiled=%zu\n",
					modules.cached, modules.bundled, modules.compiled);
		}
		const start = MonoTime.currTime;
		bool raw;
		const status = publishHighlight(session, spec, source, cache, raw);
		if (status != WarmStatus.success)
			return failure(id, status, reused, retire);
		printf("native.media RESULT status=%s kind=highlight source_bytes=%zu library_ms=%.3f render_ms=%.3f request=%u warm=%u\n",
				raw ? "RAW".ptr : "OK".ptr, source.length, libraryMs,
				elapsedMs(start), id, cast(uint) reused);
		return WarmReply(id, WarmStatus.success, false, reused, false);
	}
}

int runWarmHighlightWorker(int argc, char** argv)
{
	if ((argc != 6 && argc != 8) || strcmp(argv[1], warmHighlightArgument.ptr)
			|| argv[2][0] != '/' || argv[3][0] != '/') {
		fprintf(stderr, "native.media warm invalid arguments\n");
		return 1;
	}
	WarmChannel channel;
	if (!channel.open(argv[4], argv[5]))
		return 1;
	CacheLimits limits;
	if (argc == 8 && !parseCacheLimits(argv[6], argv[7], limits))
		return 1;
	auto cache = new MediaCache;
	if (!cache.configure(argv[3], limits)) {
		fprintf(stderr, "native.media warm invalid cache configuration\n");
		return 1;
	}
	useBytecodeCacheIn(argv[3], argv[2]);
	auto service = new WarmHighlightService(cache, argv[2]);
	scope (exit)
		service.close();
	WarmRetention retention;
	retention.maxRequests = warmHighlightMaxRequests;
	retention.peakRssKiB = warmHighlightPeakRssKiB;
	return serveWarmRequests(channel, service, retention, "native.media");
}
