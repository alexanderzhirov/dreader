/// A small, long-lived D-thread lane. Only this lane owns its subprocess,
/// cache facades and source-file lifecycle. The monitor protects its one-item
/// inbox/outbox; no IO, render work or waitpid is performed while locked.
module dreader.media.queue.worker;

import dreader.media.queue.types;
import dreader.media.queue.config : QueueConfiguration;
import reader.native_diagrams : DiagramCache, DiagramJob, JobStatus,
	CacheStatus, SvgData, WorkerOptions, nativeDiagramVersion;
import reader.native_diagrams.warm_process : WarmDiagramProcess;
import reader.native_diagrams.warm_protocol : WarmStatus;
import reader.native_media : MediaCache, MediaJob, MediaData, MediaKind;
import reader.native_media.warm_highlight : WarmHighlightProcess,
	encodeHighlightPayload, warmHighlightEligible;
import core.thread : Thread;
import core.sync.mutex : Mutex;
import core.sync.condition : Condition;
import core.atomic : atomicLoad, atomicStore;
import core.time : msecs, MonoTime;
import core.stdc.errno : errno;
import core.sys.posix.sys.resource : getpriority, setpriority, PRIO_PROCESS;
import std.string : fromStringz;
import std.exception : enforce;

final class WorkerLane {
	private QueueConfiguration config;
	private DiagramCache diagramCache;
	private MediaCache mediaCache;
	// Reusable loaded libraries owned by this lane. One worker process is
	// alive per lane at a time (a loaded library or a one-shot job): any
	// lane may keep Mermaid, the last lane may keep highlight.js instead.
	private WarmDiagramProcess warmMermaid;
	private WarmHighlightProcess warmHighlight;
	private Mutex lock;
	private Condition changed;
	private Thread thread;
	private shared bool stopping, cancelling, retireMermaid;
	private shared bool mermaidAlive, highlightAlive; // published by the lane thread
	private bool started;
	private RenderRequest inbox;
	private RenderCompletion outbox;
	private bool completed;

	this(QueueConfiguration config, bool useWarmMermaid = false, bool useWarmHighlight = false)
	{
		this.config = config;
		diagramCache = new DiagramCache;
		mediaCache = new MediaCache;
		enforce(diagramCache.configure(config.cachePath, nativeDiagramVersion,
				config.options.cacheLimits) && mediaCache.configure(config.cachePath,
				config.options.cacheLimits), "Cannot configure render lane caches");
		lock = new Mutex();
		changed = new Condition(lock);
		if (useWarmMermaid)
			warmMermaid = new WarmDiagramProcess(&config.processStarted, &config.processFinished);
		if (useWarmHighlight)
			warmHighlight = new WarmHighlightProcess(&config.processStarted,
					&config.processFinished);
	}

	void start()
	{
		thread = new Thread(&run);
		thread.start();
		started = true;
	}

	bool submit(RenderRequest request)
	{
		if (!thread.isRunning)
			return false;
		lock.lock();
		scope (exit)
			lock.unlock();
		assert(inbox is null && !completed && !atomicLoad(stopping));
		atomicStore(cancelling, false);
		inbox = request;
		changed.notify();
		return true;
	}

	/// True while this lane owns a live warm Mermaid child (loaded library).
	@property bool holdsWarmMermaid() const
	{
		return atomicLoad(mermaidAlive);
	}
	/// True while this lane owns a live warm highlight.js child.
	@property bool holdsWarmHighlight() const
	{
		return atomicLoad(highlightAlive);
	}
	/// Fixed at construction: this lane serves code blocks with a warm child.
	@property bool keepsWarmHighlight() const
	{
		return warmHighlight !is null;
	}
	/// A loaded library (either kind) is alive on this lane right now.
	@property bool holdsWarmProcess() const
	{
		return holdsWarmMermaid || holdsWarmHighlight;
	}

	/// Cancellation of one speculative request does not stop/join the lane.
	/// Only the lane's polling loop accesses its child process handle.
	void preempt() nothrow @nogc
	{
		atomicStore(cancelling, true);
	}

	private bool cancelled() const nothrow @nogc
	{
		return atomicLoad(stopping) || atomicLoad(cancelling);
	}
	/// End a secondary Mermaid series before restoring its highlight Realm.
	void endMermaidSeries()
	{
		atomicStore(retireMermaid, true);
		lock.lock();
		scope (exit)
			lock.unlock();
		changed.notify();
	}

	private bool ownsWarmProcess() const nothrow @nogc
	{
		return (warmMermaid !is null && warmMermaid.ownsProcess)
			|| (warmHighlight !is null && warmHighlight.ownsProcess);
	}

