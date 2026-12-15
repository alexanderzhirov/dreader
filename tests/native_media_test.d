// Typed raw media payload and shared native cache/PID infrastructure tests.
module native_media_test;
import core.memory : GC;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;

import reader.native_media;
import reader.native_media.spec : makeMediaFingerprint, maxMediaFingerprintBytes;
import reader.native_diagrams : DiagramCache, SvgData, nativeDiagramVersion;
import core.stdc.stdio : printf, snprintf;
import core.stdc.stdlib : getenv;
import core.stdc.string : strcmp, strncmp, strlen;
import core.sys.posix.stdlib : mkdtemp, realpath;
import core.sys.posix.fcntl : open, O_RDONLY;
import core.sys.posix.unistd : read, close, unlink, rmdir;
import core.sys.posix.dirent : opendir, readdir, closedir;
import core.sys.posix.utime : utime, utimbuf;
import core.sys.posix.sys.stat : stat, stat_t;
import core.sys.posix.sys.resource : getpriority, PRIO_PROCESS;
import core.sys.posix.time : timespec, nanosleep, clock_gettime, CLOCK_MONOTONIC;
import std.algorithm.comparison : equal;

private enum source = "fixture media";
private immutable ubyte[4] raster = [0, 255, 90, 0];
private enum chart = MediaSpec(MediaKind.chart, 2, 2, null);
private enum math = MediaSpec(MediaKind.math, 24, 24, null);
private enum code = MediaSpec(MediaKind.highlight, 0, 0, "cpp");
private enum autoCode = MediaSpec(MediaKind.highlight, 0, 0, null);
private enum autoMarkup = "<span class=\"hljs-keyword\">fixture</span> media";
private enum unknown = MediaSpec(MediaKind.highlight, 0, 0, "qq-invalid-lang");
private enum inlineFormula = MediaSpec(MediaKind.inlineMath, 16, 0, null, 24, false);
private enum displayFormula = MediaSpec(MediaKind.inlineMath, 16, 0, null, 24, true);
private enum formulaMetrics = InlineMathMetrics(2, 2, 1);
private immutable ubyte[6] formulaPixels = [255, 255, 80, 120, 0, 255];
private enum CacheLimits limits = CacheLimits(1024UL * 1024, 2);

private bool require(bool condition, const(char)* message) nothrow @nogc
{
	if (!condition)
		printf("FAIL native media %s\n", message);
	return condition;
}

private void sleepMs(uint ms) nothrow @nogc
{
	timespec t;
	t.tv_sec = ms / 1000;
	t.tv_nsec = (ms % 1000) * 1_000_000;
	nanosleep(&t, null);
}

private ulong nowMs() nothrow @nogc
{
	timespec t;
	if (clock_gettime(CLOCK_MONOTONIC, &t))
		return 0;
	return cast(ulong) t.tv_sec * 1000 + t.tv_nsec / 1_000_000;
}

private size_t sourceFiles(const(char)* folder) nothrow @nogc
{
	auto d = opendir(folder);
	if (d is null)
		return size_t.max;
	scope (exit)
		closedir(d);
	size_t count;
	while (auto e = readdir(d))
		if (!strncmp(e.d_name.ptr, ".native-source-", 15))
			++count;
	return count;
}

private void cleanup(const(char)* folder) nothrow @nogc
{
	auto d = opendir(folder);
	if (d !is null) {
		while (auto e = readdir(d)) {
			auto name = e.d_name.ptr;
			if (!strcmp(name, ".") || !strcmp(name, ".."))
				continue;
			char[4096] path;
			auto n = snprintf(path.ptr, path.length, "%s/%s", folder, name);
			if (n > 0 && n < path.length)
				unlink(path.ptr);
		}
		closedir(d);
	}
	rmdir(folder);
}

private long modified(const(char)* path) nothrow @nogc
{
	stat_t metadata;
	if (stat(path, &metadata) != 0)
		return -1;
	static if (__traits(hasMember, stat_t, "st_mtim"))
		return cast(long) metadata.st_mtim.tv_sec;
	else
		return cast(long) metadata.st_mtime;
}

private bool older(const(char)* path) nothrow @nogc
{
	utimbuf t;
	t.actime = 1;
	t.modtime = 1;
	return utime(path, &t) == 0;
}

