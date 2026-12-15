/// Real upstream KaTeX on the bounded, local QuickJS module registry.
/// The actual MathML is later laid out by D; trust=false denies host markup.
module pbengine.katex.session;

import pbengine.script : Interpreter, ExecutionLimits, Program, Value,
	ValueKind, parse, JsError, ErrorKind, Span;
import pbengine.script : closeScriptRealm;
import pbengine.jsbridge.module_pack : NativeModulePack, NativeModulePackError;
import pbengine.jsbridge.session_support : SessionDiagnostic, storeText;
import pbengine.jsbridge.local_console : LocalConsoleHost;
import pbengine.js_result : JsResult, JsKind;
import pbengine.modules.types : ModulePackStats, ModulePackDiagnostic;
import std.conv : to;

enum maxFormulaBytes = 64 * 1024;
enum KatexStage : ubyte {
	none,
	vm,
	platform,
	bundle,
	importLibrary,
	render
}

// Document-provided formula data is passed as typed immutable JS strings,
// never interpolated into executable source or into the module registry.
private enum entry = "reader-katex.js";
private enum bootstrap = q"JS
import katex from './katex.js';
export const ready=typeof katex.renderToString==='function';
export const render=(tex,displayMode)=>katex.renderToString(tex,{
    displayMode,output:'mathml',throwOnError:true,strict:'warn',trust:false,maxExpand:1000,maxSize:10
});
JS";
private enum invoke = "__pbKatexRender(__pbKatexTex,__pbKatexDisplay)";

final class KatexSession {
	private Interpreter vm;
	private LocalConsoleHost console;
	private Program renderProgram;
	private SessionDiagnostic diagnostic;
	private bool loaded;
	ModulePackStats pack;
	ModulePackDiagnostic packError;
	KatexStage stage;

	// Session owns no unmanaged buffers; explicit close releases the
	// QuickJS runtime before dropping the GC graph.
	void close() nothrow
	{
		if (console !is null)
			console.close();
		if (vm !is null)
			try
				closeScriptRealm(vm);
			catch (Exception failure)
				diagnostic.capture(vm, failure);
		console = null;
		vm = null;
		renderProgram = Program.init;
		loaded = false;
		stage = KatexStage.none;
	}

	bool prepare(const(char)* bundlePath) nothrow
	{
		if (vm !is null)
			return false;
		diagnostic.clear();
		pack = ModulePackStats.init;
		packError = ModulePackDiagnostic.init;
		try {
			ExecutionLimits limits;
			// Same resource profile validated by the physical KaTeX corpus.
			limits.instructions = 4_000_000;
			limits.allocationBytes = 64 * 1024 * 1024;
			limits.validationSteps = 1_000_000;
			limits.bindings = 16_384;
			stage = KatexStage.vm;
			vm = new Interpreter(limits);
			stage = KatexStage.platform;
			console = new LocalConsoleHost(vm);
			console.install();
			stage = KatexStage.bundle;
			auto sources = new NativeModulePack(bundlePath);
			sources.registerInto(vm, "katex.js");
			pack = sources.stats();
			stage = KatexStage.importLibrary;
			vm.registerModule(entry, bootstrap);
			auto ns = vm.executeModule(entry);
			auto ready = vm.get(ns, "ready"w);
			if (ready.kind != ValueKind.boolean || !ready.asBoolean)
				throw new JsError(ErrorKind.type, Span.init,
						"Expected the actual local KaTeX renderToString function");
			vm.bind("__pbKatexRender", vm.get(ns, "render"w));
			renderProgram = parse(invoke);
			loaded = true;
			return true;
		} catch (Exception e) {
			if (auto bundle = cast(NativeModulePackError) e)
				packError = bundle.diagnostic;
			diagnostic.capture(vm, e);
			return false;
		}
	}

	bool render(const(char)[] tex, bool display, ref JsResult result) nothrow
	{
		if (!tex.length || tex.length > maxFormulaBytes || !loaded)
			return false;
		stage = KatexStage.render;
		diagnostic.clear();
		result.clear();
		try {
			vm.bind("__pbKatexTex", Value.text(tex.to!wstring));
			scope (exit)
				vm.unbindHost("__pbKatexTex");
			vm.bind("__pbKatexDisplay", Value.boolean(display));
			scope (exit)
				vm.unbindHost("__pbKatexDisplay");
			// Fresh bounded evaluation; the validated library and typed
			// callable remain in this one Realm for successive formulas.
			storeText(vm.execute(renderProgram), result);
			return result.kind == JsKind.stringValue && result.text.length > 0;
		} catch (Exception e) {
			diagnostic.capture(vm, e);
			return false;
		}
	}

	const(char)* errorCString() const nothrow
	{
		return diagnostic.errorCString;
	}
}
