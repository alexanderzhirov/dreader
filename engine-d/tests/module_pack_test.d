/// Real local platform and immutable module pack smoke tests on QuickJS.
module module_pack_test;
import pbengine.script;
import pbengine.jsbridge.local_platform : LocalPlatformHost;
import pbengine.jsbridge.module_pack : NativeModulePack;
import std.stdio : writeln, stderr;

int main(string[] args)
{
	if (args.length != 2) {
		stderr.writeln("Usage: module-pack-test /absolute/mermaid.pbm");
		return 2;
	}
	ExecutionLimits limits;
	limits.instructions = 128_000_000;
	limits.allocationBytes = 512 * 1024 * 1024;
	limits.validationSteps = 2_000_000;
	limits.bindings = 16_384;
	limits.callDepth = 96;
	limits.expressionDepth = 384;
	limits.maxJobs = 10_000;
	auto vm = new Interpreter(limits);
	scope (exit)
		closeScriptRealm(vm);
	auto platform = new LocalPlatformHost(vm);
	scope (exit)
		platform.close();
	try {
		platform.install();
		const tests = q"JS
(() => {
 const a=new TextEncoder(),b=new TextDecoder();
 const sample='Русский 😀\0';
 if (b.decode(a.encode(sample))!==sample)throw Error('UTF-8 round trip');
 if (b.decode(a.encode('\ud800'))!=='\ufffd')throw Error('surrogate replacement');
 const dest=new Uint8Array(3),m=a.encodeInto('é😀',dest);
 if(m.read!==1||m.written!==2)throw Error('encodeInto boundary');
 if(b.decode(new Uint8Array([0xe2,0x82]),{stream:true})!==''||b.decode(new Uint8Array([0xac]))!=='€')throw Error('stream');
 if(atob(' YWJj\n')!=='abc'||btoa('abc')!=='YWJj'||CSS.escape('1 x')!=='\\31 \\ x')throw Error('base64/CSS');
 if(!'M12,34'.match(/^([A-Z])([0-9]+)/)||RegExp.$1!=='M'||RegExp.$2!=='12'||RegExp.rightContext!==',34')throw Error('RegExp legacy captures');
 const original={name:'test',map:new Map(),typed:new Uint16Array([1,65535])};
 original.self=original;original.map.set(original,'cycle');
 const copied=structuredClone(original);
 if(copied===original||copied.self!==copied||copied.map.get(copied)!=='cycle'||copied.typed[1]!==65535)throw Error('structuredClone');
 let rejected=false;try{structuredClone(()=>{})}catch(e){rejected=e.name==='DataCloneError'}
 if(!rejected)throw Error('structuredClone invalid type not rejected');
 const css=new CSSStyleSheet();css.insertRule(':root{--mermaid-font-family:JetBrains Mono}',0);
 if(css.cssRules.length!==1||!css.cssRules[0].cssText.includes('--mermaid-font-family'))throw Error('CSSOM');
 css.replaceSync('a{color:black} @keyframes fade {from{opacity:0}to{opacity:1}} b{color:white}');
 if(css.cssRules.length!==2)throw Error('CSSOM static rule ingestion');
 if(!(performance.now()>=0 && performance.timeOrigin>0))throw Error('clock');
 if(typeof fetch!=='undefined'||typeof WebSocket!=='undefined')throw Error('unexpected network API');
 return 'platform-pass';
})()
JS";
		auto result = vm.execute(parse(tests));
		if (result.kind != ValueKind.text || result.asText != "platform-pass"w)
			return 1;
		auto pack = new NativeModulePack(args[1]);
		pack.registerInto(vm, "mermaid.js");
		writeln("PASS local platform UTF-8/base64/CSS/timing, modules=",
				pack.moduleCount, " bytes=", pack.sourceBytes, " pack=", pack.packBytes);
		vm.registerModule("module-pack-test.js", `import mermaid from './mermaid.js'; export const result=typeof mermaid.render==='function'?'import-pass':'missing-render';`);
		auto loaded = vm.get(vm.executeModule("module-pack-test.js"), "result"w);
		if (loaded.kind != ValueKind.text || loaded.asText != "import-pass"w)
			return 1;
		writeln("PASS genuine Mermaid ESM module imports without filesystem/network resolver");
		return 0;
	} catch (Exception failure) {
		stderr.writeln("Script platform or pack failed: ", failure.msg);
		return 1;
	}
}