	private void serviceWarm() nothrow @nogc
	{
		if (warmMermaid !is null) {
			if (atomicLoad(retireMermaid)) {
				// The caller requests retirement only for an idle lane.
				// If a job arrives before this check, it gets a fresh Realm.
				atomicStore(retireMermaid, false);
				warmMermaid.close();
			} else
				warmMermaid.serviceIdle();
		}
		if (warmHighlight !is null)
			warmHighlight.serviceIdle();
		atomicStore(mermaidAlive, warmMermaid !is null && warmMermaid.ownsProcess);
		atomicStore(highlightAlive, warmHighlight !is null && warmHighlight.ownsProcess);
	}

	private void closeWarm() nothrow @nogc
	{
		if (warmMermaid !is null)
			warmMermaid.close();
		if (warmHighlight !is null)
			warmHighlight.close();
	}

	bool take(out RenderCompletion result)
	{
		// A tick never waits for another thread to release its monitor.
		if (!lock.tryLock())
			return false;
		scope (exit)
			lock.unlock();
		if (!completed) {
			if (thread.isRunning)
				return false;
			result = RenderCompletion.init;
			result.reason = "Render lane thread stopped unexpectedly";
			return true;
		}
		completed = false;
		result = outbox;
		outbox = RenderCompletion.init;
		return true;
	}

	void requestStop()
	{
		atomicStore(stopping, true);
		lock.lock();
		scope (exit)
			lock.unlock();
		changed.notifyAll();
	}

	void join()
	{
		if (started) {
			thread.join(false);
			started = false;
		}
		thread = null;
		inbox = null;
		outbox = RenderCompletion.init;
		completed = false;
		// These are GC objects, but pthread resources are released at the
		// explicit lifetime boundary, not at an arbitrary later collection.
		destroy(changed);
		changed = null;
		destroy(lock);
		lock = null;
	}

	private static bool lowerPriority() nothrow @nogc
	{
		errno = 0;
		const previous = getpriority(PRIO_PROCESS, 0);
		if (previous == -1 && errno != 0)
			return false;
		return previous >= 10 || setpriority(PRIO_PROCESS, 0, 10) == 0;
	}

	private void run()
	{
		// Linux nice is per-task. Child spawn inherits this lane priority;
		// neither the caller nor other foreground threads change priority.
		const lowPriority = lowerPriority();
		scope (exit)
			closeWarm();
		for (;;) {
			// Cleanup runs outside the monitor. An idle child is still
			// accounted for until reaped, and expires even without work.
			serviceWarm();
			RenderRequest request;
			{
				lock.lock();
				scope (exit)
					lock.unlock();
				while (inbox is null && !atomicLoad(stopping)) {
					if (!ownsWarmProcess)
						changed.wait();
					else {
						changed.wait(250.msecs);
						// Release the monitor before inspecting/reaping.
						if (inbox is null && !atomicLoad(stopping))
							break;
					}
				}
				if (atomicLoad(stopping))
					return;
				request = inbox;
				inbox = null;
			}
			if (request is null)
				continue;
			RenderCompletion result;
			try {
				if (lowPriority)
					result = execute(request);
				else
					result.reason = "Cannot lower render lane priority";
			} catch (Exception error) {
				result.reason = error.msg;
			}
			serviceWarm();
			{
				lock.lock();
				scope (exit)
					lock.unlock();
				if (atomicLoad(stopping))
					return;
				outbox = result;
				completed = true;
			}
		}
	}

	private bool load(const(RenderRequest) request, out size_t payload)
	{
		if (request.kind == QueueKind.mermaid) {
			SvgData data;
			const hit = diagramCache.load(request.source, data) == CacheStatus.hit;
			payload = data.text.length;
			return hit;
		}
		if (request.spec.kind == MediaKind.chart
				|| request.spec.kind == MediaKind.math || request.spec.kind == MediaKind.drawio)
			return mediaCache.validateRaster(request.spec, request.source,
					payload) == CacheStatus.hit;
		MediaData data;
		const hit = mediaCache.load(request.spec, request.source, data) == CacheStatus.hit;
		payload = request.kind == QueueKind.highlight ? data.markup.length : data.pixels.length;
		return hit;
	}

