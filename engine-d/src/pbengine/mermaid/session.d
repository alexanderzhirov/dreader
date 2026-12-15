/// Real upstream Mermaid on QuickJS with the D DOM/SVG measurement
/// provider. The returned SVG is owned UTF-8, not VM memory.
module pbengine.mermaid.session;

import pbengine.script : Interpreter, ExecutionLimits, Value, ValueKind, Program, parse;
import pbengine.script : closeScriptRealm;
import pbengine.jsbridge.module_pack : NativeModulePack, NativeModulePackError;
import pbengine.jsbridge.session_support : SessionDiagnostic, storeText;
import pbengine.jsbridge.dom_facade_host : LocalDomFacadeHost;
import pbengine.jsbridge.local_platform : LocalPlatformHost;
import pbengine.js_result : JsResult;
import pbengine.dom : Document;
import pbengine.html : parseHtml, HtmlDiagnostic;
import pbengine.font : Font;
import pbengine.svg : SvgViewport;
import pbengine.webgeometry : NativeGeometry;
import pbengine.modules.types : ModulePackStats, ModulePackDiagnostic, ModulePackError;
import pbengine.mermaid.invoke : bootstrap, libraryEntry, maxDiagramBytes, invocation;
import std.conv : to;

private immutable char[] initialDocument = "<html><head></head><body><div id=\"stage\"></div></body></html>";

/// Larger local flowcharts in the document regression corpus need parallel
/// async shape rendering (>128 suspended continuations), deeper layouts,
/// and longer lexer/SVG processing. These finite application-specific limits
/// leave the generic realm defaults unchanged. Allocation budget charges
/// are cumulative logical bytes, not live RSS; the worker also has a watchdog.
private ExecutionLimits mermaidLimits()
{
	ExecutionLimits limits;
	limits.instructions = 600_000_000;
	limits.allocationBytes = 1024 * 1024 * 1024;
	limits.arrayLength = 65_536;
	limits.validationSteps = 8_000_000;
	limits.bindings = 65_536;
	limits.maxJobs = 10_000;
	limits.continuations = 256;
	limits.moduleAstNodes = 750_000;
	limits.moduleTokens = 1_000_000;
	limits.callDepth = 192;
	limits.expressionDepth = 640;
	limits.maxModuleBytes = 32 * 1024 * 1024;
	limits.regularRegexInput = 524_288;
	limits.memoryLimit = 256 * 1024 * 1024;
	limits.stackLimit = 512 * 1024;
	limits.deadlineSeconds = 285;
	return limits;
}

enum MermaidStage : ubyte {
	none,
	document,
	vm,
	platform,
	dom,
	canvas,
	bundle,
	importLibrary,
	initializeLibrary,
	render,
	output
}

final class MermaidSession {
	private Document doc;
	private Interpreter vm;
	private NativeGeometry geometry;
	private LocalPlatformHost platform;
	private LocalDomFacadeHost host;
	private SessionDiagnostic diagnostic;
	private Program renderProgram;
	private bool libraryLoaded;
	ModulePackStats pack;
	ModulePackDiagnostic packError;
	MermaidStage stage;

	/// Explicit close is required before the worker-owned font expires.
	void close() nothrow
	{
		if (host !is null) {
			try
				host.close();
			catch (Exception failure)
				diagnostic.capture(vm, failure);
		}
		if (platform !is null) {
			try
				platform.close();
			catch (Exception failure)
				diagnostic.capture(vm, failure);
		}
		host = null;
		platform = null;
		if (vm !is null)
			try
				closeScriptRealm(vm);
			catch (Exception failure)
				diagnostic.capture(vm, failure);
		vm = null;
		if (doc !is null)
			doc.dispose();
		doc = null;
		if (geometry !is null && geometry.styles.sheet !is null)
			geometry.styles.sheet.dispose();
		geometry = null;
		renderProgram = Program.init;
		libraryLoaded = false;
	}

	const(char)* errorCString() const nothrow
	{
		return diagnostic.errorCString;
	}

	size_t geometryQueries() const nothrow
	{
		return geometry is null ? 0 : geometry.queries;
	}

	size_t geometryTransforms() const nothrow
	{
		return geometry is null ? 0 : geometry.transforms;
	}

	size_t geometryFailures() const nothrow
	{
		return geometry is null ? 0 : geometry.failures;
	}

