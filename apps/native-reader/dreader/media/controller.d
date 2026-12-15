/// Bounded visible-first coordinator for isolated local render workers.
/// The queue owns GC source snapshots, not layout objects; work on old pages
/// may populate the content cache without accessing a stale DOM.
module dreader.media.controller;

public import dreader.media.queue.types : QueueOptions, QueueKind, QueueEvent,
	QueueMetrics, maxRenderWorkers;
import dreader.media.queue.types : RecordKey, kindName, queueKind, getKey,
	RenderRequest, RenderCompletion;
import dreader.media.queue.worker : WorkerLane;
import dreader.media.queue.config : QueueConfiguration;
import dreader.media.queue.memory : secondLaneMemoryAvailable, availableMemory,
	secondLaneMinAvailableKiB, MemorySource;
import dreader.media.queue.rest : LaneRest;
import dreader.diagrams.plan : DiagramState, DiagramProbe, DiagramPlanEntry;
import reader.native_diagrams.eviction : cacheHasRoom, maximumCacheRecordBytes;
import pbengine.dom : Document, NodeId;
import reader.native_diagrams : DiagramCache, CacheStatus, SvgData, nativeDiagramVersion;
import reader.native_media : MediaCache, MediaSpec;
import reader.native_media.warm_highlight : warmHighlightEligible;
import dreader.diagrams.source : MermaidSource, extractMermaidSource;
import dreader.media.provider : MediaBlocks, extractMediaSource, MediaSource;
import dreader.diagrams.provider : PendingDiagram;
import dreader.media.types : PendingMedia;
import core.stdc.stdio : printf;
import core.time : MonoTime, msecs;

final class NativeRenderQueue {
	private DiagramCache mermaidCache;
	private MediaCache mediaCache;
	private QueueConfiguration configuration;
	private WorkerLane[maxRenderWorkers] lanes;
	private RenderRequest[maxRenderWorkers] active;
	// Document lifetime, not a ring: no failed diagram loops in background.
	private bool[RecordKey] visibleFailures, prerenderFailures;
	private bool[maxRenderWorkers] visibleActive, preempted;
	private bool visibleWaiting, cacheBlocked;
	private LaneRest highlightLaneRest; // background work on the last lane
	private void delegate(string, DiagramState) diagramChanged;
	private QueueMetrics counters;

	bool configure(const(char)* directory, const ref QueueOptions opts)
	{
		close();
		try {
			configuration = new QueueConfiguration(directory, opts);
			highlightLaneRest.configure(opts.secondLaneQuietMsecs.msecs,
					opts.secondLaneQuietMaxMsecs.msecs);
			mermaidCache = new DiagramCache;
			mediaCache = new MediaCache;
			if (!mermaidCache.configure(configuration.cachePath, nativeDiagramVersion, opts.cacheLimits)
					|| !mediaCache.configure(configuration.cachePath, opts.cacheLimits)) {
				close();
				return false;
			}
			if (opts.maxWorkers > 1 && opts.warmMermaid && opts.prerenderMermaid) {
				const memory = availableMemory();
				printf("QUEUE kind=mermaid prerender_memory_available_kib=%llu min_kib=%llu source=%s status=%s\n",
						memory.kib, secondLaneMinAvailableKiB,
						memory.source == MemorySource.kernel
						? "kernel".ptr : memory.source == MemorySource.estimated ? "estimated".ptr : "unknown".ptr,
						!memory.known ? "unknown-single-lane".ptr : memory.kib < secondLaneMinAvailableKiB
						? "insufficient-single-lane".ptr : "admissible".ptr);
			}
			foreach (i; 0 .. opts.maxWorkers) {
				lanes[i] = new WorkerLane(configuration, opts.warmMermaid,
						i + 1 == opts.maxWorkers && opts.warmHighlight);
				lanes[i].start();
			}
			return true;
		} catch (Exception error) {
			printf("QUEUE status=configure-failed reason=%.*s\n",
					cast(int) error.msg.length, error.msg.ptr);
			close();
			return false;
		}
	}

	@property bool busy() const
	{
		foreach (request; active)
			if (request !is null)
				return true;
		return false;
	}

	@property QueueKind runningKind() const
	{
		foreach (request; active)
			if (request !is null)
				return request.kind;
		return QueueKind.none;
	}

	@property const(QueueMetrics) stats() const
	{
		QueueMetrics snapshot = counters;
		if (configuration !is null) {
			snapshot.peakConcurrentProcesses = configuration.peakConcurrentProcesses;
			snapshot.liveProcesses = configuration.currentProcesses;
		}
		snapshot.warmLaneZero = capacity > 1 && lanes[0]!is null && lanes[0].holdsWarmMermaid;
		return snapshot;
	}

