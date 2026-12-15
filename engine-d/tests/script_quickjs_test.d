/// Focused runtime tests for the local QuickJS adapter and its host
/// bindings.
module script_quickjs_test;
import pbengine.script;
import pbengine.jsbridge.session_support : settledResult;
import pbengine.jsbridge.local_timers : LocalTimers;
import std.algorithm.searching : canFind;
import std.stdio : writeln;
import std.exception : assertThrown;

private void transferAndModules()
{
	auto realm = new ScriptRealm;
	scope (exit)
		closeScriptRealm(realm);
	assert(realm.execute(parse("40+2")).asNumber == 42);
	assert(realm.execute(parse("'\U0001f600'")).asText == "\U0001f600"w);
	assert(realm.execute(parse("'\\ud800'")).asText[0] == 0xd800);
	assertThrown!JsError(realm.bind("invalid", Value.text(cast(wstring)[
		cast(wchar) 0xd800
	].idup)));
	assert(realm.execute(parse("typeof std+' '+typeof os+' '+typeof fetch"))
			.asText == "undefined undefined undefined"w);
	realm.registerModule("chunks/data.js", "export const answer=42;");
	realm.registerModule("test.js",
			"import {answer} from './chunks/data.js'; export const value=answer+1;");
	auto ns = realm.executeModule("test.js");
	assert(realm.get(ns, "value"w).asNumber == 43);
	realm.registerModule("outside.js", "import '/outside/file.js';");
	assertThrown!JsError(realm.executeModule("outside.js"));
	assertThrown!JsError(realm.registerModule("../outside.js", "export {};"));
	assertThrown!JsError(realm.registerModule("https://host/a.js", "export {};"));
	assert(settledResult(realm.execute(parse("Promise.resolve('ok')"))).asText == "ok"w);
	assertThrown!JsError(settledResult(realm.execute(parse("new Promise(()=>{})"))));
	assertThrown!JsError(settledResult(realm.execute(parse("Promise.reject(Error('sentinel'))"))));
}

private void nativeCallbacks()
{
	auto realm = new ScriptRealm;
	scope (exit)
		closeScriptRealm(realm);
	Value remembered;
	realm.bind("remember", (Value[] args) {
		remembered = args[0];
		retainScriptValue(realm, remembered);
		return Value.undefinedValue;
	});
	scope (exit)
		releaseScriptValue(realm, remembered);
	realm.execute(parse("remember(()=>211)"));
	realm.execute(parse("1+2")); // previous temporary arena is retired
	assert(realm.call(remembered, Value.undefinedValue, []).asNumber == 211);
	auto target = new JsObject(realm.prototypeFor(ValueKind.object));
	auto accessor = new NativeFunction((NativeContext context, Value self, Value[] args) {
		assert(sameScriptObject(self, Value.object(target)));
		return Value.number(42);
	});
	target.defineOwn("answer"w, PropertyDescriptor.access(Value.object(accessor),
			Value.undefinedValue, true, true));
	realm.bind("target", Value.object(target));
	assert(realm.execute(parse("target.answer")).asNumber == 42);
	realm.bind("reject", delegate Value(Value[] args) {
		throw new JsError(ErrorKind.type, Span.init, "host sentinel");
	});
	assert(realm.execute(parse("try {reject()}catch(e){e.message}")).asText == "host sentinel"w);
	realm.bind("rangeError", delegate Value(Value[] args) {
		throw new JsError(ErrorKind.range, Span.init, "range sentinel");
	});
	assert(realm.execute(parse("try {rangeError()}catch(e){e.name}")).asText == "RangeError"w);
	realm.bind("quota", delegate Value(Value[] args) {
		throw new JsError(ErrorKind.resourceLimit, Span.init, "host quota");
	});
	assertThrown!JsError(realm.execute(parse("try{quota()}catch(e){}; 1")));
}

