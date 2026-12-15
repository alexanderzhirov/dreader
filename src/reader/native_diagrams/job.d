// Backwards-compatible Mermaid worker API over the shared local process.
module reader.native_diagrams.job;

import reader.native_diagrams.cache : DiagramCache;
import reader.native_diagrams.record : nativeDiagramVersion, maxDiagramSourceBytes;
import reader.native_diagrams.io : absolute;
import reader.native_diagrams.process : WorkerProcess;
import reader.native_diagrams.eviction : CacheLimits;
import reader.native_diagrams.limits_cli : CacheLimitArguments;

version (D_BetterC) {
} else {
	import reader.native_diagrams.gc_policy : mermaidGcArgument;
	import reader.js_engine : jsEngineArgument;
}
public import reader.native_diagrams.process : JobStatus;
import std.algorithm.comparison : equal;

struct WorkerOptions {
	const(char)* executable;
	const(char)* packPath;
	const(char)* fontPath;
	uint timeoutMs = 120_000;
	bool preserveCache = false; // speculative publication cannot evict any record
}

struct DiagramJob {
	private WorkerProcess process;
	@disable this(this);
nothrow @nogc:
	JobStatus status() const
	{
		return process.status();
	}

	const(char)* error() const
	{
		return process.error();
	}

	int exitCode() const
	{
		return process.exitCode();
	}

	JobStatus poll()
	{
		return process.poll();
	}

	void cancel()
	{
		process.cancel();
	}

	void close()
	{
		process.close();
	}

	bool start(const DiagramCache cache, const(char)[] source, const ref WorkerOptions options)
	{
		if (cache is null || !cache.configured()
				|| !equal(cast(const(ubyte)[]) cache.versionFingerprint(),
					cast(const(ubyte)[]) nativeDiagramVersion)
				|| !source.length || source.length > maxDiagramSourceBytes
				|| !absolute(options.executable) || !absolute(options.packPath)
				|| !absolute(options.fontPath) || !options.timeoutMs || options.timeoutMs > 600_000)
			return process.reject("Invalid native diagram worker options/cache key");
		version (D_BetterC) {
			// Historical comparison workers have no Druntime option parser.
			const(char)*[3] before = [
				options.executable, options.packPath, options.fontPath
			];
		} else {
			const(char)*[5] before = [
				options.executable, mermaidGcArgument(source),
				jsEngineArgument.ptr, options.packPath, options.fontPath
			];
		}
		// Keep old callers and historical diagnostic worker argument shapes
		// unchanged when using the default budget.
		const(char)*[4] after = [cache.directory(), null, null, null];
		size_t count = 1;
		CacheLimitArguments args;
		const limits = cache.limits;
		if (limits != CacheLimits.init) {
			if (!args.format(limits))
				return process.reject("Invalid native diagram cache limits");
			after[count++] = args.bytes.ptr;
			after[count++] = args.entries.ptr;
		}
		if (options.preserveCache)
			after[count++] = "--preserve-cache";
		return process.start(cache.directory(), source, before[],
				after[0 .. count], options.timeoutMs);
	}
}
