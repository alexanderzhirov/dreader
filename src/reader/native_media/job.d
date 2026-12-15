// Same low-priority PID owner and atomic source-file handoff as Mermaid.
module reader.native_media.job;

import reader.native_media.spec;
import reader.native_media.cache : MediaCache;
import reader.native_diagrams.process : WorkerProcess, JobStatus;

version (D_BetterC) {
} else {
	import reader.native_diagrams.gc_policy : automaticGcArgument;
	import reader.js_engine : jsEngineArgument;
}
import core.stdc.stdio : snprintf;

struct MediaWorkerOptions {
	const(char)* executable;
	const(char)* packPath;
	const(char)* regularFontPath;
	const(char)* monoFontPath;
	const(char)* mathFontDirectory;
	uint timeoutMs = 120_000;
}

private bool absolute(const(char)* path) nothrow @nogc
{
	return path !is null && path[0] == '/';
}

struct MediaJob {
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

	bool start(const MediaCache cache, MediaSpec spec, const(char)[] source,
			const ref MediaWorkerOptions options)
	{
		if (cache is null || !cache.configured() || !validMediaSource(spec,
				source) || !absolute(options.executable) || !absolute(options.packPath)
				|| !absolute(options.regularFontPath) || !absolute(options.monoFontPath)
				|| !absolute(options.mathFontDirectory) || !options.timeoutMs
				|| options.timeoutMs > 600_000)
			return process.reject("Invalid native media worker options/key");
		char[16] width, height, entries, fontSize;
		char[2] display;
		char[32] bytes;
		char[maxMediaLanguageBytes + 1] language;
		foreach (i, c; spec.language)
			language[i] = c;
		language[spec.language.length] = 0;
		auto limits = cache.limits;
		const wn = snprintf(width.ptr, width.length, "%u", spec.width), hn = snprintf(height.ptr,
				height.length, "%u", spec.height), bn = snprintf(bytes.ptr, bytes.length, "%llu",
				limits.maxBytes), en = snprintf(entries.ptr, entries.length,
				"%u", limits.maxEntries);
		if (wn <= 0 || wn >= width.length || hn <= 0 || hn >= height.length || bn <= 0
				|| bn >= bytes.length || en <= 0 || en >= entries.length)
			return process.reject("Invalid native media worker numeric arguments");
		const(char)*[7] before;
		size_t beforeCount = 0;
		before[beforeCount++] = options.executable;
		version (D_BetterC) {
		} else {
			if (spec.kind == MediaKind.highlight && !spec.language.length)
				before[beforeCount++] = automaticGcArgument();
			before[beforeCount++] = jsEngineArgument.ptr;
		}
		before[beforeCount++] = options.packPath;
		before[beforeCount++] = options.regularFontPath;
		before[beforeCount++] = options.monoFontPath;
		before[beforeCount++] = options.mathFontDirectory;
		// Numeric/key strings are built before fork; the child receives its
		// private copy. Optional limits preserve the single shared budget.
		const(char)*[9] after;
		after[0] = cache.directory();
		after[1] = mediaKindName(spec.kind).ptr;
		after[2] = width.ptr;
		after[3] = height.ptr;
		after[4] = language.ptr;
		after[5] = bytes.ptr;
		after[6] = entries.ptr;
		size_t count = 7;
		if (spec.kind == MediaKind.inlineMath) {
			const n = snprintf(fontSize.ptr, fontSize.length, "%u", spec.fontSize);
			if (n <= 0 || n >= fontSize.length)
				return process.reject("Invalid inline math font size");
			display[0] = spec.displayMath ? '1' : '0';
			display[1] = 0;
			after[count++] = fontSize.ptr;
			after[count++] = display.ptr;
		}
		return process.start(cache.directory(), source,
				before[0 .. beforeCount], after[0 .. count], options.timeoutMs);
	}
}