private void jobsAndLimits()
{
	ExecutionLimits limits;
	limits.maxJobs = 16;
	limits.deadlineSeconds = 1;
	limits.memoryLimit = 32 * 1024 * 1024;
	auto realm = new ScriptRealm(limits);
	scope (exit)
		closeScriptRealm(realm);
	auto timers = new LocalTimers(realm);
	scope (exit)
		timers.close();
	realm.bind("queueMicrotask", (Value[] args) {
		queueScriptMicrotask(realm, args[0]);
		return Value.undefinedValue;
	});
	realm.execute(parse("globalThis.events=[]; setTimeout((x)=>events.push(x),0,'timer'); queueMicrotask(()=>events.push('microtask')); Promise.resolve().then(()=>events.push('promise'));"));
	assert(realm.execute(parse("events.join(',')")).asText == "microtask,promise,timer"w);
	assertThrown!JsError(realm.execute(
			parse("(function repeat(){Promise.resolve().then(repeat)})()")));
	// Fresh independent realms keep job-limit failures separate from other
	// watchdog checks; a failed worker never silently switches engines.
	auto deadline = new ScriptRealm(limits);
	scope (exit)
		closeScriptRealm(deadline);
	assertThrown!JsError(deadline.execute(parse("while(true){}")));
	auto memory = new ScriptRealm(limits);
	scope (exit)
		closeScriptRealm(memory);
	assertThrown!JsError(memory.execute(parse("new Array(100000000).fill(1)")));
}

/// The start-anchored RegExp fast path in `regexp-legacy.js` must return
/// exactly what the general exec path returns, keep the legacy statics and
/// skip QuickJS's scan over every start position.
private void regexpFastPath()
{
	auto realm = new ScriptRealm;
	scope (exit)
		closeScriptRealm(realm);
	enum script = q"JS
(() => {
  const json=r=>r===null?'null':JSON.stringify([[...r],r.index,r.input,r.groups,
    r.indices?[...r.indices]:null]);
  const cases=[[/^(?:a)/,'abc'],[/^(?:a)/,'bac'],[/^(?:a|b)c/,'bcx'],[/^[|]x/,'|x'],
    [/^\|x/,'|x'],[/^(a)(b)?/,'acd'],[/^a/i,'Abc'],[/^a./s,'a\n'],
    [/^\u{1F600}/u,'\u{1F600}x'],[/^(?<n>a)/d,'ab'],[/^a/,'xa'],[/^$/,'']];
  for(const [re,s] of cases){
    // A global copy from lastIndex 0 takes QuickJS's general path.
    const reference=new RegExp(re.source,re.flags+'g');
    if(json(re.exec(s))!==json(reference.exec(s)))return 'mismatch '+re;
    if(re.lastIndex!==0)return 'lastIndex '+re;
  }
  if(/^a|b/.exec('xb').index!==1)return 'top-level alternation';
  if(/^a/m.exec('x\na').index!==2)return 'multiline';
  if('abc'.match(/^(?:ab)/)[0]!=='ab'||!/^a/.test('ab')||'abc'.replace(/^a/,'z')!=='zbc')
    return 'string methods';
  /^(a)(b)/.exec('abcd'); RegExp.input='other';
  if(RegExp.$1!=='a'||RegExp.$2!=='b'||RegExp.lastMatch!=='ab'||RegExp.leftContext!==''||
     RegExp.rightContext!=='cd'||RegExp.input!=='other'||RegExp.lastParen!=='b')return 'statics';
  /c(d)/.exec('abcd');
  if(RegExp.leftContext!=='ab'||RegExp.rightContext!==''||RegExp.lastParen!=='d')return 'statics again';
  const r=/^a/; if(r.exec('ba')!==null)return 'anchored';
  r.compile('a'); const moved=r.exec('ba'); if(moved===null||moved.index!==1)return 'compile';
  try{RegExp.prototype.exec.call({},'x');return 'receiver';}
  catch(e){if(!(e instanceof TypeError))return 'receiver type';}
  const input='A-->B; '.repeat(400),rules=[],global=[];
  for(let i=0;i<40;i++){rules.push(new RegExp('^(?:kw'+i+'\\b)'));global.push(new RegExp('^(?:kw'+i+'\\b)','g'));}
  let t=Date.now(); for(let k=0;k<100;k++)for(const re of rules)input.match(re); const fast=Date.now()-t;
  t=Date.now(); for(let k=0;k<100;k++)for(const re of global){re.lastIndex=0;re.exec(input);} const slow=Date.now()-t;
  return (fast+1)*10<slow?'ok':'slow fast='+fast+' general='+slow;
})()
JS";
	const result = realm.execute(parse(script)).asText;
	if (result != "ok"w)
		writeln("regexp fast path: ", result);
	assert(result == "ok"w);
}

int main()
{
	transferAndModules();
	nativeCallbacks();
	jobsAndLimits();
	regexpFastPath();
	writeln("QUICKJS_SCRIPT_PASS");
	return 0;
}
