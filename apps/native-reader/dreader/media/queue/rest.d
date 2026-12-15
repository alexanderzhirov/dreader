/// Rest period of the highlight lane for background diagrams.
///
/// Visible work preempts a background Mermaid render on the last lane by
/// stopping its child, so the render later starts again from scratch. While
/// the reader keeps turning pages with code, handing that lane the next
/// background diagram only loses it again: on PB740 one diagram restarted
/// eight times, about 35 s of lost work. After a preemption the lane takes
/// new background work only once no visible job has started for the rest
/// period; lane zero keeps rendering in the meantime.
///
/// The period adapts to the reading pattern (exponential back-off): it
/// starts at `base`, doubles up to `longest` when the lane is preempted
/// again before any background diagram finished on it, and returns to
/// `base` once one does. Rare code pages cost little idle time on the lane;
/// frequent ones stop wasting renders.
module dreader.media.queue.rest;

import core.time : Duration, MonoTime;

struct LaneRest {
	private Duration base, longest, current;
	private bool armed;
	private MonoTime lastVisible;

nothrow @nogc @safe:
	void configure(Duration base, Duration longest)
	{
		this.base = base;
		this.longest = longest < base ? base : longest;
		reset();
	}
	/// The rest period that applies now (for diagnostics).
	@property Duration period() const
	{
		return current;
	}
	/// Visible work preempted background work on the lane.
	void preempted(MonoTime now)
	{
		current = !armed ? base : current * 2 > longest ? longest : current * 2;
		armed = true;
		lastVisible = now;
	}
	/// A visible job started (or took over a background one): the period
	/// counts from the latest visible activity.
	void visible(MonoTime now)
	{
		if (armed)
			lastVisible = now;
	}
	/// A background diagram finished on the lane: back to the base period.
	void completed()
	{
		armed = false;
		current = base;
	}

	bool resting(MonoTime now) const
	{
		return armed && now - lastVisible < current;
	}

	void reset()
	{
		armed = false;
		current = base;
		lastVisible = MonoTime.init;
	}
}
