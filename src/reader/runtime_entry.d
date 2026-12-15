/** Local applications share their command-line entry contract between BetterC
 *  and the full D runtime. The renderer's per-frame code remains independent
 *  of runtime startup and of the optional diagnostic instrumentation.
 */
module reader.runtime_entry;

version (D_BetterC) {
	// BetterC deliberately has no Druntime dependency.
} else {
	import core.memory : GC;
	import core.stdc.stdio : fflush, fprintf, stderr, stdout;
	import core.stdc.stdlib : getenv;
	import core.sys.posix.unistd : getpid;
	import core.time : MonoTime, Duration;

	private struct RuntimeSample {
		MonoTime time;
		GC.Stats heap;
		GC.ProfileStats profile;

		static RuntimeSample capture() @nogc nothrow
		{
			return RuntimeSample(MonoTime.currTime, GC.stats(), GC.profileStats());
		}

		void log(const(char)* phase, const ref RuntimeSample initial) const @nogc nothrow
		{
			// Preserve whole application log lines when stdout and stderr share a sink.
			fflush(stdout);
			fprintf(stderr, "D_RUNTIME_GC phase=%s pid=%d elapsed_us=%lld used_bytes=%zu free_bytes=%zu "
					~ "allocated_thread_bytes=%llu collections=%zu collection_us=%lld pause_us=%lld "
					~ "max_pause_us=%lld max_collection_us=%lld\n", phase, getpid(),
					(time - initial.time).total!"usecs", heap.usedSize, heap.freeSize,
					heap.allocatedInCurrentThread - initial.heap.allocatedInCurrentThread,
					profile.numCollections - initial.profile.numCollections,
					(profile.totalCollectionTime - initial.profile.totalCollectionTime)
						.total!"usecs", (profile.totalPauseTime - initial.profile.totalPauseTime).total!"usecs",
					profile.maxPauseTime.total!"usecs", profile.maxCollectionTime.total!"usecs");
		}
	}

	private bool traceRuntime() @nogc nothrow
	{
		const value = getenv("PB740_D_RUNTIME_STATS");
		return value !is null && value[0] == '1' && value[1] == '\0';
	}

	int runFullEntry(alias run)(string[] arguments)
	{
		const trace = traceRuntime;
		RuntimeSample initial;
		if (trace) {
			initial = RuntimeSample.capture;
			initial.log("BEGIN", initial);
		}
		scope (exit) {
			if (trace)
				RuntimeSample.capture.log("END", initial);
		}

		// Let command-line clients migrate independently. Existing readers use
		// borrowed NUL-terminated argv strings, so make that boundary explicit
		// while entering via D's ordinary runtime-initializing main.
		static if (__traits(compiles, run(0, cast(char**) null))) {
			import std.algorithm.iteration : map;
			import std.array : array;
			import std.string : toStringz;

			auto argv = arguments.map!toStringz.array;
			argv ~= null;
			return run(cast(int) arguments.length, cast(char**) argv.ptr);
		} else {
			return run();
		}
	}
}

/// Define precisely one main function per standalone client.
mixin template RuntimeEntry(alias run) {
	version (D_BetterC) {
		extern (C) int main(int argc, char** argv)
		{
			static if (__traits(compiles, run(argc, argv))) {
				return run(argc, argv);
			} else {
				return run();
			}
		}
	} else {
		int main(string[] arguments)
		{
			import reader.runtime_entry : runFullEntry;

			return runFullEntry!run(arguments);
		}
	}
}