	private RenderCompletion executeJob(Job, Options)(ref Job job,
			const(RenderRequest) request, const ref Options options)
	{
		RenderCompletion result;
		bool counted;
		scope (exit) {
			job.close();
			if (counted)
				config.processFinished();
		}
		if (cancelled()) {
			result.status = JobStatus.cancelled;
			result.reason = "Render lane cancelled";
			return result;
		}
		static if (is(Job == DiagramJob))
			auto ok = job.start(diagramCache, request.source, options);
		else
			auto ok = job.start(mediaCache, request.spec, request.source, options);
		if (!ok) {
			result.reason = job.error().fromStringz.idup;
			return result;
		}
		result.processStarted = 1;
		config.processStarted();
		counted = true;
		for (;;) {
			if (cancelled())
				job.cancel();
			const status = job.poll();
			if (status != JobStatus.running) {
				result.status = status;
				break;
			}
			Thread.sleep(10.msecs);
		}
		config.processFinished();
		counted = false; // the owned child has been reaped; validation is separate
		if (result.status == JobStatus.succeeded && load(request, result.payload))
			result.event = QueueEvent.ready;
		else {
			result.reason = result.status == JobStatus.succeeded
				? "Worker cache record missing or invalid" : job.error().fromStringz.idup;
		}
		return result;
	}

	/// One request on a warm child, with at most one bounded cold retry
	/// (`ColdJob`) after a reused-Realm error or broken transport.
	private RenderCompletion executeWarm(ColdJob, Child, Cache, Options)(Child warm, Cache cache,
			const(char)[] payload, const(RenderRequest) request, const ref Options options)
	{
		scope (failure)
			warm.close();
		RenderCompletion result;
		if (cancelled()) {
			result.status = JobStatus.cancelled;
			result.reason = "Render lane cancelled";
			return result;
		}
		const started = warm.start(cache, payload, options);
		result.processStarted = warm.launched ? 1 : 0;
		if (started) {
			for (;;) {
				if (cancelled())
					warm.cancel();
				const status = warm.poll();
				if (status != JobStatus.running) {
					result.status = status;
					break;
				}
				Thread.sleep(10.msecs);
			}
		} else
			result.status = warm.status;
		if (result.status == JobStatus.succeeded) {
			// The warm process API loaded/validated the exact record
			// after receiving the publication ACK.
			result.event = QueueEvent.ready;
			result.payload = warm.payloadBytes;
			result.reused = warm.cacheHit;
			result.warmReused = warm.libraryReused;
			return result;
		}
		result.reason = warm.error.fromStringz.idup;
		result.cacheRejected = warm.receivedReply && warm.replyStatus == WarmStatus.cacheFull;
		const retry = warm.canRetryCold && !cancelled();
		const remaining = warm.remainingTimeoutMs;
		const closing = MonoTime.currTime;
		warm.close();
		const closeMs = (MonoTime.currTime - closing).total!"msecs";
		if (retry && !cancelled() && closeMs < remaining) {
			// Never replay after user cancellation/timeout; preserve the
			// original deadline. A reused Realm's error or a broken
			// transport gets at most one fresh one-shot attempt.
			Options fallback = options;
			fallback.timeoutMs = remaining - cast(uint) closeMs;
			ColdJob job;
			auto cold = executeJob(job, request, fallback);
			cold.processStarted += result.processStarted;
			return cold;
		}
		return result;
	}

	private RenderCompletion execute(const(RenderRequest) request)
	{
		RenderCompletion result;
		if (!request.force && load(request, result.payload)) {
			result.event = QueueEvent.ready;
			result.status = JobStatus.succeeded;
			result.reused = true;
			return result;
		}
		const options = config.options;
		if (request.kind == QueueKind.mermaid) {
			// A Mermaid render (warm or cold) is the heaviest job: no idle
			// highlight Realm stays beside it on this lane.
			if (warmHighlight !is null)
				warmHighlight.close();
			WorkerOptions diagramOptions = options.mermaid;
			diagramOptions.preserveCache = request.speculative;
			if (warmMermaid !is null)
				return executeWarm!DiagramJob(warmMermaid, diagramCache,
						request.source, request, diagramOptions);
			DiagramJob job;
			return executeJob(job, request, diagramOptions);
		}
		// In particular, an idle heavy Mermaid Realm may not coexist
		// with a new non-Mermaid job on this same lane.
		if (warmMermaid !is null)
			warmMermaid.close();
		if (warmHighlight !is null && warmHighlightEligible(request.spec)) {
			const payload = encodeHighlightPayload(request.spec.language, request.source);
			return executeWarm!MediaJob(warmHighlight, mediaCache, payload,
					request, options.localMedia);
		}
		// One worker process per lane: a one-shot job does not run beside an
		// idle loaded highlight.js child (the queue prefers a bare lane).
		if (warmHighlight !is null)
			warmHighlight.close();
		MediaJob job;
		return executeJob(job, request, options.localMedia);
	}
}
