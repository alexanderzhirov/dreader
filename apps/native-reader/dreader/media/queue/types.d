/// Immutable render work descriptions and lightweight public metrics.
module dreader.media.queue.types;

import reader.native_diagrams : WorkerOptions, JobStatus, CacheLimits;
import reader.native_media : MediaWorkerOptions, MediaSpec, MediaKind;
import core.stdc.string : strlen;

enum QueueKind : ubyte {
	none,
	mermaid,
	chart,
	math,
	highlight,
	inlineMath,
	drawio
}

enum QueueEvent : ubyte {
	idle,
	running,
	ready,
	failed
}

enum size_t maxRenderWorkers = 2;

struct QueueOptions {
	WorkerOptions mermaid;
	MediaWorkerOptions localMedia;
	uint maxWorkers = maxRenderWorkers;
	bool warmMermaid = true; // reusable Mermaid Realm in each admitted lane
	/// Render all uncached diagrams ahead of need on available warm lanes.
	bool prerenderMermaid = true;
	/// Keep highlight.js loaded in one child on the last lane: every code
	/// block after the first costs a render, not a library load.
	bool warmHighlight = true;
	/// After visible work preempts a background diagram on the last lane,
	/// that lane takes no new background diagram until no visible job has
	/// started for the rest period: it starts at `secondLaneQuietMsecs`
	/// and doubles up to `secondLaneQuietMaxMsecs` while preemptions repeat
	/// (see `dreader.media.queue.rest`).
	uint secondLaneQuietMsecs = 15_000;
	uint secondLaneQuietMaxMsecs = 60_000;
	CacheLimits cacheLimits = CacheLimits.init;
}

struct QueueMetrics {
	size_t started, ready, failed, suppressed;
	size_t[7] byKind;
	// started counts accepted tasks (including a race-resolved cache hit);
	// processesStarted counts actual worker launches, not cached completions.
	size_t processesStarted, cacheReused, peakActive, peakConcurrentProcesses;
	size_t warmReused, liveProcesses; // loaded-library reuse and owned child count
	size_t prerendered, prerenderReady, prerenderFailed; // speculative diagrams started / cached / failed
	size_t prerenderPreempted, prerenderBlocked; // cancelled in favor of visible work / stopped by cache budget
	size_t prerenderLastLane; // background diagrams started on the last (highlight) lane
	/// Lane zero currently owns a loaded Mermaid child. A non-Mermaid
	/// request then waits for another lane rather than closing it.
	bool warmLaneZero;
}

alias RecordKey = char[96];

const(char)* kindName(QueueKind kind) pure nothrow @nogc
{
	final switch (kind) {
	case QueueKind.none:
		return "none";
	case QueueKind.mermaid:
		return "mermaid";
	case QueueKind.chart:
		return "chart";
	case QueueKind.math:
		return "math";
	case QueueKind.highlight:
		return "highlight";
	case QueueKind.inlineMath:
		return "inline-math";
	case QueueKind.drawio:
		return "drawio";
	}
}

QueueKind queueKind(MediaKind kind) pure nothrow @nogc
{
	final switch (kind) {
	case MediaKind.chart:
		return QueueKind.chart;
	case MediaKind.math:
		return QueueKind.math;
	case MediaKind.highlight:
		return QueueKind.highlight;
	case MediaKind.inlineMath:
		return QueueKind.inlineMath;
	case MediaKind.drawio:
		return QueueKind.drawio;
	}
}

bool getKey(const(char)* path, out RecordKey key) nothrow @nogc
{
	key[] = 0;
	auto view = path[0 .. strlen(path)];
	size_t start = view.length;
	while (start && view[start - 1] != '/')
		--start;
	const name = view[start .. $];
	if (!name.length || name.length >= key.length)
		return false;
	key[0 .. name.length] = name;
	return true;
}

/// Source and language are copied once into GC-owned immutable storage on
/// the reader thread. A lane never captures a DOM node or viewport pointer.
final class RenderRequest {
	private immutable QueueKind _kind;
	private immutable RecordKey _key;
	private immutable string _source;
	private const MediaSpec _spec;
	private immutable bool _force;
	private immutable bool _speculative;

	this(QueueKind kind, RecordKey key, const(char)[] source, MediaSpec spec,
			bool force, bool speculative = false)
	{
		_kind = kind;
		_key = key;
		_source = source.idup;
		spec.language = spec.language.idup;
		_spec = spec;
		_force = force;
		_speculative = speculative;
	}

	@property QueueKind kind() const
	{
		return _kind;
	}

	@property ref const(RecordKey) key() const
	{
		return _key;
	}

	@property string source() const
	{
		return _source;
	}

	@property MediaSpec spec() const
	{
		return _spec;
	}

	@property bool force() const
	{
		return _force;
	}
	/// Ahead of need, not requested by a visible block.
	@property bool speculative() const
	{
		return _speculative;
	}
}

struct RenderCompletion {
	QueueEvent event = QueueEvent.failed;
	JobStatus status = JobStatus.failed;
	// One request can launch a warm child and, on a bounded recovery,
	// one cold child. Count actual launches, not accepted requests.
	size_t processStarted;
	bool reused, warmReused, cacheRejected;
	size_t payload;
	string reason;
}
