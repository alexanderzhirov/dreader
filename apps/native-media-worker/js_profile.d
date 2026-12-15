/// Opt-in CPU/GC observation of real local JS jobs. The observer lives
/// in the child worker, not the reader or the JavaScript-visible runtime.
/// Normal phase/timeline observation never forces a collection. Retention
/// probing is a distinct, explicitly requested diagnostic experiment.
module js_profile;

import core.memory : GC;
import core.stdc.stdio : fprintf, stderr;
import core.stdc.stdlib : getenv;
import core.stdc.string : strcmp;
import js_heap_sample : JsHeapSample;

final class WorkerJsProfile {
	private JsHeapSample initial;
	private bool lifecycle, collectAtPhases;

	private static bool flag(const(char)* name) nothrow @nogc
	{
		auto value = getenv(name);
		return value !is null && strcmp(value, "1") == 0;
	}

	static bool lifecycleRequested() nothrow @nogc
	{
		return flag("PB740_JS_LIFECYCLE");
	}

	static bool retentionRequested() nothrow @nogc
	{
		return flag("PB740_JS_PROFILE_COLLECT");
	}

	static bool requested() nothrow @nogc
	{
		return flag("PB740_JS_PROFILE") || lifecycleRequested || retentionRequested;
	}

	this()
	{
		collectAtPhases = retentionRequested;
		lifecycle = lifecycleRequested || collectAtPhases;
		initial = JsHeapSample.capture();
	}

	void checkpoint(string stage, string detail)
	{
		const sample = JsHeapSample.capture(lifecycle);
		if (!detail.length)
			detail = "-";
		fprintf(stderr, "JS_PHASE stage=%.*s detail=%.*s",
				cast(int) stage.length, stage.ptr, cast(int) detail.length, detail.ptr);
		sample.writeMetrics(initial);
		// Force only at genuine session boundaries in a separate diagnostic,
		// not on the hot path and never in a plain/lifecycle benchmark.
		if (collectAtPhases && (stage == "highlight_library_end"
				|| stage == "highlight_render_end" || stage == "highlight_session_released"
				|| stage == "mermaid_library_end" || stage == "mermaid_render_end"
				|| stage == "mermaid_session_released")) {
			fprintf(stderr, "JS_RETAINED stage=%.*s point=before",
					cast(int) stage.length, stage.ptr);
			sample.writeMetrics(initial);
			GC.collect();
			const retained = JsHeapSample.capture(true);
			fprintf(stderr, "JS_RETAINED stage=%.*s point=collected",
					cast(int) stage.length, stage.ptr);
			retained.writeMetrics(initial);
		}
	}

	void budgetCheckpoint(size_t instructions, size_t logicalBytes)
	{
		const sample = JsHeapSample.capture(true);
		fprintf(stderr, "JS_HEAP_SAMPLE instructions=%zu logical_bytes=%zu",
				instructions, logicalBytes);
		sample.writeMetrics(initial);
	}
}
