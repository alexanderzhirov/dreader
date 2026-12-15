/// Actual local clock and diagnostic console, not network-capable Web APIs.
module pbengine.webplatform.platform;

import pbengine.js : JsVm, JsResult;
import pbengine.webplatform.cssom_bridge : bindCssOm;
import core.stdc.stdlib : malloc, free;
import core.stdc.stdio : snprintf, fwrite, stderr, fputc;
import core.stdc.string : memcmp;
import core.sys.posix.time : clock_gettime, timespec, CLOCK_MONOTONIC, CLOCK_REALTIME;

private immutable char[] encodingSource = import("pbengine/webplatform/encoding.js");
private immutable char[] cloneSource = import("pbengine/webplatform/clone.js");
private immutable char[] regexSource = import("pbengine/webplatform/regexp-legacy.js");
private immutable char[] glue = q"JS
(() => {
  const call=globalThis.__pbLocalPlatform;
  delete globalThis.__pbLocalPlatform;
  const now=()=>Number(call('now'));
  const timeOrigin=Number(call('timeOrigin'));
  Object.defineProperty(globalThis,'performance',{value:Object.freeze({now,timeOrigin}),configurable:true});
  const emit=(level,args)=>{call('log',level,args.map(arg=>{
    try {if(arg instanceof Error)return String(arg)+'\n'+String(arg.stack||'');return typeof arg==='string'?arg:typeof arg==='object'&&arg!==null?JSON.stringify(arg)??String(arg):String(arg)}
    catch {return String(arg)}
  }).join(' ').slice(0,4096));};
  const console={};
  for(const level of ['debug','log','info','warn','error','trace'])console[level]=(...args)=>emit(level,args);
  console.assert=(condition,...args)=>{if(!condition)emit('error',['Assertion failed',...args]);};
  Object.defineProperty(globalThis,'console',{value:console,configurable:true,writable:true});
  Object.defineProperty(globalThis,'queueMicrotask',{value:callback=>{
    if(typeof callback!=='function')throw TypeError('Callback must be a function');
    Promise.resolve().then(callback);
  },configurable:true,writable:true});
})();
JS";

private struct PlatformState {
	double origin, timeOrigin;
	uint logCount;
	char[64] buffer;
}

private bool clockMs(int kind, out double value) @nogc nothrow
{
	timespec t;
	if (clock_gettime(kind, &t) != 0)
		return false;
	value = cast(double) t.tv_sec * 1000.0 + cast(double) t.tv_nsec / 1_000_000.0;
	return true;
}

private bool equals(const(char)* p, size_t n, const(char)[] expected) @nogc nothrow
{
	return n == expected.length && !memcmp(p, expected.ptr, n);
}

private extern (C) void localPlatformRelease(void* p) @nogc nothrow
{
	free(p);
}

private extern (C) int localPlatformInvoke(void* opaque, size_t argc,
		const(char*)* args, const(size_t)* lengths, const(char)** output, size_t* length) @nogc nothrow
{
	auto s = cast(PlatformState*) opaque;
	if (argc == 1 && (equals(args[0], lengths[0], "now") || equals(args[0],
			lengths[0], "timeOrigin"))) {
		double n = s.timeOrigin;
		if (equals(args[0], lengths[0], "now")) {
			if (!clockMs(CLOCK_MONOTONIC, n))
				return 0;
			n -= s.origin;
		}
		const written = snprintf(s.buffer.ptr, s.buffer.length, "%.6f", n);
		if (written < 0 || written >= s.buffer.length)
			return 0;
		*output = s.buffer.ptr;
		*length = cast(size_t) written;
		return 1;
	}
	if (argc == 3 && equals(args[0], lengths[0], "log")) {
		if (s.logCount < 256) {
			++s.logCount;
			fwrite("js.console ".ptr, 1, "js.console ".length, stderr);
			fwrite(args[1], 1, lengths[1], stderr);
			fputc(' ', stderr);
			fwrite(args[2], 1, lengths[2], stderr);
			fputc('\n', stderr);
		}
		*output = null;
		*length = 0;
		return 1;
	}
	*output = "Unsupported local platform call".ptr;
	*length = "Unsupported local platform call".length;
	return 0;
}

bool bindLocalPlatform(JsVm vm) @nogc nothrow
{
	auto state = cast(PlatformState*) malloc(PlatformState.sizeof);
	if (state is null)
		return false;
	*state = PlatformState.init;
	if (!clockMs(CLOCK_MONOTONIC, state.origin) || !clockMs(CLOCK_REALTIME,
			state.timeOrigin) || !vm.registerHost("__pbLocalPlatform", state,
			&localPlatformInvoke, &localPlatformRelease)) {
		free(state);
		return false;
	}
	JsResult result;
	return vm.eval(glue, result) && vm.eval(encodingSource, result)
		&& vm.eval(cloneSource, result) && vm.eval(regexSource, result) && bindCssOm(vm);
}
