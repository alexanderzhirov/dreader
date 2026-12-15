/// Paired, real local renderer throughput experiment. Each run starts from
/// an empty content cache and verifies both records, not synthetic sleep jobs.
module native_queue_benchmark;

import dreader.session : NativeReaderSession, NativeSessionOptions, NativeSessionTick;
import dreader.media.controller : QueueOptions;
import reader.native_diagrams : WorkerOptions;
import reader.native_media : MediaWorkerOptions;
import core.thread : Thread;
import core.time : msecs;
import std.datetime.stopwatch : StopWatch, AutoStart;
import std.file : mkdir, exists, write;
import std.path : buildPath;
import std.string : toStringz;
import std.conv : to;
import std.exception : enforce;
import std.stdio : writefln, stderr;

private enum documentSource = "# Render throughput\n\n"
	~ "$$\n\\sum_{j=1}^{20} j=\\frac{20(21)}{2}\n$$\n\n" ~ "$$\n\\sqrt{a^2+b^2}+\\frac{3}{5}\n$$\n";

int main(string[] args)
{
	if (args.length != 9) {
		stderr.writeln(
				"Usage: queue-benchmark regular mono mermaid-pack media-pack math-font-dir worker new-output runs");
		return 2;
	}
	try {
		const output = args[7];
		const runs = args[8].to!uint;
		enforce(runs >= 1 && runs <= 5 && !exists(output), "Invalid new output/run count");
		mkdir(output);
		auto document = buildPath(output, "benchmark.md");
		write(document, documentSource);

		NativeSessionOptions options;
		options.regularFontPath = args[1].toStringz;
		options.monoFontPath = args[2].toStringz;
		options.background = true;
		options.localImages = false;
		options.restoreBookmark = false;
		options.queue = QueueOptions(WorkerOptions(args[6].toStringz,
				args[3].toStringz, args[2].toStringz, 120_000), MediaWorkerOptions(args[6].toStringz,
				args[4].toStringz, args[1].toStringz, args[2].toStringz,
				args[5].toStringz, 120_000), 1);

		foreach (run; 0 .. runs) {
			// Alternate order; each comparison uses different empty caches.
			auto order = run % 2 ? [2u, 1u] : [1u, 2u];
			foreach (lanes; order) {
				const cache = buildPath(output, "cache-" ~ run.to!string ~ "-" ~ lanes.to!string);
				mkdir(cache);
				options.cacheDirectory = cache.toStringz;
				options.queue.maxWorkers = lanes;
				auto session = new NativeReaderSession;
				scope (exit)
					session.close();
				StopWatch elapsed = StopWatch(AutoStart.yes);
				enforce(session.open(document.toStringz, options), "Cannot open benchmark document");
				while (session.busy) {
					const event = session.tick();
					enforce(event != NativeSessionTick.error
							&& event != NativeSessionTick.jobFailed, "Background renderer failed");
					enforce(elapsed.peek.total!"msecs" < 180_000, "Render benchmark timeout");
					Thread.sleep(5.msecs);
				}
				const duration = elapsed.peek.total!"usecs" / 1000.0;
				auto stats = session.queueStats;
				enforce(stats.started == 2 && stats.ready == 2 && stats.failed == 0
						&& stats.processesStarted == 2 && stats.peakConcurrentProcesses == lanes
						&& session.mediaStats.mathHits == 2,
						"Did not render both real formulas via the configured number of workers");
				writefln("QUEUE_BENCH run=%s lanes=%s elapsed_ms=%.3f ready=%s peak_processes=%s",
						run + 1, lanes, duration, stats.ready, stats.peakConcurrentProcesses);
				session.close();
			}
		}
		return 0;
	} catch (Exception failure) {
		stderr.writeln("QUEUE_BENCH FAIL: ", failure.msg);
		return 1;
	}
}
