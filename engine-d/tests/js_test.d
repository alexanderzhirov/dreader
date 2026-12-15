module js_test;

import pbengine.js;
import core.stdc.stdio : printf, fwrite, stdout;
import core.stdc.string : memcmp;

@nogc nothrow bool same(const(char)[] a, const(char)[] b)
{
	return a.length == b.length && (!a.length || memcmp(a.ptr, b.ptr, a.length) == 0);
}

@nogc nothrow void showError(JsVm vm, const(char)* step)
{
	printf("FAIL %s: %s\n", step, vm.errorCString());
}

@nogc nothrow bool expect(JsVm vm, ref JsResult r, const(char)[] script,
		const(char)[] text, JsKind kind, bool awaitPromise = false)
{
	bool ok = awaitPromise ? vm.evalAwait(script, r) : vm.eval(script, r);
	if (!ok) {
		showError(vm, "eval");
		return false;
	}
	if (r.kind != kind || !same(r.text(), text)) {
		printf("FAIL result kind=%d text=", cast(int) r.kind);
		fwrite(r.text().ptr, 1, r.text().length, stdout);
		printf("\n");
		return false;
	}
	return true;
}

@nogc nothrow bool expectFailure(JsVm vm, ref JsResult r, const(char)[] script, bool awaitPromise)
{
	if (awaitPromise ? vm.evalAwait(script, r) : vm.eval(script, r)) {
		printf("FAIL expected JavaScript error\n");
		return false;
	}
	if (!vm.error().length) {
		printf("FAIL no diagnostic for JavaScript error\n");
		return false;
	}
	return true;
}

private struct HostProbe {
	uint calls, released;
}

private extern (C) @nogc nothrow int hostProbe(void* opaque, size_t argc,
		const(char*)* argv, const(size_t)* lengths, const(char)** output, size_t* outputLength)
{
	auto state = cast(HostProbe*) opaque;
	++state.calls;
	if (argc != 1) {
		*output = "host refused";
		*outputLength = 12;
		return 0;
	}
	// Borrow the argument storage until the adapter makes the real JS string
	// and then releases *all* argument C-string references.
	*output = argv[0];
	*outputLength = lengths[0];
	return 1;
}

private extern (C) @nogc nothrow void releaseProbe(void* opaque)
{
	++(cast(HostProbe*) opaque).released;
}

private struct TaskProbe {
	bool pending = true;
}

private @nogc nothrow int pollProbe(void* opaque, ulong, out ulong due, out uint id)
{
	auto state = cast(TaskProbe*) opaque;
	if (!state.pending)
		return 0;
	state.pending = false;
	id = uint.max;
	return 1;
}

private nothrow bool callbackContracts()
{
	HostProbe probe;
	TaskProbe task;
	auto vm = new JsVm;
	scope (exit)
		vm.close();
	JsResult result;
	if (!vm.open() || !vm.registerHost("nativeProbe", &probe, &hostProbe, &releaseProbe))
		return false;
	// Exact UTF-8 and embedded NUL; the returned string may alias an input.
	if (!expect(vm, result, "nativeProbe('Привет\\0世界')",
			"Привет\0世界", JsKind.stringValue) || probe.calls != 1)
		return false;
	// Type-checking must not invoke a user-supplied conversion, or dispatch
	// a partially converted argument list to the native implementation.
	if (!expectFailure(vm, result, "nativeProbe('prefix',{toString(){throw 'side effect'}})", false)
			|| !same(vm.error(), "TypeError: Native host arguments must be strings")
			|| probe.calls != 1)
		return false;
	// A C variadic error function returning JSValue exercises that ABI too.
	if (!expectFailure(vm, result, "nativeProbe()", false)
			|| !same(vm.error(), "TypeError: host refused") || probe.calls != 2)
		return false;
	if (!expectFailure(vm, result, "nativeProbe(...Array(17).fill('x'))", false)
			|| !same(vm.error(), "TypeError: Invalid native host invocation") || probe.calls != 2)
		return false;
	if (!expect(vm, result,
			"Object.defineProperty(globalThis,'blocked',{value:0,configurable:false}); undefined", "undefined",
			JsKind.undefinedValue) || vm.registerHost("blocked", &probe, &hostProbe, &releaseProbe)
			|| vm.registerHost("bad.name", &probe, &hostProbe,
				&releaseProbe) || probe.released != 0)
		return false;
	immutable string[7] hostNames = [
		"probe1", "probe2", "probe3", "probe4", "probe5", "probe6", "probe7"
	];
	foreach (name; hostNames)
		if (!vm.registerHost(name, &probe, &hostProbe, &releaseProbe))
			return false;
	if (vm.registerHost("overflow", &probe, &hostProbe, &releaseProbe) || probe.released != 0)
		return false;

	// Timer task dispatch crosses the large unsigned immediate-value ABI.
	if (!expect(vm, result, "globalThis.nativeDispatch=(n)=>{globalThis.largeTaskId=n}; undefined", "undefined",
			JsKind.undefinedValue) || !vm.attachTaskPump("nativeDispatch",
			&task, &pollProbe) || !vm.drainJobs() || !expect(vm,
			result, "String(largeTaskId)+'/'+typeof nativeDispatch",
			"4294967295/undefined", JsKind.stringValue))
		return false;

	// Ensure repeated source/evaluation ownership does not retain handles.
	foreach (i; 0 .. 1000)
		if (!expect(vm, result, "Promise.resolve('scoped')", "scoped", JsKind.stringValue, true))
			return false;
	vm.close();
	vm.close();
	return probe.released == 8 && same(result.text(), "scoped");
}

