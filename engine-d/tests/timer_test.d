module timer_test;
import pbengine.js;
import pbengine.webplatform.timers : bindLocalTimers;
import pbengine.dom : byteEqual;
import core.stdc.stdio : printf;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC;

private double now() nothrow @nogc
{
	timespec t;
	if (clock_gettime(CLOCK_MONOTONIC, &t) != 0)
		return -1;
	return cast(double) t.tv_sec * 1000 + t.tv_nsec / 1_000_000.0;
}

private bool check(JsVm vm, const(char)[] src, const(char)[] expected, bool awaitResult = true) nothrow @nogc
{
	JsResult result;
	const ok = awaitResult ? vm.evalAwait(src, result) : vm.eval(src, result);
	if (!ok) {
		printf("JS FAIL: %.*s\n", cast(int) vm.error.length, vm.error.ptr);
		return false;
	}
	if (!byteEqual(result.text(), expected)) {
		printf("JS mismatch: %.*s expected %.*s\n", cast(int) result.text()
				.length, result.text().ptr, cast(int) expected.length, expected.ptr);
		return false;
	}
	return true;
}

int main()
{
	auto vm = new JsVm;
	scope (exit)
		vm.close();
	JsLimits limits;
	limits.timeoutMs = 500;
	if (!vm.open(limits) || !bindLocalTimers(vm))
		return 1;
	const start = now();
	if (!check(vm, q"JS
new Promise(resolve=>{
    const order=[];
    const cancelled=setTimeout(()=>order.push('bad'),5);
    clearTimeout(cancelled);
    setTimeout(()=>order.push('early'),2);
    Promise.resolve().then(()=>order.push('micro'));
    setTimeout((suffix)=>resolve(order.concat(suffix).join(',')),35,'late');
})
JS", "micro,early,late") || now() - start < 30)
		return 2;
	if (!check(vm, "typeof __pbengineTimerDispatch+' '+typeof __pbengineTimers",
			"undefined undefined"))
		return 3;
	const sync = now();
	if (!check(vm, "globalThis.fired=false;setTimeout(()=>fired=true,750); String(fired)",
			"false", false) || now() - sync > 250)
		return 4;
	const drain = now();
	if (!vm.drainJobs() || now() - drain > 250 || !check(vm, "String(fired)", "false", false))
		return 5;
	if (!check(vm, "try {setTimeout('oops',0);false}catch(e){true}", "true"))
		return 6;
	JsResult result;
	if (vm.evalAwait("new Promise(resolve=>setTimeout(resolve,1000))",
			result) || !vm.resetRequired())
		return 7;
	vm.close();
	limits.maxJobs = 8;
	if (!vm.open(limits) || !bindLocalTimers(vm))
		return 8;
	if (vm.evalAwait("new Promise(()=>{function repeat(){setTimeout(repeat,0)}repeat()})",
			result) || !vm.resetRequired())
		return 9;
	vm.close();
	if (!vm.open() || !bindLocalTimers(vm))
		return 10;
	if (!check(vm,
			"let overfull=false;try{for(let i=0;i<300;i++)setTimeout(()=>{},1000)}catch(e){overfull=true}String(overfull)",
			"true", false))
		return 11;
	printf("LOCAL_TIMER_TEST PASS\n");
	return 0;
}