private JobStatus awaitJob(ref MediaJob job) nothrow @nogc
{
	foreach (i; 0 .. 500) {
		const s = job.poll();
		if (s != JobStatus.running)
			return s;
		sleepMs(5);
	}
	return JobStatus.running;
}

private int childMode(int argc, char** argv) nothrow
{
	if (strcmp(argv[1], "/test pack") || strcmp(argv[2], "/test regular")
			|| strcmp(argv[3], "/test mono") || strcmp(argv[4], "/test math fonts")
			|| strcmp(argv[10], "") || strcmp(argv[11], "1048576")
			|| strcmp(argv[12], "2") || getpriority(PRIO_PROCESS, 0) < 10)
		return 10;
	const inlineRequest = argc == 15;
	const autoRequest = argc == 13 && !strcmp(argv[7], "highlight");
	if (inlineRequest) {
		if (strcmp(argv[7], "inline-math") || strcmp(argv[8], "16")
				|| strcmp(argv[9], "0") || strcmp(argv[13], "24") || strcmp(argv[14], "1"))
			return 10;
	} else if (autoRequest) {
		if (strcmp(argv[8], "0") || strcmp(argv[9], "0"))
			return 10;
	} else if (strcmp(argv[7], "chart") || strcmp(argv[8], "2") || strcmp(argv[9], "2"))
		return 10;
	version (D_BetterC) {
	} else {
		import core.gc.config : config;
		import reader.native_diagrams.gc_policy : automaticGrowthFactor;

		// This test child has no embedded worker default. Only automatic
		// highlight receives the explicit policy, even when inline-math
		// has the maximum positional argument count.
		if (config.gc != "conservative" || config.heapSizeFactor != (autoRequest
				? automaticGrowthFactor : 2.0f))
			return 28;
	}
	const fd = open(argv[5], O_RDONLY);
	if (fd < 0)
		return 11;
	scope (exit)
		close(fd);
	char[128] bytes;
	const n = read(fd, bytes.ptr, bytes.length);
	if (n <= 0)
		return 12;
	auto text = bytes[0 .. cast(size_t) n];
	if (text == "cancel" || text == "timeout") {
		sleepMs(10_000);
		return 13;
	}
	if (text != source)
		return 14;
	sleepMs(150);
	auto cache = new MediaCache;
	if (!cache.configure(argv[6], limits))
		return 15;
	return (inlineRequest ? cache.storeInlineMath(displayFormula, text, formulaMetrics,
			formulaPixels[]) : autoRequest ? cache.storeHighlight(autoCode, text,
			autoMarkup) : cache.storeRaster(chart, text, raster[])) ? 0 : 15;
}

