/// Bounded monotonic local tasks. No browser/UI event loop or remote I/O.
/// The realm drains all Promise jobs between due callbacks.
module pbengine.jsbridge.local_timers;

import pbengine.script;
import pbengine.script : JsCallable;
import core.time : MonoTime, dur, Duration;
import core.thread : Thread;
import std.math : isFinite, trunc;

private struct Timer {
	uint id;
	MonoTime due;
	Value callback;
	Value[] arguments;
}

/// Optional embedding clock, used in deterministic tests. JavaScript never
/// sees these delegates; normal renderers always use the monotonic clock.
struct LocalTimerClock {
	MonoTime delegate() now;
	void delegate(Duration) sleep;
}

final class LocalTimers {
	private Interpreter vm;
	private Timer[] pending;
	private uint nextId = 1;
	private bool pumping;
	private LocalTimerClock clock;
	private Duration waitRemaining;
	private size_t callbacks;
	private enum maxPending = 256, maxCallbacks = 512;
	private enum maxDelayMs = 30_000, maxWaitMs = 2_000;

	this(Interpreter vm, LocalTimerClock clock = LocalTimerClock.init)
	{
		if ((clock.now is null) != (clock.sleep is null))
			throw new JsError(ErrorKind.type, Span.init,
					"local timer clock requires both operations");
		this.vm = vm;
		this.clock = clock;
		vm.bind("setTimeout", &schedule);
		vm.bind("clearTimeout", &cancel);
		vm.setLocalTaskPump(&pump);
	}

	private MonoTime now()
	{
		return clock.now is null ? MonoTime.currTime : clock.now();
	}

	private Value schedule(Value[] args)
	{
		if (vm is null)
			throw new JsError(ErrorKind.type, Span.init, "local timers closed");
		if (!args.length || args[0].kind != ValueKind.object
				|| cast(JsCallable) args[0].asObject is null)
			throw new JsError(ErrorKind.type, Span.init, "local timer callback must be callable");
		auto delay = args.length > 1 ? vm.number(args[1]) : 0;
		if (!isFinite(delay) || delay < 0)
			delay = 0;
		delay = trunc(delay);
		if (delay > maxDelayMs || pending.length >= maxPending || !nextId)
			throw new JsError(ErrorKind.resourceLimit, Span.init, "local timer limit");
		vm.allocate(Span.init, Timer.sizeof + (args.length > 2 ? (args.length - 2) * Value.sizeof
				: 0));
		const id = nextId++;
		auto task = Timer(id, now() + dur!"msecs"(cast(long) delay), args[0],
				args.length > 2 ? args[2 .. $].dup : null);
		// Keep ordered deadlines and stable ordering of equal due times.
		retainScriptValue(vm, task.callback);
		foreach (arg; task.arguments)
			retainScriptValue(vm, arg);
		pending ~= task;
		for (size_t at = pending.length - 1; at && pending[at].due < pending[at - 1].due;
				--at) {
			auto old = pending[at - 1];
			pending[at - 1] = pending[at];
			pending[at] = old;
		}
		return Value.number(id);
	}

	private void releaseTask(ref Timer task)
	{
		releaseScriptValue(vm, task.callback);
		foreach (arg; task.arguments)
			releaseScriptValue(vm, arg);
	}

	private void erase(size_t index)
	{
		foreach (i; index + 1 .. pending.length)
			pending[i - 1] = pending[i];
		pending[$ - 1] = Timer.init;
		pending.length--;
	}

	private Value cancel(Value[] args)
	{
		if (vm is null)
			throw new JsError(ErrorKind.type, Span.init, "local timers closed");
		if (args.length) {
			auto id = vm.number(args[0]);
			foreach (i, task; pending)
				if (id == task.id) {
					releaseTask(task);
					erase(i);
					break;
				}
		}
		return Value.undefinedValue;
	}

	private bool pump()
	{
		scope (failure)
			pumping = false;
		if (!pending.length) {
			pumping = false;
			return false;
		}
		if (!pumping) {
			pumping = true;
			waitRemaining = dur!"msecs"(maxWaitMs);
			callbacks = 0;
		}
		if (callbacks >= maxCallbacks)
			throw new JsError(ErrorKind.resourceLimit, Span.init, "local timer callback limit");

		// A callback may spend seconds on CPU (ELK's local worker does).
		// That is charged to the VM's execution budget, not to time spent
		// blocking for future timer deadlines. Already-due tasks run even
		// after substantial computation; actual waiting remains finite.
		auto current = now();
		while (pending[0].due > current) {
			const delay = pending[0].due - current;
			if (delay > waitRemaining) {
				pumping = false;
				return false;
			}
			waitRemaining -= delay;
			if (clock.sleep is null)
				Thread.sleep(delay);
			else
				clock.sleep(delay);
			const after = now();
			if (after <= current) {
				pumping = false;
				return false;
			}
			// Count any actual oversleep as well as the requested wait.
			const extra = after - current - delay;
			if (extra > Duration.init)
				waitRemaining = extra >= waitRemaining ? Duration.init : waitRemaining - extra;
			current = after;
		}
		auto task = pending[0];
		erase(0);
		++callbacks;
		scope (exit)
			releaseTask(task);
		vm.call(task.callback, Value.undefinedValue, task.arguments);
		return true;
	}

	@property size_t pendingCount() const nothrow @nogc
	{
		return pending.length;
	}

	void close()
	{
		if (vm is null)
			return;
		vm.setLocalTaskPump(null);
		vm.unbindHost("setTimeout");
		vm.unbindHost("clearTimeout");
		foreach (ref task; pending)
			releaseTask(task);
		pending = null;
		vm = null;
		pumping = false;
		clock = LocalTimerClock.init;
	}
}
