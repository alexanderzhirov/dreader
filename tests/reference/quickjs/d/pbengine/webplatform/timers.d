// Genuine local timers. D owns monotonic task ordering and bounds; JS stores
// callback values only, and the VM pumps actual callbacks outside microtasks.
module pbengine.webplatform.timers;

import pbengine.js : JsVm, JsResult;
import core.stdc.stdlib : malloc, free;
import core.stdc.stdio : snprintf;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC;

private struct Timer {
	uint id;
	ulong due;
}

private struct Queue {
	enum maxPending = 256;
	Timer[maxPending] timers;
	size_t used;
	uint nextId = 1;
	char[16] output;

nothrow @nogc:
	bool schedule(uint delay, out uint id)
	{
		if (used >= timers.length || !nextId || delay > 0x7fffffff)
			return false;
		timespec t;
		if (clock_gettime(CLOCK_MONOTONIC, &t) != 0 || t.tv_sec < 0
				|| t.tv_nsec < 0 || t.tv_nsec >= 1_000_000_000)
			return false;
		const interval = cast(ulong) delay * 1_000_000;
		if (cast(ulong) t.tv_sec > (ulong.max - 999_999_999 - interval) / 1_000_000_000)
			return false;
		const deadline = cast(ulong) t.tv_sec * 1_000_000_000 + cast(ulong) t.tv_nsec + interval;
		id = nextId++;
		// Stable insertion order for equal deadlines.
		size_t pos = used;
		while (pos && timers[pos - 1].due > deadline) {
			timers[pos] = timers[pos - 1];
			--pos;
		}
		timers[pos] = Timer(id, deadline);
		++used;
		return true;
	}

	void erase(size_t index)
	{
		foreach (i; index + 1 .. used)
			timers[i - 1] = timers[i];
		--used;
	}

	void cancel(uint id)
	{
		foreach (i; 0 .. used)
			if (timers[i].id == id) {
				erase(i);
				return;
			}
	}

	int poll(ulong now, out ulong due, out uint id)
	{
		if (!used)
			return 0;
		due = timers[0].due;
		if (due > now)
			return 2;
		id = timers[0].id;
		erase(0);
		return 1;
	}
}

private bool parseUint(const(char)[] s, out uint n) @nogc nothrow
{
	if (!s.length || s.length > 10)
		return false;
	foreach (c; s) {
		if (c < '0' || c > '9' || n > (uint.max - cast(uint)(c - '0')) / 10)
			return false;
		n = n * 10 + cast(uint)(c - '0');
	}
	return true;
}

private extern (C) int timerHost(void* opaque, size_t argc, const(char*)* argv,
		const(size_t)* lengths, const(char)** output, size_t* outputLength) @nogc nothrow
{
	auto q = cast(Queue*) opaque;
	enum string invalid = "Invalid local timer operation";
	enum string exhausted = "Local timer queue is full or scheduling failed";
	*output = invalid.ptr;
	*outputLength = invalid.length;
	if (argc != 2)
		return 0;
	const op = argv[0][0 .. lengths[0]];
	uint value;
	if (!parseUint(argv[1][0 .. lengths[1]], value))
		return 0;
	if (op == "schedule") {
		uint id;
		if (!q.schedule(value, id)) {
			*output = exhausted.ptr;
			*outputLength = exhausted.length;
			return 0;
		}
		const length = snprintf(q.output.ptr, q.output.length, "%u", id);
		if (length <= 0 || length >= q.output.length)
			return 0;
		*output = q.output.ptr;
		*outputLength = cast(size_t) length;
		return 1;
	}
	if (op == "clear") {
		q.cancel(value);
		*output = null;
		*outputLength = 0;
		return 1;
	}
	return 0;
}

private extern (C) void releaseQueue(void* opaque) @nogc nothrow
{
	free(opaque);
}

private int pollTimer(void* opaque, ulong now, out ulong due, out uint id) @nogc nothrow
{
	return (cast(Queue*) opaque).poll(now, due, id);
}

private enum string wrapper = q"JS
(() => {
'use strict';
const native=globalThis.__pbengineTimers;
delete globalThis.__pbengineTimers;
const callbacks=new Map();
globalThis.setTimeout=(callback,delay=0,...args)=>{
    if(typeof callback!=='function')throw new TypeError('Local timers require a function callback');
    const n=Number(delay);
    const ms=Number.isFinite(n)?Math.min(0x7fffffff,Math.max(0,Math.trunc(n))):0;
    const id=Number(native('schedule',String(ms)));
    callbacks.set(id,{callback,args});
    return id;
};
globalThis.clearTimeout=id=>{
    const n=Number(id);
    if(!Number.isFinite(n)||n<0||n>0xffffffff)return;
    const key=Math.trunc(n);
    native('clear',String(key));
    callbacks.delete(key);
};
globalThis.__pbengineTimerDispatch=id=>{
    const record=callbacks.get(id);
    if(!record)throw new Error('Local timer queue out of sync');
    callbacks.delete(id);
    Reflect.apply(record.callback,globalThis,record.args);
};
})()
JS";

/// Install one timer queue in an open VM. The VM owns the queue thereafter.
/// A synchronous eval never waits; an explicit evalAwait may wait until
/// the next monotonic deadline within the caller's overall JS limits.
bool bindLocalTimers(JsVm vm) @nogc nothrow
{
	auto queue = cast(Queue*) malloc(Queue.sizeof);
	if (queue is null)
		return false;
	*queue = Queue.init;
	if (!vm.registerHost("__pbengineTimers", queue, &timerHost, &releaseQueue)) {
		free(queue);
		return false;
	}
	JsResult result;
	return vm.eval(wrapper, result)
		&& vm.attachTaskPump("__pbengineTimerDispatch", queue, &pollTimer);
}