	@property size_t activeCount() const
	{
		size_t count;
		foreach (request; active)
			if (request !is null)
				++count;
		return count;
	}

	private size_t capacity() const
	{
		return configuration is null ? 0 : configuration.options.maxWorkers;
	}

	/// Explicit lifecycle: first interrupt all lanes, then join all lanes.
	/// No blocking external cleanup is delegated to the GC finalizer.
	void close()
	{
		foreach (lane; lanes)
			if (lane !is null)
				lane.requestStop();
		foreach (ref lane; lanes)
			if (lane !is null) {
				lane.join();
				lane = null;
			}
		active[] = null;
		mermaidCache = null;
		mediaCache = null;
		configuration = null;
		counters = QueueMetrics.init;
		visibleFailures = null;
		prerenderFailures = null;
		visibleActive[] = false;
		preempted[] = false;
		visibleWaiting = cacheBlocked = false;
		diagramChanged = null;
		highlightLaneRest.reset();
	}

	void observeDiagrams(void delegate(string, DiagramState) observer)
	{
		diagramChanged = observer;
	}

	private void note(const RenderRequest request, DiagramState state)
	{
		if (request.kind == QueueKind.mermaid && diagramChanged !is null)
			diagramChanged(request.source, state);
	}

	private bool knownFailure(const ref RecordKey key)
	{
		if (key in visibleFailures) {
			++counters.suppressed;
			return true;
		}
		return false; // speculative failure may get one explicit visible retry
	}

	@property bool prerenderStopped() const
	{
		return cacheBlocked;
	}

	private void stopPrerender()
	{
		if (cacheBlocked)
			return;
		cacheBlocked = true;
		++counters.prerenderBlocked;
		printf("QUEUE kind=mermaid status=prerender-cache-full\n");
	}

	@property bool prerenderEnabled() const
	{
		return configuration !is null && configuration.options.warmMermaid
			&& configuration.options.prerenderMermaid;
	}

	void beginVisible()
	{
		visibleWaiting = false;
	}

	// Submit every visible source, including promotion of speculative work.
	// Cancel only after all visible sections were considered.
	void finishVisible()
	{
		if (!visibleWaiting || !capacity)
			return;
		const i = capacity - 1;
		if (active[i] is null || !active[i].speculative || visibleActive[i] || preempted[i])
			return;
		preempted[i] = true;
		lanes[i].preempt();
		highlightLaneRest.preempted(MonoTime.currTime);
		printf("QUEUE kind=mermaid status=prerender-preempt lane=%zu rest_ms=%lld\n",
				i, highlightLaneRest.period.total!"msecs");
	}

	@property bool visibleBusy() const
	{
		return visibleOutstanding;
	}

	private bool visibleOutstanding() const
	{
		if (visibleWaiting)
			return true;
		foreach (i; 0 .. capacity)
			if (active[i]!is null && visibleActive[i])
				return true;
		return false;
	}

	private bool alreadyActive(const ref RecordKey key) const
	{
		// Serializes the exact filename even in case of a rare source hash
		// collision. Cache.load still validates actual version/source bytes.
		foreach (request; active)
			if (request !is null && request.key == key)
				return true;
		return false;
	}

