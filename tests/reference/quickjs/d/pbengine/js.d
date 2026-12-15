/*
 * JavaScript VM adapter for the independent D reader engine.
 *
 * QuickJS is an independent ECMAScript library. The D BetterC binding
 * owns the VM, local source/module registry, deadlines and pending-job
 * policy. No OS/browser/filesystem/network API
 * is installed into the JS realm.
 *
 * The VM is single-thread-owned, just like the reader. A deadline is
 * cooperative (QuickJS's interpreter interrupt), not an OS watchdog.
 */
module pbengine.js;

import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcpy, memcmp, strlen;
import core.sys.posix.time : timespec, clock_gettime, nanosleep, CLOCK_MONOTONIC;
import core.stdc.errno : errno, EINTR;
import std.algorithm.comparison : min;

// The public API remains representation independent.
public import pbengine.quickjs.kinds : JsKind, JsHostCall, JsHostRelease;
import pbengine.quickjs.abi;
import pbengine.quickjs.values;
import pbengine.quickjs.runtime;
import pbengine.quickjs.text;

/// All independent host allocations are explicitly bounded too, rather than
/// treating the QuickJS heap limit as a bound on arbitrary source/results.
struct JsLimits {
	size_t memoryBytes = 32 * 1024 * 1024;
	size_t stackBytes = 512 * 1024;
	uint timeoutMs = 500;
	uint maxJobs = 256;
	size_t maxSourceBytes = 4 * 1024 * 1024;
	size_t maxResultBytes = 4 * 1024 * 1024;
	size_t maxModuleBytes = 16 * 1024 * 1024;
	size_t maxModules = 256;
}

/// Owns a UTF-8 copy of the actual JavaScript ToString result. Embedded
/// NUL bytes are preserved by text(). Its lifetime is independent of VM.
struct JsResult {
	private char* bytes;
	private size_t length;
	JsKind kind;

	@disable this(this);
	@nogc nothrow ~this()
	{
		clear();
	}

	@nogc nothrow void clear()
	{
		free(bytes);
		bytes = null;
		length = 0;
		kind = JsKind.undefinedValue;
	}

	@nogc nothrow const(char)[] text() const
	{
		return bytes is null ? null : bytes[0 .. length];
	}
}

/// Local task provider. Poll returns 0 for none, 1 for a ready task
/// (consumed id), 2 for earliest future dueNs, or -1 on provider failure.
/// Deadlines are CLOCK_MONOTONIC nanoseconds; no external events are pumped.
alias JsTaskPoll = int function(void*, ulong nowNs, out ulong dueNs, out uint id) @nogc nothrow;

private struct ModuleEntry {
	char* name;
	size_t nameLength;
	char* source;
	size_t sourceLength;
}

private enum LimitFailure : ubyte {
	none,
	deadline,
	clock,
	jobs
}

private struct State {
	JSRuntime* runtime;
	JSContext* context;
	RuntimeCallbacks callbacks;
	JsLimits limits;
	ModuleEntry* modules;
	size_t moduleCount;
	size_t moduleBytes;
	ulong deadlineNs;
	uint executedJobs;
	JSValue taskDispatcher = undefinedValue;
	void* taskContext;
	JsTaskPoll taskPoll;
	LimitFailure failure;
}

private @nogc nothrow bool monotonicNanoseconds(out ulong ns)
{
	timespec t;
	if (clock_gettime(CLOCK_MONOTONIC, &t) != 0 || t.tv_sec < 0 || t.tv_nsec < 0
			|| t.tv_nsec >= 1_000_000_000
			|| cast(ulong) t.tv_sec > (ulong.max - 999_999_999) / 1_000_000_000)
		return false;
	ns = cast(ulong) t.tv_sec * 1_000_000_000 + cast(ulong) t.tv_nsec;
	return true;
}

private @nogc nothrow bool budgetAvailable(State* state)
{
	if (state.failure != LimitFailure.none)
		return false;
	if (!state.deadlineNs)
		return true;
	ulong now;
	if (!monotonicNanoseconds(now)) {
		state.failure = LimitFailure.clock;
		return false;
	}
	if (now >= state.deadlineNs) {
		state.failure = LimitFailure.deadline;
		return false;
	}
	return true;
}

private @nogc nothrow int interruptCallback(void* opaque)
{
	auto state = cast(State*) opaque;
	return !budgetAvailable(state);
}

