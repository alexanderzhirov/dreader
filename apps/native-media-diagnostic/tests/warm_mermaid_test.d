/// Actual pinned Mermaid warm process vs independent one-shot reference.
/// This parent contains no JS and obtains only validated cache records.
module warm_mermaid_test;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;
import reader.native_diagrams : DiagramCache, DiagramJob, WorkerOptions,
	SvgData, CacheStatus, JobStatus;
import reader.native_diagrams.warm_process : WarmDiagramProcess;
import reader.native_diagrams.warm_protocol : warmMaxRenders;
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
import std.format : format;

private enum string first = "flowchart TD\n A[\"Локальный документ\"] --> B[\"Чтение\"]\n";
private enum string second = "---\nconfig:\n  theme: dark\n  flowchart:\n    curve: linear\n---\n"
	~ "flowchart LR\n A[\"Вторая схема\"] --> B[\"Другие данные\"]\n";
private enum string third = "flowchart TD\n A[\"Третья схема\"] --> B[\"Чистая тема\"]\n";
private enum string elk = "---\nconfig:\n  layout: elk\n---\nflowchart LR\n  A[\"Документ\"] --> B{\"Кеш?\"}\n" ~ "  B -->|Да| C[\"Читать\"]\n  B -->|Нет| D[\"Worker\"]\n  D --> C\n";

private void awaitSuccess(Job)(ref Job job)
{
	StopWatch clock = StopWatch(AutoStart.yes);
	for (;;) {
		const status = job.poll();
		if (status == JobStatus.succeeded)
			return;
		enforce(status == JobStatus.running, job.error().fromStringz.idup);
		enforce(clock.peek.total!"msecs" < 180_000, "actual worker deadline");
		Thread.sleep(10.msecs);
	}
}

private int applicationMain(int argc, char** argv)
{
	if (argc != 5 && argc != 6) {
		stderr.writeln(
				"Usage: warm-mermaid-test WORKER PACK FONT NEW_RESULT_DIR [--ordinary-only|--warm-elk|--series]");
		return 2;
	}
	try {
		const flag = argc == 6 ? argv[5].fromStringz : "";
		const bool ordinaryOnly = flag == "--ordinary-only",
			warmElk = flag == "--warm-elk", series = flag == "--series";
		enforce(!flag.length || ordinaryOnly || warmElk || series, "invalid test option");
		enforce(setpriority(PRIO_PROCESS, 0, 10) == 0, "cannot lower test lane priority");
		auto root = argv[4].fromStringz.idup;
		enforce(!exists(root), "result directory already exists");
		mkdir(root);
		auto warmDir = buildPath(root, "warm-cache"), coldDir = buildPath(root, "cold-cache");
		mkdir(warmDir);
		mkdir(coldDir);
		auto warmCache = new DiagramCache, coldCache = new DiagramCache;
		enforce(warmCache.configure(warmDir.toStringz)
				&& coldCache.configure(coldDir.toStringz), "cannot configure actual caches");
		WorkerOptions options = WorkerOptions(argv[1], argv[2], argv[3], 120_000);
		size_t starts, stops, peak, reuses;
		auto warm = new WarmDiagramProcess(delegate void() nothrow @nogc {
			++starts;
			if (starts - stops > peak)
				peak = starts - stops;
		}, delegate void() nothrow @nogc { ++stops; });
		scope (exit)
			warm.close();
		string[] sources = warmElk ? [first, elk] : (ordinaryOnly ? [
			first, second, third
		] : [first, second, third, elk]);
		if (series) {
			sources = [first, second, third];
			foreach (i; 3 .. 64)
				sources ~= format("flowchart TD\n A[Series node %s] --> B[Ready %s]\n", i, i);
		}
		double warmTotal = 0, coldTotal = 0;
		size_t requestsInRealm;
		foreach (i, source; sources) {
			write(buildPath(root, "source-" ~ i.to!string ~ ".mmd"), source);
			// Cold and warm timed runs are intentionally separate; exact
			// records are checked afterward independent of time/RSS.
			StopWatch timer = StopWatch(AutoStart.yes);
			enforce(warm.start(warmCache, source, options), warm.error.fromStringz.idup);
			awaitSuccess(warm);
			const warmMs = timer.peek.total!"usecs" / 1000.0;
			const reuse = warm.libraryReused;
			reuses += reuse;
			warmTotal += warmMs;
			if (warm.launched)
				requestsInRealm = 0;
			++requestsInRealm;
			if (i == 0)
				enforce(warm.launched && !reuse, "first request was not cold");
			if (i == 1)
				enforce(!warm.launched && reuse,
						"second distinct diagram did not reuse actual library");
			if (requestsInRealm == warmMaxRenders)
				enforce(!warm.ownsProcess, "request quota did not retire worker");
			if (!series && !warmElk && source != elk && i + 1 < warmMaxRenders)
				enforce(warm.ownsProcess, "loaded library was not retained below its quota");
			// ELK does not itself require retirement: the same measured
			// RSS policy applies to both engines. The test runner checks
			// actual RSS/retire pairs in the child log.
			SvgData actual;
			enforce(warmCache.load(source, actual, false) == CacheStatus.hit
					&& actual.text.length, "series request must publish exact record");
			writeln("WARM_REAL request=", i + 1, " elapsed_ms=", warmMs,
					" reused=", reuse, " new_process=", warm.launched,
					" retained=", warm.ownsProcess, " realm_requests=", requestsInRealm);
		}
		warm.close();
		enforce(starts == stops && peak == 1 && reuses >= 1, "warm child lifecycle/reuse counters");
		foreach (i, source; sources) {
			if (series && i > 2 && i + 1 != sources.length)
				continue; // independent cold endpoints
			DiagramJob cold;
			scope (exit)
				cold.close();
			StopWatch timer = StopWatch(AutoStart.yes);
			enforce(cold.start(coldCache, source, options), cold.error.fromStringz.idup);
			awaitSuccess(cold);
			const coldMs = timer.peek.total!"usecs" / 1000.0;
			coldTotal += coldMs;
			SvgData a, b;
			enforce(warmCache.load(source, a) == CacheStatus.hit && coldCache.load(source,
					b) == CacheStatus.hit, "actual cache record missing");
			enforce(a.text == b.text,
					"warm SVG differs from cold independent Realm for source " ~ i.to!string);
			write(buildPath(root, "warm-" ~ i.to!string ~ ".svg"), a.text);
			write(buildPath(root, "cold-" ~ i.to!string ~ ".svg"), b.text);
			writeln("WARM_REFERENCE request=", i + 1, " elapsed_ms=", coldMs,
					" exact=", a.text.length);
		}
		// A repeated source on persistent storage is a cache hit, not
		// evidence of module reuse. Verify it independently.
		SvgData repeated;
		enforce(warmCache.load(first, repeated) == CacheStatus.hit
				&& repeated.text.length, "exact repeat did not hit persistent cache");
		writeln("WARM_REAL PASS requests=", sources.length, " actual_reuses=",
				reuses, " children_started=", starts, " children_reaped=",
				stops, " warm_ms=", warmTotal, " cold_ms=", coldTotal, " repeated_cache_hit=1");
		return 0;
	} catch (Exception error) {
		stderr.writeln("WARM_REAL FAIL ", error.msg);
		return 1;
	}
}
