/// Linux process / D runtime observation. Called only in an opted-in
/// child-process diagnostic; it neither retains JS pointers nor allocates
/// through the D GC while observing it.
module js_heap_sample;

import core.memory : GC;
import core.time : MonoTime;
import core.sys.posix.sys.resource : rusage, getrusage, RUSAGE_SELF;
import core.stdc.stdio : fopen, fclose, fgets, fprintf, stderr;
import core.stdc.string : strncmp;

private size_t currentRssKiB() nothrow @nogc
{
	auto file = fopen("/proc/self/status", "r");
	if (file is null)
		return 0;
	scope (exit)
		fclose(file);
	char[256] line;
	while (fgets(line.ptr, cast(int) line.length, file) !is null) {
		if (strncmp(line.ptr, "VmRSS:", 6) != 0)
			continue;
		size_t value;
		foreach (c; line[6 .. $]) {
			if (c == '\0')
				break;
			if (c >= '0' && c <= '9')
				value = value * 10 + c - '0';
			else if (value)
				break;
		}
		return value;
	}
	return 0;
}

struct JsHeapSample {
	MonoTime time;
	GC.Stats heap;
	GC.ProfileStats collection;
	long userUs, systemUs;
	long peakRssKiB;
	size_t rssKiB;

	static JsHeapSample capture(bool currentRss = false) nothrow @nogc
	{
		JsHeapSample result;
		result.time = MonoTime.currTime;
		result.heap = GC.stats();
		result.collection = GC.profileStats();
		rusage stats;
		if (getrusage(RUSAGE_SELF, &stats) == 0) {
			result.userUs = cast(long) stats.ru_utime.tv_sec * 1_000_000 + stats.ru_utime.tv_usec;
			result.systemUs = cast(long) stats.ru_stime.tv_sec * 1_000_000 + stats.ru_stime.tv_usec;
			result.peakRssKiB = stats.ru_maxrss;
		} else
			result.userUs = result.systemUs = -1;
		if (currentRss)
			result.rssKiB = currentRssKiB();
		return result;
	}

	void writeMetrics(const ref JsHeapSample initial) const nothrow @nogc
	{
		const user = userUs < 0 || initial.userUs < 0 ? -1 : userUs - initial.userUs;
		const system = systemUs < 0 || initial.systemUs < 0 ? -1 : systemUs - initial.systemUs;
		fprintf(stderr, " elapsed_us=%lld cpu_user_us=%lld cpu_system_us=%lld rss_kib=%zu peak_rss_kib=%lld gc_used_bytes=%zu gc_free_bytes=%zu gc_allocated_bytes=%llu gc_collections=%zu gc_pause_us=%lld gc_max_pause_us=%lld gc_collection_us=%lld\n",
				(time - initial.time).total!"usecs", user, system, rssKiB, peakRssKiB,
				heap.usedSize, heap.freeSize, heap.allocatedInCurrentThread - initial.heap.allocatedInCurrentThread,
				collection.numCollections,
				collection.totalPauseTime.total!"usecs", collection.maxPauseTime.total!"usecs",
				collection.totalCollectionTime.total!"usecs");
	}
}
