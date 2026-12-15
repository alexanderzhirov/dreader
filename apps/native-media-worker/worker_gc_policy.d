/// Scoped fallback for isolated local media. The foreground job launcher
/// passes the selected workload's DRT option before runtime initialization.
/// The direct automatic-highlight path retains its established memory policy.
/// Reader/runtime defaults remain unchanged: this module is linked only
/// into the media worker.
module worker_gc_policy;

import reader.native_diagrams.gc_policy : automaticGcOptions;

extern (C) __gshared string[] rt_options = ["gcopt=" ~ automaticGcOptions];

/// Record the effective runtime configuration in diagnostic runs, not
/// merely the embedded default (a developer may override it via DRT CLI).
void logWorkerGcPolicy() nothrow @nogc
{
	import core.gc.config : config;
	import core.stdc.stdio : fprintf, stderr;
	import core.stdc.stdlib : getenv;
	import core.stdc.string : strcmp;

	auto flag = getenv("PB740_D_RUNTIME_STATS");
	if (flag is null || strcmp(flag, "1") != 0)
		return;
	fprintf(stderr, "JS_GC_POLICY collector=%.*s heap_factor=%.3f min_pool_bytes=%zu inc_pool_bytes=%zu max_pool_bytes=%zu parallel_max=%u\n",
			cast(int) config.gc.length, config.gc.ptr,
			cast(double) config.heapSizeFactor, config.minPoolSize,
			config.incPoolSize, config.maxPoolSize, config.parallel);
}