private @nogc nothrow int lookupModule(void* opaque, const(char)* name,
		const(char)** source, size_t* sourceLength)
{
	auto state = cast(State*) opaque;
	if (!budgetAvailable(state))
		return 0;
	const n = strlen(name);
	if (!n || n > 1024)
		return 0;
	foreach (ref entry; state.modules[0 .. state.moduleCount]) {
		if (entry.nameLength == n && memcmp(entry.name, name, n) == 0) {
			*source = entry.source;
			*sourceLength = entry.sourceLength;
			return 1;
		}
	}
	return 0;
}

private @nogc nothrow char* duplicate(const(char)[] bytes)
{
	auto ptr = cast(char*) malloc(bytes.length + 1);
	if (ptr is null)
		return null;
	if (bytes.length)
		memcpy(ptr, bytes.ptr, bytes.length);
	ptr[bytes.length] = 0;
	return ptr;
}

// Accept only canonical in-memory names: no path root, scheme, query,
// fragment, slash escapes, traversal segment, empty segment or control data.
// Normalization of relative imports is QuickJS's genuine module algorithm,
// and the loader grants only exact registered names.
private @nogc nothrow bool validModuleName(const(char)[] name)
{
	if (!name.length || name.length > 1024)
		return false;
	size_t start = 0;
	foreach (i; 0 .. name.length + 1) {
		if (i == name.length || name[i] == '/') {
			const segment = name[start .. i];
			if (!segment.length || (segment.length == 1 && segment[0] == '.')
					|| (segment.length == 2 && segment[0] == '.' && segment[1] == '.'))
				return false;
			start = i + 1;
		} else {
			const ch = cast(ubyte) name[i];
			// Bundle module names are ASCII; arbitrary Unicode source remains
			// supported. Additional name alphabets can be added with a
			// canonical registry normalization policy.
			const allowed = (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
				|| (ch >= '0' && ch <= '9') || ch == '_' || ch == '-' || ch == '.' || ch == '@';
			if (!allowed)
				return false;
		}
	}
	return true;
}

private @nogc nothrow bool validLimits(JsLimits limits)
{
	return limits.memoryBytes >= 128 * 1024 && limits.memoryBytes <= 256 * 1024 * 1024
		&& limits.stackBytes >= 64 * 1024 && limits.stackBytes <= 8 * 1024 * 1024
		&& limits.timeoutMs > 0 && limits.timeoutMs <= 120_000 && limits.maxJobs > 0
		&& limits.maxJobs <= 10_000 && limits.maxSourceBytes > 0 && limits.maxSourceBytes <= 16 * 1024 * 1024
		&& limits.maxResultBytes > 0 && limits.maxResultBytes <= 16 * 1024 * 1024
		&& limits.maxModuleBytes <= 64 * 1024 * 1024 && limits.maxModules <= 4096;
}

/// Actual ECMAScript execution. Deadline/job exhaustion poisons this VM:
/// close/open it before accepting another operation after a resource-limit
/// violation, because a recursive microtask queue may still be pending.
final class JsVm {
	private State* state;
	private char[768] errorBuffer = 0;

	@nogc nothrow ~this()
	{
		close();
	}

@nogc nothrow:

	bool isOpen() const
	{
		return state !is null && state.context !is null;
	}

	bool resetRequired() const
	{
		return state !is null && state.failure != LimitFailure.none;
	}

	size_t registeredModules() const
	{
		return state is null ? 0 : state.moduleCount;
	}

	size_t registeredBytes() const
	{
		return state is null ? 0 : state.moduleBytes;
	}

	uint lastJobsExecuted() const
	{
		return state is null ? 0 : state.executedJobs;
	}

	const(char)[] error() const
	{
		return errorBuffer[0 .. strlen(errorBuffer.ptr)];
	}

	const(char)* errorCString() const
	{
		return errorBuffer.ptr;
	}

	private bool fail(const(char)[] text)
	{
		auto length = min(text.length, errorBuffer.length - 1);
		while (length < text.length && length && (cast(ubyte) text[length] & 0xc0) == 0x80)
			--length;
		foreach (i, ch; text[0 .. length])
			errorBuffer[i] = ch == 0 ? '?' : ch;
		errorBuffer[length] = 0;
		return false;
	}

	private bool limitError()
	{
		final switch (state.failure) {
		case LimitFailure.none:
			return false;
		case LimitFailure.deadline:
			return fail("JavaScript deadline exceeded; reset VM");
		case LimitFailure.clock:
			return fail("Monotonic clock failed; reset VM");
		case LimitFailure.jobs:
			return fail("JavaScript pending-job limit exceeded; reset VM");
		}
	}

	bool open(JsLimits limits = JsLimits.init)
	{
		close();
		errorBuffer[0] = 0;
		if (!validLimits(limits))
			return fail("Invalid JavaScript VM limits");
		state = cast(State*) malloc(State.sizeof);
		if (state is null)
			return fail("Cannot allocate JavaScript VM state");
		*state = State.init;
		state.limits = limits;
		if (limits.maxModules) {
			state.modules = cast(ModuleEntry*) malloc(limits.maxModules * ModuleEntry.sizeof);
			if (state.modules is null) {
				close();
				return fail("Cannot allocate local module registry");
			}
		}
		state.runtime = createRuntime(state.callbacks, limits.memoryBytes,
				limits.stackBytes, state, &interruptCallback, &lookupModule);
		if (state.runtime is null) {
			close();
			return fail("Cannot create QuickJS runtime");
		}
		state.context = createContext(state.runtime, state.callbacks);
		if (state.context is null) {
			close();
			return fail("Cannot create QuickJS context within memory limit");
		}
		return true;
	}

	void close()
	{
		if (state is null)
			return;
		// Callback state and registry remain alive until QuickJS is freed.
		if (state.context !is null) {
			freeValue(state.context, state.taskDispatcher);
			JS_FreeContext(state.context);
		}
		destroyRuntime(state.runtime, state.callbacks);
		foreach (ref entry; state.modules[0 .. state.moduleCount]) {
			free(entry.name);
			free(entry.source);
		}
		free(state.modules);
		free(state);
		state = null;
	}

	private bool canOperate()
	{
		errorBuffer[0] = 0;
		if (!isOpen())
			return fail("JavaScript VM is not open");
		if (resetRequired())
			return limitError();
		return true;
	}

	private bool beginOperation()
	{
		if (!canOperate())
			return false;
		ulong now;
		auto duration = cast(ulong) state.limits.timeoutMs * 1_000_000;
		if (!monotonicNanoseconds(now) || now > ulong.max - duration) {
			state.failure = LimitFailure.clock;
			return limitError();
		}
		state.deadlineNs = now + duration;
		state.executedJobs = 0;
		return true;
	}

	private bool checkBudget()
	{
		if (!budgetAvailable(state))
			return limitError();
		return true;
	}

	private bool exception(const(char)[] fallback)
	{
		// Do not run arbitrary exception ToString code after a known timeout.
		if (!checkBudget())
			return false;
		const ok = takeException(state.context, errorBuffer[]);
		if (!checkBudget())
			return false;
		if (!ok || !errorBuffer[0])
			return fail(fallback);
		return false;
	}

	private bool consumeJob()
	{
		if (!checkBudget())
			return false;
		if (state.executedJobs >= state.limits.maxJobs) {
			state.failure = LimitFailure.jobs;
			return limitError();
		}
		++state.executedJobs;
		return true;
	}

	private bool pumpTask(bool wait, out bool ran)
	{
		ran = false;
		if (state.taskPoll is null)
			return true;
		while (true) {
			if (!checkBudget())
				return false;
			ulong now;
			if (!monotonicNanoseconds(now)) {
				state.failure = LimitFailure.clock;
				return limitError();
			}
			ulong due;
			uint id;
			const action = state.taskPoll(state.taskContext, now, due, id);
			if (action == 0)
				return true;
			if (action == 1) {
				if (!consumeJob())
					return false;
				auto arg = uintValue(id);
				auto handle = ValueHandle(state.context, JS_Call(state.context,
						state.taskDispatcher, undefinedValue, 1, &arg));
				if (!checkBudget())
					return false;
				if (handle.failed)
					return exception("Local timer task failed");
				ran = true;
				return true;
			}
			if (action != 2 || due <= now)
				return fail("Invalid local task provider result");
			if (!wait)
				return true;
			if (due >= state.deadlineNs) {
				state.failure = LimitFailure.deadline;
				return limitError();
			}
			// Wait only inside an explicit Promise-await operation. Reader
			// event iterations use eval/drainJobs, which never wait for future
			// tasks. Mermaid executes in its own background process.
			const delay = due - now;
			timespec sleepFor;
			sleepFor.tv_sec = cast(typeof(sleepFor.tv_sec))(delay / 1_000_000_000);
			sleepFor.tv_nsec = cast(typeof(sleepFor.tv_nsec))(delay % 1_000_000_000);
			if (nanosleep(&sleepFor, null) != 0 && errno != EINTR) {
				state.failure = LimitFailure.clock;
				return limitError();
			}
		}
	}

	private bool drainCurrent()
	{
		while (true) {
			while (JS_IsJobPending(state.runtime)) {
				if (!consumeJob())
					return false;
				JSContext* jobContext;
				const status = JS_ExecutePendingJob(state.runtime, &jobContext);
				if (!checkBudget())
					return false;
				if (status < 0)
					return exception("JavaScript promise job failed");
				if (!status && JS_IsJobPending(state.runtime))
					return fail("QuickJS reported no executable job with a pending queue");
			}
			bool ran;
			if (!pumpTask(false, ran))
				return false;
			if (!ran)
				return checkBudget();
		}
	}

	/// Process queued ECMAScript jobs and already-due local tasks. This
	/// method never waits for a future timer or tries to fabricate I/O.
	bool drainJobs()
	{
		if (!beginOperation())
			return false;
		scope (exit)
			state.deadlineNs = 0;
		return drainCurrent();
	}

	private bool resolveResult(ref ValueHandle handle)
	{
		if (!drainCurrent())
			return false;
		auto promiseState = JS_PromiseState(state.context, handle.value);
		if (promiseState < 0)
			return true;
		while (promiseState == 0) {
			bool ran;
			if (!pumpTask(true, ran))
				return false;
			if (!ran)
				return fail("JavaScript promise remains pending; no local jobs can settle it");
			if (!drainCurrent())
				return false;
			promiseState = JS_PromiseState(state.context, handle.value);
		}
		auto settled = JS_PromiseResult(state.context, handle.value);
		if (isException(settled))
			return exception("Cannot read JavaScript promise result");
		handle.reset(settled);
		if (!checkBudget())
			return false;
		if (promiseState == 2) {
			const ok = describe(state.context, handle.value, errorBuffer[]);
			if (!checkBudget())
				return false;
			if (!ok || !errorBuffer[0])
				return fail("JavaScript promise rejected");
			return false;
		}
		return true;
	}

	private bool resultText(ref ValueHandle handle, ref JsResult result)
	{
		result.clear();
		const kind = valueKind(state.context, handle.value);
		char* utf8;
		size_t length;
		const status = copyText(state.context, handle.value,
				state.limits.maxResultBytes, utf8, length);
		if (!checkBudget()) {
			free(utf8);
			return false;
		}
		if (status == -1)
			return exception("JavaScript ToString conversion failed");
		if (status == -2)
			return fail("JavaScript result exceeds configured byte limit");
		if (status != 1)
			return fail("Cannot allocate JavaScript result");
		result.kind = kind;
		result.bytes = utf8;
		result.length = length;
		return true;
	}

	private bool evaluate(const(char)[] source, ref JsResult result, bool awaitResult)
	{
		result.clear();
		if (!beginOperation())
			return false;
		scope (exit)
			state.deadlineNs = 0;
		if (source.length > state.limits.maxSourceBytes)
			return fail("JavaScript source exceeds configured byte limit");
		// QuickJS always needs a NUL after the slice. Small scripts are
		// copied into a bounded stack buffer; large ones retain the heap path.
		char[512] scratch = void;
		char* terminated;
		if (source.length < scratch.length) {
			if (source.length)
				memcpy(scratch.ptr, source.ptr, source.length);
			scratch[source.length] = 0;
			terminated = scratch.ptr;
		} else {
			terminated = duplicate(source);
			if (terminated is null)
				return fail("Cannot allocate JavaScript source");
		}
		scope (exit)
			if (terminated != scratch.ptr)
				free(terminated);

		auto handle = ValueHandle(state.context, JS_Eval(state.context,
				terminated, source.length, "reader-script.js", evalGlobal));
		if (!checkBudget())
			return false;
		if (handle.failed)
			return exception("JavaScript evaluation failed");
		if (awaitResult && !resolveResult(handle))
			return false;
		return resultText(handle, result);
	}

	/// Evaluate a classic script in the persistent JS realm. The result is
	/// real ToString, not a JSON emulation. Promise jobs are caller-driven.
	bool eval(const(char)[] source, ref JsResult result)
	{
		return evaluate(source, result, false);
	}

	/// Drain bounded jobs, then return the fulfilled Promise's actual value
	/// (or an ordinary expression value), and report rejection/pending state.
	bool evalAwait(const(char)[] source, ref JsResult result)
	{
		return evaluate(source, result, true);
	}

	/// Install a private, optional native host function. The caller may
	/// evaluate trusted wrapper code that captures and deletes this global.
	bool registerHost(const(char)[] name, void* opaque, JsHostCall call,
			JsHostRelease release = null)
	{
		if (!beginOperation())
			return false;
		scope (exit)
			state.deadlineNs = 0;
		if (!name.length || name.length > 120 || call is null)
			return fail("Invalid native host function");
		foreach (c; name)
			if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0'
					&& c <= '9') || c == '_' || c == '$'))
				return fail("Invalid native host global name");
		char[121] terminated = 0;
		terminated[0 .. name.length] = name[];
		if (!installHost(state.context, state.callbacks, terminated.ptr, opaque, call, release))
			return exception("Cannot register native host function");
		// Once registered, ownership transfers even if a future operation
		// exhausts a budget. Registration itself executes no JS code.
		return true;
	}

	/// Capture and remove a trusted JS dispatcher global, then associate a
	/// bounded native monotonic task provider. The provider context remains
	/// borrowed until close(); registerHost owns its lifetime if appropriate.
	bool attachTaskPump(const(char)[] dispatcher, void* opaque, JsTaskPoll poll)
	{
		if (!beginOperation())
			return false;
		scope (exit)
			state.deadlineNs = 0;
		if (state.taskPoll !is null || poll is null || !dispatcher.length || dispatcher.length > 120)
			return fail("Invalid local task dispatcher");
		char[121] terminated = 0;
		foreach (c; dispatcher)
			if (c == 0)
				return fail("Invalid task dispatcher name");
		terminated[0 .. dispatcher.length] = dispatcher[];
		auto callable = captureDispatcher(state.context, terminated.ptr);
		if (isException(callable))
			return exception("Cannot capture local task dispatcher");
		state.taskDispatcher = callable;
		state.taskContext = opaque;
		state.taskPoll = poll;
		return true;
	}

	private ModuleEntry* findModule(const(char)[] name)
	{
		foreach (ref entry; state.modules[0 .. state.moduleCount])
			if (entry.nameLength == name.length && memcmp(entry.name, name.ptr, name.length) == 0)
				return &entry;
		return null;
	}

	/// Register immutable UTF-8 source under a canonical relative bundle
	/// name. A registered name cannot be changed inside a running VM,
	/// because ECMAScript caches modules by name.
	bool addModule(const(char)[] name, const(char)[] source)
	{
		if (!canOperate())
			return false;
		if (!validModuleName(name))
			return fail("Invalid local module registry name");
		if (source.length > state.limits.maxSourceBytes)
			return fail("Local module source exceeds configured byte limit");
		if (auto existing = findModule(name)) {
			if (existing.sourceLength == source.length && (!source.length
					|| memcmp(existing.source, source.ptr, source.length) == 0))
				return true;
			return fail("A module name cannot be replaced within one JavaScript VM");
		}
		const bytes = name.length + source.length + 2;
		if (state.moduleCount >= state.limits.maxModules
				|| bytes > state.limits.maxModuleBytes - state.moduleBytes)
			return fail("Local module registry limit exceeded");
		auto n = duplicate(name);
		if (n is null)
			return fail("Cannot allocate local module name");
		auto s = duplicate(source);
		if (s is null) {
			free(n);
			return fail("Cannot allocate local module source");
		}
		state.modules[state.moduleCount++] = ModuleEntry(n, name.length, s, source.length);
		state.moduleBytes += bytes;
		return true;
	}

	/// Genuine ES module evaluation, including relative and dynamic imports.
	/// All imported modules must have been registered in memory first.
	bool runModule(const(char)[] name)
	{
		if (!beginOperation())
			return false;
		scope (exit)
			state.deadlineNs = 0;
		if (!validModuleName(name))
			return fail("Invalid local module name");
		auto entry = findModule(name);
		if (entry is null)
			return fail("Module is not registered in local memory");
		auto handle = ValueHandle(state.context, JS_LoadModule(state.context, "", entry.name));
		if (!checkBudget())
			return false;
		if (handle.failed)
			return exception("Local ES module evaluation failed");
		// The fulfillment value is a module namespace, not a text result.
		return resolveResult(handle);
	}

	bool evalModule(const(char)[] source, const(char)[] name)
	{
		return addModule(name, source) && runModule(name);
	}
}