	private bool enqueue(QueueKind kind, RecordKey key, const(char)[] source,
			MediaSpec spec = MediaSpec.init, bool force = false)
	{
		if (!source.length)
			return false;
		foreach (i; 0 .. capacity) {
			if (active[i] is null || active[i].key != key)
				continue;
			if (active[i].source == source) {
				visibleActive[i] = true;
				highlightLaneRest.visible(MonoTime.currTime);
			} else
				visibleWaiting = true;
			return false;
		}
		if (knownFailure(key))
			return false;
		RenderRequest request;
		// Mermaid prefers the warm lane zero; other kinds take it last, and
		// never while it holds a loaded Mermaid child: they wait for another
		// lane instead of closing the library (seconds to reload on PB740).
		const keepWarm = kind != QueueKind.mermaid && capacity > 1
			&& lanes[0]!is null && lanes[0].holdsWarmMermaid;
		// Explicit-language code blocks run only on the lane that keeps
		// highlight.js loaded: after the first block each costs a render
		// there, far less than a cold library load on another lane.
		const highlightLane = capacity ? capacity - 1 : 0;
		const warmOnly = kind == QueueKind.highlight && warmHighlightEligible(spec) && capacity
			&& lanes[highlightLane]!is null && lanes[highlightLane].keepsWarmHighlight;
		// A lane runs one worker process at a time, so a one-shot job closes
		// the library its lane keeps loaded. Prefer an idle lane that keeps
		// none; only then reuse one whose library is cheaper to reload.
		const preferBare = kind != QueueKind.mermaid && !warmOnly;
		foreach (pass; 0 .. (preferBare ? 2 : 1))
			foreach (n; 0 .. capacity) {
				const i = kind == QueueKind.mermaid ? n : capacity - 1 - n;
				if (active[i]!is null || (i == 0 && keepWarm) || (warmOnly && i != highlightLane))
					continue;
				if (preferBare && pass == 0 && lanes[i].holdsWarmProcess)
					continue;
				if (request is null)
					request = new RenderRequest(kind, key, source, spec, force);
				if (!lanes[i].submit(request))
					continue;
				active[i] = request;
				visibleActive[i] = true;
				preempted[i] = false;
				highlightLaneRest.visible(MonoTime.currTime);
				note(request, DiagramState.rendering);
				++counters.started;
				++counters.byKind[cast(size_t) kind];
				if (activeCount > counters.peakActive)
					counters.peakActive = activeCount;
				printf("QUEUE kind=%s status=running source_bytes=%zu lane=%zu\n",
						kindName(kind), source.length, i);
				return true;
			}
		if (request !is null) {
			visibleFailures[key] = true;
			note(request, DiagramState.failed);
			++counters.failed;
			printf("QUEUE kind=%s status=start-failed reason=worker-threads-stopped\n",
					kindName(kind));
		} else
			visibleWaiting = true;
		return false;
	}

	/// A completion remains owned/visible until a reader tick acknowledges
	/// it. As a result navigation cannot accidentally consume a repaint.
	QueueEvent poll()
	{
		foreach (i; 0 .. capacity) {
			auto request = active[i];
			if (request is null)
				continue;
			RenderCompletion result;
			if (!lanes[i].take(result))
				continue;
			const visible = visibleActive[i], cancelled = preempted[i];
			active[i] = null;
			visibleActive[i] = preempted[i] = false;
			counters.processesStarted += result.processStarted;
			counters.cacheReused += result.reused;
			counters.warmReused += result.warmReused;
			if (result.event == QueueEvent.ready) {
				++counters.ready;
				if (request.speculative) {
					++counters.prerenderReady;
					// The last lane finished background work: rest briefly again.
					if (capacity == 2 && i == 1)
						highlightLaneRest.completed();
				}
				note(request, DiagramState.ready);
				printf("QUEUE kind=%s status=ready payload=%zu lane=%zu reused=%u warm=%u\n", kindName(request.kind),
						result.payload, i, cast(uint) result.reused, cast(uint) result.warmReused);
				// Offscreen completion needs no unrelated E Ink refresh.
				return visible ? QueueEvent.ready : (busy ? QueueEvent.running : QueueEvent.idle);
			} else if (cancelled) {
				++counters.prerenderPreempted;
				note(request, DiagramState.waiting);
				return busy ? QueueEvent.running : QueueEvent.idle;
			} else if (request.speculative) {
				// A speculative failure can be retried once if the
				// source later appears in a visible viewport.
				++counters.prerenderFailed;
				if (result.cacheRejected)
					stopPrerender();
				prerenderFailures[request.key] = true;
				note(request, DiagramState.failed);
				printf("QUEUE kind=%s status=prerender-failed job_status=%u reason=%.*s lane=%zu\n",
						kindName(request.kind),
						cast(uint) result.status, cast(int) result.reason.length,
						result.reason.length ? result.reason.ptr : "".ptr, i);
				return busy ? QueueEvent.running : QueueEvent.idle;
			} else {
				++counters.failed;
				visibleFailures[request.key] = true;
				note(request, DiagramState.failed);
				printf("QUEUE kind=%s status=failed job_status=%u reason=%.*s lane=%zu\n", kindName(request.kind),
						cast(uint) result.status, cast(int) result.reason.length,
						result.reason.length ? result.reason.ptr : "".ptr, i);
			}
			return result.event;
		}
		return busy ? QueueEvent.running : QueueEvent.idle;
	}

	private size_t speculativeLane() const
	{
		if (!prerenderEnabled || cacheBlocked || visibleWaiting)
			return size_t.max;
		if (active[0] is null)
			return 0;
		// Lane one is the last (highlight) lane: it rests after a preemption.
		if (capacity > 1 && active[1] is null && !visibleOutstanding && !(capacity == 2
				&& highlightLaneRest.resting(MonoTime.currTime)) && secondLaneMemoryAvailable())
			return 1;
		return size_t.max;
	}