	size_t cssUpdates() const nothrow
	{
		return geometry is null ? 0 : geometry.styles.updates;
	}

	uint lastJsJobs() const nothrow
	{
		return vm is null ? 0 : vm.lastJobsExecuted;
	}

	/// Reuse only a successfully completed, quiescent local Realm.
	/// Detached DOM nodes have stable IDs (JS wrappers retain them);
	/// never recycle IDs within the Realm. Retire before the bounded
	/// document arenas approach their absolute limits.
	bool canReuse() const
	{
		return libraryLoaded && stage == MermaidStage.output && vm !is null
			&& platform !is null && platform.pendingTasks == 0 && !vm.hasPendingJobs && doc !is null
			&& doc.nodeCount < 32_768 && doc.attributeCount < 65_536
			&& doc.stringBytes < 8 * 1024 * 1024;
	}

	bool prepare(const(char)* bundlePath, ref Font font, SvgViewport viewport) nothrow
	{
		diagnostic.clear();
		if (vm !is null || doc !is null) {
			diagnostic.set("Mermaid session is already prepared");
			return false;
		}
		try {
			stage = MermaidStage.document;
			HtmlDiagnostic issue;
			if (!parseHtml(initialDocument, doc, issue)) {
				diagnostic.set("Cannot create local Mermaid document");
				return false;
			}
			geometry = new NativeGeometry;
			geometry.font = &font;
			geometry.viewport = viewport;
			stage = MermaidStage.vm;
			vm = new Interpreter(mermaidLimits());
			stage = MermaidStage.platform;
			platform = new LocalPlatformHost(vm);
			platform.install();
			stage = MermaidStage.dom;
			host = new LocalDomFacadeHost(doc, geometry.provider());
			stage = MermaidStage.canvas;
			host.enableCanvas(&font, &font);
			host.install(vm);
			stage = MermaidStage.bundle;
			auto modules = new NativeModulePack(bundlePath);
			modules.registerInto(vm, "mermaid.js");
			pack = modules.stats();
			packError = ModulePackDiagnostic.init;
			return true;
		} catch (NativeModulePackError failure) {
			packError = failure.diagnostic;
			diagnostic.capture(vm, failure);
		} catch (Exception failure)
			diagnostic.capture(vm, failure);
		return false;
	}

	bool loadLibrary() nothrow
	{
		diagnostic.clear();
		if (vm is null || stage != MermaidStage.bundle || libraryLoaded) {
			diagnostic.set("Mermaid session has no prepared library");
			return false;
		}
		try {
			stage = MermaidStage.importLibrary;
			vm.registerModule(libraryEntry, bootstrap);
			auto ns = vm.executeModule(libraryEntry);
			stage = MermaidStage.initializeLibrary;
			auto type = vm.get(ns, "rendererType"w);
			if (type.kind != ValueKind.text || type.asText != "function"w) {
				diagnostic.set("Mermaid bundle has no callable renderer");
				return false;
			}
			vm.bind("__pbMermaidRenderer", vm.get(ns, "render"w));
			renderProgram = parse(invocation);
			libraryLoaded = true;
			return true;
		} catch (Exception failure)
			diagnostic.capture(vm, failure);
		return false;
	}

	/// Metering/lease counters are useful for real-world diagrams and failures.
	/// Log no document content; a failed render must not hide its usage.
	private void logRenderUsage() nothrow
	{
		import core.stdc.stdio : printf;

		if (vm !is null)
			printf("native.diagram usage engine=quickjs instruction_counters=unavailable\n");
	}

	bool render(const(char)[] source, ref JsResult result) nothrow
	{
		diagnostic.clear();
		result.clear();
		stage = MermaidStage.render;
		if (!libraryLoaded || !source.length || source.length > maxDiagramBytes) {
			diagnostic.set("Invalid or oversized local Mermaid diagram");
			return false;
		}
		scope (exit)
			logRenderUsage();
		try {
			vm.bind("__pbDiagramSource", Value.text(source.to!wstring));
			scope (exit)
				vm.unbindHost("__pbDiagramSource");
			auto value = vm.execute(renderProgram);
			storeText(value, result);
			if (!result.text.length) {
				diagnostic.set("Mermaid returned empty SVG");
				return false;
			}
			stage = MermaidStage.output;
			return true;
		} catch (Exception failure)
			diagnostic.capture(vm, failure);
		return false;
	}
}