private int applicationMain(int argc, char** argv)
{
	version (D_BetterC) {
	} else {
		import reader.js_engine : consumeJsEngineArgument;

		if (!consumeJsEngineArgument(argc, argv))
			return 2;
	}
	if (argc == 13 || argc == 15)
		return childMode(argc, argv);
	version (D_BetterC) {
	} else {
		import core.gc.config : config;

		const originalFactor = config.heapSizeFactor;
		scope (exit)
			assert(config.heapSizeFactor == originalFactor);
	}
	char[4096] executable;
	if (realpath(argv[0], executable.ptr) is null)
		return 1;
	char[64] directory = 0;
	enum name = "/tmp/pb740-native-media-XXXXXX";
	foreach (i, c; name)
		directory[i] = c;
	if (mkdtemp(directory.ptr) is null)
		return 2;
	scope (exit)
		cleanup(directory.ptr);
	auto cache = new MediaCache;
	auto mermaid = new DiagramCache;
	if (!cache.configure(directory.ptr, limits)
			|| !mermaid.configure(directory.ptr, nativeDiagramVersion, limits))
		return 3;
	enum svg = "<svg>legacy</svg>", mermaidSource = "flowchart TD\nA-->B";
	char[4096] legacyPath, chartPath, otherPath;
	if (!mermaid.store(mermaidSource, svg) || !mermaid.pathFor(mermaidSource,
			legacyPath[]) || !older(legacyPath.ptr) || !cache.storeRaster(chart,
			source, raster[]) || !cache.pathFor(chart, source, chartPath[]))
		return 4;
	MediaData data;
	if (!require(cache.load(chart, source, data) == CacheStatus.hit
			&& equal(data.pixels, raster[]) && !data.markup.length
			&& !data.rawFallback, "exact binary raster payload"))
		return 5;
	const different = MediaSpec(MediaKind.chart, 1, 4, null);
	if (!require(cache.pathFor(different, source, otherPath[])
			&& strcmp(chartPath.ptr, otherPath.ptr) && cache.load(different,
			source, data) == CacheStatus.miss && cache.load(chart,
			"different", data) == CacheStatus.miss, "dimensions/source in key"))
		return 6;
	if (!require(!cache.storeRaster(chart, source, raster[0 .. 3])
			&& !validMediaSpec(MediaSpec(MediaKind.chart, 4096, 4096, null))
			&& !validMediaSpec(MediaSpec(MediaKind.highlight, 0, 0, "bad/lang")),
			"bounds and language grammar"))
		return 7;
	ubyte[24 * 24] mathPixels;
	if (!cache.storeRaster(math, source, mathPixels[]))
		return 8;
	SvgData old;
	if (!require(mermaid.load(mermaidSource, old) == CacheStatus.miss
			&& cache.load(chart, source, data) == CacheStatus.hit && cache.load(math, source,
			data) == CacheStatus.hit, "legacy Mermaid and media use one eviction quota"))
		return 9;

	enum markup = "<span class=\"hljs-keyword\">return</span> &amp; x";
	enum codeSource = "return & x";
	if (!cache.storeHighlight(code, codeSource, markup)
			|| !require(cache.load(code, codeSource, data) == CacheStatus.hit
				&& data.markup == markup && !data.rawFallback
				&& !data.pixels.length, "typed highlight markup envelope"))
		return 10;
	if (!require(cache.load(unknown, codeSource, data) == CacheStatus.miss
			&& cache.storeRawFallback(unknown, codeSource) && cache.load(unknown,
			codeSource, data) == CacheStatus.hit && data.rawFallback
			&& !data.markup.length, "language in key and persistent raw sentinel"))
		return 11;

	// A checksum-valid but wrong typed record never yields usable pixels.
	char[maxMediaFingerprintBytes] fingerprint;
	size_t used;
	auto corrupt = new DiagramCache;
	if (!makeMediaFingerprint(chart, fingerprint[], used)
			|| !corrupt.configure(directory.ptr, fingerprint[0 .. used],
				limits) || !corrupt.store(source, "abc") || !require(cache.load(chart,
				source, data) == CacheStatus.invalid && !data.pixels.length,
				"typed payload size revalidated"))
		return 12;
	if (!makeMediaFingerprint(code, fingerprint[], used)
			|| !corrupt.configure(directory.ptr, fingerprint[0 .. used], limits)
			|| !corrupt.store(codeSource, "Rextra") || !require(cache.load(code, codeSource,
				data) == CacheStatus.invalid && !data.rawFallback,
				"malformed raw envelope rejected"))
		return 13;

	// Inline formula cache identity includes line width, current font size
	// and display-vs-inline TeX mode; raster dimensions are measured, not
	// the request width/height. Payload is a strict typed LE envelope.
	if (!require(validMediaSpec(inlineFormula) && validMediaSpec(displayFormula)
			&& !validMediaSpec(MediaSpec(MediaKind.inlineMath, 16, 1, null, 24, false))
			&& !validMediaSpec(MediaSpec(MediaKind.inlineMath,
			16, 0, "tex", 24, false)) && !validMediaSpec(MediaSpec(MediaKind.inlineMath, 16, 0, null,
			7, false)) && !validMediaSpec(MediaSpec(MediaKind.inlineMath, 16, 0,
			null, 257, false)) && !validMediaSpec(MediaSpec(MediaKind.chart, 2, 2, null,
			24, false)), "inline math spec bounds and legacy key compatibility"))
		return 20;
	if (!cache.storeInlineMath(inlineFormula, source, formulaMetrics, formulaPixels[])
			|| !require(cache.load(inlineFormula, source, data) == CacheStatus.hit
				&& equal(data.pixels, formulaPixels[]) && data.inlineMetrics.width == 2 && data.inlineMetrics.ascent == 2
				&& data.inlineMetrics.descent == 1 && data.inlineMetrics.height == 3 && !data.rawFallback
				&& !data.markup.length, "tight inline raster/metrics exact roundtrip"))
		return 21;
	char[4096] inlinePath;
	if (!require(cache.pathFor(inlineFormula, source, inlinePath[])
			&& older(inlinePath.ptr) && cache.load(inlineFormula, source, data,
			false) == CacheStatus.hit && modified(inlinePath.ptr) == 1 && cache.load(inlineFormula,
			source, data) == CacheStatus.hit && modified(inlinePath.ptr) > 1,
			"geometry-only hit validates without promoting LRU"))
		return 31;
	if (!require(cache.load(displayFormula, source, data) == CacheStatus.miss
			&& cache.load(MediaSpec(MediaKind.inlineMath, 16, 0, null, 25,
			false), source, data) == CacheStatus.miss && cache.load(MediaSpec(MediaKind.inlineMath,
			17, 0, null, 24, false), source, data) == CacheStatus.miss,
			"inline font/display/max-width in key"))
		return 22;
	if (!require(!cache.storeRaster(inlineFormula, source, formulaPixels[])
			&& !cache.storeInlineMath(inlineFormula, source, InlineMathMetrics(17, 2, 1), formulaPixels[])
			&& !cache.storeInlineMath(inlineFormula, source, InlineMathMetrics(2, uint.max, 1),
			formulaPixels[]) && !cache.storeInlineMath(inlineFormula, source,
			InlineMathMetrics(2, 0, 0), formulaPixels[0 .. 0])
			&& !cache.storeInlineMath(inlineFormula, source, formulaMetrics,
			formulaPixels[0 .. 5])
			&& !cache.storeRawFallback(chart, source),
			"invalid inline metrics/envelope rejected before allocation"))
		return 23;
	if (!require(cache.storeRawFallback(displayFormula, source)
			&& cache.load(displayFormula, source, data) == CacheStatus.hit
			&& data.rawFallback && !data.pixels.length && !data.markup.length
			&& !data.inlineMetrics.width, "persistent inline raw sentinel"))
		return 24;
	if (!makeMediaFingerprint(inlineFormula, fingerprint[], used)
			|| !corrupt.configure(directory.ptr, fingerprint[0 .. used], limits))
		return 25;
	// A record with a valid underlying checksum/key must still pass
	// magic/version, overflow, geometry and exact byte-count validation.
	enum goodHeader = "PBI1\x02\x00\x00\x00\x02\x00\x00\x00\x01\x00\x00\x00";
	if (!require(corrupt.store(source, "PBI2" ~ goodHeader[4 .. $] ~ "123456")
			&& cache.load(inlineFormula, source, data) == CacheStatus.invalid
			&& !data.pixels.length && corrupt.store(source, goodHeader ~ "12345")
			&& cache.load(inlineFormula, source, data) == CacheStatus.invalid
			&& !data.inlineMetrics.width && corrupt.store(source,
			"PBI1\x02\x00\x00\x00\xff\xff\xff\xff\x01\x00\x00\x00" ~ "123456")
			&& cache.load(inlineFormula, source, data) == CacheStatus.invalid
			&& corrupt.store(source, "Rextra") && cache.load(inlineFormula, source,
			data) == CacheStatus.invalid, "checksum-valid malformed inline records rejected"))
		return 26;

	const launcher = getenv("PB740_TEST_MEDIA_WORKER");
	MediaWorkerOptions options = MediaWorkerOptions(launcher is null ? executable.ptr
			: launcher, "/test pack", "/test regular", "/test mono", "/test math fonts", 4000);
	MediaJob job;
	if (!job.start(cache, chart, source, options))
		return 14;
	const tick = nowMs();
	if (!require(job.poll() == JobStatus.running && nowMs() - tick < 100
			&& sourceFiles(directory.ptr) == 1, "shared nonblocking worker and owned source"))
		return 15;
	if (!require(awaitJob(job) == JobStatus.succeeded && job.exitCode() == 0
			&& sourceFiles(directory.ptr) == 0 && cache.load(chart, source, data) == CacheStatus.hit && equal(data.pixels,
			raster[]), "worker argv, limits, nice priority and atomic publication"))
		return 16;
	if (!job.start(cache, displayFormula, source, options)
			|| !require(awaitJob(job) == JobStatus.succeeded && job.exitCode() == 0
				&& sourceFiles(directory.ptr) == 0 && cache.load(displayFormula, source,
				data) == CacheStatus.hit && !data.rawFallback && equal(data.pixels, formulaPixels[])
				&& data.inlineMetrics.height == 3,
				"inline-math extended argv and atomic typed publication"))
		return 27;
	if (!job.start(cache, autoCode, source, options)
			|| !require(awaitJob(job) == JobStatus.succeeded && job.exitCode() == 0
				&& sourceFiles(directory.ptr) == 0 && cache.load(autoCode,
				source, data) == CacheStatus.hit && data.markup == autoMarkup,
				"automatic highlight runtime policy, same positional argv and typed cache"))
		return 28;
	if (!job.start(cache, chart, "cancel", options))
		return 17;
	job.cancel();
	if (!require(awaitJob(job) == JobStatus.cancelled
			&& sourceFiles(directory.ptr) == 0, "worker cancellation"))
		return 18;
	options.timeoutMs = 30;
	if (!job.start(cache, chart, "timeout", options)
			|| !require(awaitJob(job) == JobStatus.failed
				&& sourceFiles(directory.ptr) == 0, "worker timeout"))
		return 19;
	// Real lossless compression of a mostly-white page, including NUL bytes.
	ubyte[128 * 128] page;
	page[] = 255;
	page[17 .. 100] = 0;
	const large = MediaSpec(MediaKind.chart, 128, 128, null);
	char[4096] packedPath;
	stat_t packedInfo;
	if (!require(cache.storeRaster(large, "large-raster", page[])
			&& cache.pathFor(large, "large-raster", packedPath[]) && stat(packedPath.ptr,
			&packedInfo) == 0 && packedInfo.st_size < 2000 && cache.load(large,
			"large-raster", data) == CacheStatus.hit && equal(data.pixels,
			page[]), "lossless compact raster record"))
		return 32;
	auto retained = data;
	data.clear();
	GC.collect();
	if (!require(equal(retained.pixels, page[]) && !data.pixels.length,
			"GC-owned decoded raster survives result reset and collection"))
		return 34;

	// Foreground borrows bounded successive chunks; immutable snapshots
	// from load() must remain unchanged independently of painting.
	size_t seen;
	bool accepted;
	bool delegate(size_t, scope const(ubyte)[]) nothrow @nogc checkPixels = (
			size_t offset, scope const(ubyte)[] pixels) nothrow @nogc {
		if (offset != seen || pixels.length > 16 * 1024 || offset > page.length
				|| pixels.length > page.length - offset)
			return false;
		seen += pixels.length;
		return equal(pixels, page[offset .. seen]);
	};
	size_t verified;
	if (!require(cache.validateRaster(large, "large-raster", verified) == CacheStatus.hit
			&& verified == page.length, "verification streams without full raster allocation"))
		return 35;
	foreach (i; 0 .. 8) {
		seen = 0;
		if (!require(cache.visitRasterChunks(large, "large-raster", checkPixels,
				accepted) == CacheStatus.hit && accepted && seen == page.length,
				"bounded raster stream repeated"))
			return 36;
	}
	page[17 .. 100] = 123;
	seen = 0;
	if (!require(cache.storeRaster(large, "large-raster", page[])
			&& cache.visitRasterChunks(large, "large-raster", checkPixels,
			accepted) == CacheStatus.hit && accepted && retained.pixels[17] == 0
			&& seen == page.length, "stream never mutates immutable snapshot"))
		return 37;
	if (!require(cache.storeRaster(chart, source, raster[])
			&& cache.visitRasterChunks(chart, source, (size_t offset,
			scope const(ubyte)[] p)nothrow @nogc => offset == 0 && equal(p, raster[]), accepted) == CacheStatus.hit
			&& accepted && cache.validateRaster(chart, source,
			verified) == CacheStatus.hit && verified == raster.length,
			"raw record uses the same chunk visitor contract"))
		return 38;
	// Nontrivial multi-chunk case: several uneven row boundaries,
	// trailing short chunk and visitor refusal (valid record, no paint).
	ubyte[131 * 257] multi;
	multi[] = 235;
	multi[121 .. 16395] = 17;
	multi[$ - 29 .. $] = 75;
	const multiSpec = MediaSpec(MediaKind.chart, 131, 257, null);
	size_t chunkCount;
	seen = 0;
	if (!require(cache.storeRaster(multiSpec, "multi-raster", multi[])
			&& cache.visitRasterChunks(multiSpec, "multi-raster",
			(size_t offset, scope const(ubyte)[] pixels)nothrow @nogc {
				++chunkCount;
				if (offset != seen || pixels.length > 16 * 1024
					|| offset > multi.length || pixels.length > multi.length - offset)
					return false;
				seen += pixels.length;
				return equal(pixels, multi[offset .. seen]);
			}, accepted) == CacheStatus.hit && accepted && seen == multi.length && chunkCount >= 3
			&& cache.validateRaster(multiSpec, "multi-raster", verified) == CacheStatus.hit && verified == multi.length
			&& cache.visitRasterChunks(multiSpec, "multi-raster", (size_t offset,
			scope const(ubyte)[] pixels)nothrow @nogc => false, accepted) == CacheStatus.hit && !accepted,
			"stream chunk boundaries and validation independent of consumer"))
		return 39;
	if (!cache.storeRaster(large, "large-raster", page[]))
		return 40;
	if (!makeMediaFingerprint(large, fingerprint[], used)
			|| !corrupt.configure(directory.ptr, fingerprint[0 .. used], limits))
		return 40;
	SvgData compressed;
	if (!require(corrupt.load("large-raster", compressed) == CacheStatus.hit
			&& compressed.text[0 .. 4] == "PBZ1", "obtain valid compressed test envelope"))
		return 40;
	auto encoded = compressed.text;
	// The outer record checksum is valid in each case; the inner stream
	// must still reject trailing input, truncation and the wrong output
	// length. Chunks may be provisional, but corruption never returns
	// hit/accepted and callers must roll back their staging buffer.
	foreach (bad; [
			encoded ~ "x", encoded[0 .. $ - 1].idup, "PBZ1\x00\x40\x00\x00bad"
		]) {
		seen = 0;
		if (!require(corrupt.store("large-raster", bad) && cache.validateRaster(large,
				"large-raster", verified) == CacheStatus.invalid && !verified
				&& cache.visitRasterChunks(large, "large-raster",
				checkPixels, accepted) == CacheStatus.invalid && !accepted
				&& seen <= page.length, "stream and snapshot raster corruption is not a hit"))
			return 41;
	}
	// Mismatched declared vs produced length with an otherwise valid
	// zlib stream: test both bounded overflow and early stream termination.
	MediaSpec[2] mismatched = [
		MediaSpec(MediaKind.chart, 128, 64, null),
		MediaSpec(MediaKind.chart, 128, 256, null)
	];
	foreach (other; mismatched) {
		const expected = other.width * other.height;
		auto wrong = encoded.dup;
		seen = 0;
		foreach (i; 0 .. 4)
			wrong[4 + i] = cast(char)(expected >> (8 * i));
		if (!makeMediaFingerprint(other, fingerprint[], used)
				|| !corrupt.configure(directory.ptr, fingerprint[0 .. used], limits)
				|| !require(corrupt.store("wrong-size", wrong) && cache.validateRaster(other, "wrong-size",
					verified) == CacheStatus.invalid && !verified
					&& cache.visitRasterChunks(other, "wrong-size", checkPixels,
					accepted) == CacheStatus.invalid
					&& !accepted && seen <= expected,
					"zlib output must equal declared valid dimensions"))
			return 42;
	}

	if (!makeMediaFingerprint(large, fingerprint[], used)
			|| !corrupt.configure(directory.ptr, fingerprint[0 .. used], limits)
			|| !corrupt.store("large-raster", "PBZ1\x00\x40\x00\x00bad") || !require(cache.load(large,
				"large-raster", data) == CacheStatus.invalid && !data.pixels.length,
				"checksum-valid corrupt compressed record rejected"))
		return 33;
	printf("NATIVE_MEDIA_TEST PASS\n");
	return 0;
}