	@property bool canPrerender() const
	{
		return speculativeLane() != size_t.max;
	}

	/// Called once per new source by the incremental document plan.
	DiagramProbe probeMermaid(const(char)[] source)
	{
		DiagramProbe result;
		char[4096] path;
		if (mermaidCache is null || !source.length || !mermaidCache.pathFor(source,
				path[]) || !getKey(path.ptr, result.key))
			return result;
		SvgData data;
		if (mermaidCache.load(source, data, false) == CacheStatus.hit)
			result.state = DiagramState.ready;
		else if ((result.key in visibleFailures) !is null || (result.key in prerenderFailures) !is null)
			result.state = DiagramState.failed;
		else {
			result.state = DiagramState.waiting;
			foreach (request; active)
				if (request !is null && request.key == result.key && request.source == source) {
					result.state = DiagramState.rendering;
					break;
				}
		}
		return result;
	}

	/// Fill free lanes with plan candidates, but never evict an existing
	/// cache record. The worker repeats the check atomically at publication.
	bool prerenderMermaid(const ref DiagramPlanEntry candidate)
	{
		const i = speculativeLane();
		if (i == size_t.max || alreadyActive(candidate.key))
			return false;
		// Reserve maximum size for outstanding publications as well.
		// A racing publication is caught by the locked store check.
		const writes = cast(uint) activeCount + 1;
		if (!cacheHasRoom(configuration.cachePath, configuration.options.cacheLimits,
				maximumCacheRecordBytes * writes, writes)) {
			if (!busy)
				stopPrerender();
			return false;
		}
		auto request = new RenderRequest(QueueKind.mermaid, candidate.key,
				candidate.source, MediaSpec.init, false, true);
		if (!lanes[i].submit(request)) {
			// A stopped lane must not leave every future plan tick
			// attempting the same source indefinitely.
			prerenderFailures[candidate.key] = true;
			note(request, DiagramState.failed);
			++counters.prerenderFailed;
			return false;
		}
		active[i] = request;
		visibleActive[i] = preempted[i] = false;
		note(request, DiagramState.rendering);
		++counters.started;
		++counters.prerendered;
		if (capacity > 1 && i == capacity - 1)
			++counters.prerenderLastLane;
		++counters.byKind[cast(size_t) QueueKind.mermaid];
		if (activeCount > counters.peakActive)
			counters.peakActive = activeCount;
		printf("QUEUE kind=mermaid status=prerender source_bytes=%zu lane=%zu\n",
				candidate.source.length, i);
		return true;
	}

	/// The secondary lane returns to its normal warm highlight role.
	void endPrerenderSeries()
	{
		if (capacity > 1 && active[1] is null && lanes[1].holdsWarmMermaid)
			lanes[1].endMermaidSeries();
	}

	private bool enqueueMermaid(const Document doc, NodeId node)
	{
		MermaidSource input;
		if (!extractMermaidSource(doc, node, input))
			return false;
		char[4096] path;
		RecordKey key;
		if (!mermaidCache.pathFor(input.text, path[]) || !getKey(path.ptr, key))
			return false;
		return enqueue(QueueKind.mermaid, key, input.text);
	}

	private bool enqueueLocal(T)(const Document doc, const ref T candidate)
	{
		MediaSource input;
		if (!extractMediaSource(doc, candidate.node, input))
			return false;
		const spec = candidate.spec(input);
		char[4096] path;
		RecordKey key;
		if (!mediaCache.pathFor(spec, input.text, path[]) || !getKey(path.ptr, key))
			return false;
		return enqueue(queueKind(spec.kind), key, input.text, spec,
				candidate.status == CacheStatus.invalid);
	}

	/// Called after layout with the current visible candidates. Fill only
	/// available lanes in document order; never accumulate offscreen work.
	/// Completion events are deliberately left for poll().
	QueueEvent update(const Document doc, MediaBlocks visible)
	{
		return update(doc, visible.mermaidPending, visible.pending);
	}
	// Continuous layout snapshots the visible candidates per section.
	// Their node IDs remain qualified by the original document.
	QueueEvent update(const Document doc, const(PendingDiagram)[] m, const(PendingMedia)[] p)
	{
		if (configuration is null)
			return QueueEvent.failed;
		size_t i, j;
		while (i < m.length || j < p.length) {
			if (j == p.length || (i < m.length && m[i].node < p[j].node))
				enqueueMermaid(doc, m[i++].node);
			else
				enqueueLocal(doc, p[j++]);
		}
		return busy ? QueueEvent.running : QueueEvent.idle;
	}
}