int main()
{
	auto vm = new JsVm;
	scope (exit)
		vm.close();
	JsResult result;
	if (!vm.open())
		return 1;
	if (!expect(vm, result, "42 + 8", "50", JsKind.number) || !expect(vm, result,
			"'Привет 東京'", "Привет 東京", JsKind.stringValue)
			|| !expect(vm, result, "'a\\0b'", "a\0b",
				JsKind.stringValue) || !expect(vm, result, "null", "null", JsKind.nullValue)
			|| !expect(vm, result, "undefined", "undefined", JsKind.undefinedValue)
			|| !expect(vm, result, "true", "true",
				JsKind.boolean) || !expect(vm, result, "({})", "[object Object]", JsKind.object) || !expect(vm,
				result, "Promise.resolve(1)", "[object Promise]", JsKind.promise)
			|| !expect(vm, result, "9007199254740993n + 1n", "9007199254740994",
				JsKind.bigInt) || !expect(vm, result, "globalThis.counter=1; counter", "1",
				JsKind.number) || !expect(vm, result, "counter += 2", "3", JsKind.number) || !expect(vm, result,
				"Array.from(new Set([3,1,2,1])).sort().join(',')", "1,2,3", JsKind.stringValue) || !expect(vm, result,
				"JSON.stringify({x:new Uint8Array([10,20])[1],r:/a+/.test('aaa')})",
				"{\"x\":20,\"r\":true}", JsKind.stringValue))
		return 2;
	printf("PASS classic ECMAScript, persistent realm, UTF-8/NUL text, BigInt, typed arrays\n");

	if (!expect(vm, result, "[typeof require,typeof fetch,typeof XMLHttpRequest,typeof WebSocket,typeof process,typeof os,typeof std,typeof setTimeout,typeof readFile].join(',')",
			"undefined,undefined,undefined,undefined,undefined,undefined,undefined,undefined,undefined",
			JsKind.stringValue) || !expectFailure(vm, result, "import('std')", true) || !expectFailure(vm, result,
			"import('http://example.test/x.js')", true) || !expectFailure(vm,
			result, "import('/etc/passwd')", true))
		return 3;
	printf("PASS no OS/file/network/browser APIs or arbitrary module loading\n");

	if (!expect(vm, result, "globalThis.pending=0; Promise.resolve(7).then(v=>pending=v); pending",
			"0", JsKind.number) || !expect(vm, result, "pending", "0",
			JsKind.number) || !vm.drainJobs() || !expect(vm, result, "pending", "7",
			JsKind.number) || !expect(vm, result, "Promise.resolve(4).then(x=>x*3)", "12", JsKind.number, true)
			|| !expectFailure(vm, result, "Promise.reject('rejected')", true)
			|| !same(vm.error(), "rejected") || !expectFailure(vm,
				result, "new Promise(()=>{})", true) || !expectFailure(vm, result, "throw new Error('test')", false)
			|| !expectFailure(vm, result, "const =", false) || !expect(vm,
				result, "counter", "3", JsKind.number))
		return 4;
	printf("PASS actual Promise jobs, rejection/pending behavior, ordinary error recovery\n");

	if (!vm.addModule("lib/value.js", "export const value=19;") || !vm.addModule("lib/main.js", "import {value} from './value.js'; globalThis.modResult=value*2; globalThis.moduleRuns=(globalThis.moduleRuns||0)+1;") || !vm
			.runModule("lib/main.js") || !vm.runModule("lib/main.js") || !expect(vm,
			result, "modResult", "38", JsKind.number) || !expect(vm, result,
			"moduleRuns", "1", JsKind.number) || !expect(vm,
			result, "import('lib/value.js').then(m=>m.value+1)", "20", JsKind.number, true)
			|| !expectFailure(vm, result,
				"import('lib/value.js',{with:{type:'json'}})",
				true)
			|| !vm.evalModule("globalThis.moduleAwaited=await Promise.resolve(41);",
				"example-await.js") || !expect(vm, result, "moduleAwaited", "41", JsKind.number)
			|| vm.addModule("../bad", "export const x=1;") || vm.addModule("/bad", "export const x=1;")
			|| vm.addModule("http://bad", "export const x=1;") || vm.addModule("lib/value.js",
				"export const value=20;") || vm.evalModule("import 'missing.js';",
				"missing-dependency.js"))
		return 5;
	printf("PASS actual ES modules, relative/dynamic imports, top-level await, immutable in-memory registry, no missing-module fallback\n");

	JsLimits limits;
	limits.maxSourceBytes = 128;
	limits.maxResultBytes = 32;
	limits.maxModules = 1;
	limits.maxModuleBytes = 128;
	if (!vm.open(limits))
		return 6;
	if (vm.addModule("lib/first.js", "export const n=1;") == false || vm.addModule("lib/second.js",
			"export const n=2;") || !expectFailure(vm, result, "'x'.repeat(33)", false))
		return 7;
	char[129] longSource = ' ';
	if (!expectFailure(vm, result, longSource[], false))
		return 8;
	printf("PASS host source/result/module registry limits\n");

	limits = JsLimits.init;
	limits.memoryBytes = 1024 * 1024;
	if (!vm.open(limits))
		return 9;
	if (!expectFailure(vm, result, "new Uint8Array(8*1024*1024)", false))
		return 10;
	printf("PASS actual JS heap memory limit\n");

	limits = JsLimits.init;
	limits.maxJobs = 16;
	if (!vm.open(limits))
		return 11;
	if (!expectFailure(vm, result, "(function f(){Promise.resolve().then(f)})()",
			true) || !vm.resetRequired() || vm.lastJobsExecuted() != 16 || vm.eval("1", result))
		return 12;
	printf("PASS bounded endless microtask queue; explicit reset required\n");

	limits = JsLimits.init;
	limits.timeoutMs = 50;
	if (!vm.open(limits))
		return 13;
	if (!expectFailure(vm, result, "while(true){}", false) || !vm.resetRequired())
		return 14;
	printf("PASS synchronous JS deadline and explicit reset\n");

	if (!vm.open(limits) || !expectFailure(vm, result,
			"Atomics.wait(new Int32Array(new SharedArrayBuffer(4)),0,0)", false))
		return 15;
	printf("PASS blocking Atomics.wait rejected\n");

	if (!vm.open(limits) || !expectFailure(vm, result,
			"throw {toString(){while(true){}}}", false) || !vm.resetRequired())
		return 16;
	printf("PASS deadline also covers exception ToString\n");

	if (!vm.open() || !expect(vm, result, "6*7", "42", JsKind.number))
		return 17;
	vm.close();
	if (!same(result.text(), "42") || vm.isOpen())
		return 18;
	printf("PASS independent UTF-8 result ownership and VM destruction\n");
	if (!callbackContracts()) {
		printf("FAIL host/task ownership\n");
		return 19;
	}
	printf("PASS direct ABI callback strings/NUL, errors, bounded arguments and registry, unsigned task dispatch, exactly-once release\n");
	printf("JS_ENGINE_TEST PASS\n");
	return 0;
}
