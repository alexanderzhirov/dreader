/// Actual pinned highlight.js warm process vs independent one-shot workers.
/// This parent contains no JS and obtains only validated cache records.
module warm_highlight_test;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;
import reader.native_media : MediaCache, MediaJob, MediaWorkerOptions,
	MediaData, MediaSpec, MediaKind, CacheStatus, JobStatus;
import reader.native_media.warm_highlight : WarmHighlightProcess, encodeHighlightPayload;
import core.sys.posix.sys.resource : setpriority, PRIO_PROCESS;
import core.thread : Thread;
import core.time : msecs;
import std.datetime.stopwatch : StopWatch, AutoStart;
import std.stdio : writeln, stderr;
import std.string : fromStringz, toStringz;
import std.file : mkdir, exists, write;
import std.path : buildPath;
import std.exception : enforce;
import std.conv : to;

private struct Block {
	string language, source;
}

/// Explicit languages, an unknown language and CRLF (deterministic raw
/// fallbacks). Automatic detection is not a warm request.
private immutable Block[] blocks = [
	Block("bash", "#!/bin/sh\nset -eu\nfor f in *.md; do\n  echo \"$f\"\ndone\n"),
	Block("d", "import std.stdio;\n\nvoid main() {\n    writeln(\"Привет\");\n}\n"),
	Block("python", "def area(r: float) -> float:\n    return 3.14159 * r * r\n"),
	Block("json", "{\n  \"name\": \"dreader\",\n  \"lanes\": [0, 1],\n  \"warm\": true\n}\n"),
	Block("sql", "SELECT id, title FROM documents WHERE size > 1024 ORDER BY title;\n"),
	Block("javascript", "const total = items.reduce((sum, x) => sum + x.price, 0);\nconsole.log(total);\n"),
	Block("no-such-language", "plain words only\n"),
	Block("c", "int main(void) {\r\n    return 0;\r\n}\r\n"),
];

private void awaitSuccess(Job)(ref Job job)
{
	StopWatch clock = StopWatch(AutoStart.yes);
	for (;;) {
		const status = job.poll();
		if (status == JobStatus.succeeded)
			return;
		enforce(status == JobStatus.running, job.error().fromStringz.idup);
		enforce(clock.peek.total!"msecs" < 180_000, "actual worker deadline");
		Thread.sleep(2.msecs);
	}
}

private MediaSpec specOf(const Block block)
{
	return MediaSpec(MediaKind.highlight, 0, 0, block.language);
}

private int applicationMain(int argc, char** argv)
{
	if (argc != 7) {
		stderr.writeln(
				"Usage: warm-highlight-test WORKER PACK REGULAR MONO MATH_FONT_DIR NEW_RESULT_DIR");
		return 2;
	}
	try {
		enforce(setpriority(PRIO_PROCESS, 0, 10) == 0, "cannot lower test lane priority");
		auto root = argv[6].fromStringz.idup;
		enforce(!exists(root), "result directory already exists");
		mkdir(root);
		auto warmDir = buildPath(root, "warm-cache"), coldDir = buildPath(root, "cold-cache");
		mkdir(warmDir);
		mkdir(coldDir);
		auto warmCache = new MediaCache, coldCache = new MediaCache;
		enforce(warmCache.configure(warmDir.toStringz)
				&& coldCache.configure(coldDir.toStringz), "cannot configure actual caches");
		auto options = MediaWorkerOptions(argv[1], argv[2], argv[3], argv[4], argv[5], 120_000);
		size_t starts, stops, peak, reuses;
		auto warm = new WarmHighlightProcess(delegate void() nothrow @nogc {
			++starts;
			if (starts - stops > peak)
				peak = starts - stops;
		}, delegate void() nothrow @nogc { ++stops; });
		scope (exit)
			warm.close();

		double warmTotal = 0, coldTotal = 0, firstMs = 0;
		foreach (i, block; blocks) {
			StopWatch timer = StopWatch(AutoStart.yes);
			enforce(warm.start(warmCache, encodeHighlightPayload(block.language,
					block.source), options), warm.error.fromStringz.idup);
			awaitSuccess(warm);
			const warmMs = timer.peek.total!"usecs" / 1000.0;
			const reuse = warm.libraryReused;
			reuses += reuse;
			warmTotal += warmMs;
			if (i == 0) {
				enforce(warm.launched && !reuse, "first request was not cold");
				firstMs = warmMs;
			} else
				enforce(!warm.launched && reuse,
						"block " ~ i.to!string ~ " did not reuse the loaded library");
			enforce(warm.ownsProcess, "loaded library was not retained below its quota");
			writeln("WARM_HIGHLIGHT request=", i + 1, " language=", block.language.length ? block.language : "auto",
					" elapsed_ms=", warmMs, " reused=", reuse, " new_process=",
					warm.launched, " markup_bytes=", warm.payloadBytes);
		}
		// Automatic detection is refused up front; the live child survives.
		enforce(!warm.start(warmCache, encodeHighlightPayload("", "x = 1\n"), options)
				&& warm.ownsProcess, "automatic detection must stay on the one-shot worker");
		// An exact repeat is a cache hit answered by the same live child.
		enforce(warm.start(warmCache, encodeHighlightPayload(blocks[0].language,
				blocks[0].source), options), warm.error.fromStringz.idup);
		awaitSuccess(warm);
		enforce(warm.cacheHit && !warm.launched && warm.ownsProcess,
				"exact repeat was not a retained cache hit");
		warm.close();
		enforce(starts == 1 && starts == stops && peak == 1
				&& reuses + 1 == blocks.length, "warm child lifecycle/reuse counters");

		foreach (i, block; blocks) {
			MediaJob cold;
			scope (exit)
				cold.close();
			StopWatch timer = StopWatch(AutoStart.yes);
			enforce(cold.start(coldCache, specOf(block), block.source,
					options), cold.error.fromStringz.idup);
			awaitSuccess(cold);
			coldTotal += timer.peek.total!"usecs" / 1000.0;
			MediaData a, b;
			enforce(warmCache.load(specOf(block), block.source,
					a) == CacheStatus.hit && coldCache.load(specOf(block), block.source,
					b) == CacheStatus.hit, "actual cache record missing");
			enforce(a.rawFallback == b.rawFallback && a.markup == b.markup,
					"warm record differs from cold independent Realm for block " ~ i.to!string);
			write(buildPath(root, "warm-" ~ i.to!string ~ ".txt"), a.markup);
		}
		writeln("WARM_HIGHLIGHT PASS blocks=", blocks.length, " reuses=",
				reuses, " children_started=", starts, " first_ms=",
				firstMs, " warm_ms=", warmTotal, " cold_ms=", coldTotal, " warm_after_first_avg_ms=",
				(warmTotal - firstMs) / (blocks.length - 1), " cold_avg_ms=",
				coldTotal / blocks.length);
		return 0;
	} catch (Exception error) {
		stderr.writeln("WARM_HIGHLIGHT FAIL ", error.msg);
		return 1;
	}
}
