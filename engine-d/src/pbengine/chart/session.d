// Actual Chart.js rendering onto an owning native D CanvasRegistry surface.
module pbengine.chart.session;

import pbengine.script : Interpreter, ExecutionLimits, Value, ValueKind, Program, parse;
import pbengine.script : closeScriptRealm;
import pbengine.jsbridge.module_pack : NativeModulePackError;
import pbengine.jsbridge.session_support : SessionDiagnostic, settledResult;
import pbengine.jsbridge.dom_facade_host : LocalDomFacadeHost;
import pbengine.jsbridge.local_platform : LocalPlatformHost;
import pbengine.dom : Document, NodeId;
import pbengine.html : HtmlDiagnostic, parseHtml;
import pbengine.webgeometry : NativeGeometry;
import pbengine.modules.types : ModulePackStats, ModulePackDiagnostic;
import pbengine.chart.bundle : registerChartPack;
import pbengine.font : Font;
import pbengine.surface : GraySurface, maxSurfaceDimension;
import pbengine.svg : SvgViewport;
import pbengine.chart.input : chartInput;
import pbengine.chart.adapter : bootstrap, libraryEntry, invocation;
import pbengine.chart.timing : ChartTimings, elapsedMs;
import core.time : MonoTime;
import std.conv : to;

enum ChartStage : ubyte {
	none,
	document,
	vm,
	platform,
	dom,
	canvas,
	bundle,
	importLibrary,
	render,
	output
}

private ExecutionLimits chartLimits()
{
	ExecutionLimits limits;
	// The 480x320 validated library probe uses 4M instructions and 64MiB.
	// Reader viewports charge actual painted surface area, so the bounded
	// production session supports larger pages with a measured-work cap.
	limits.instructions = 12_000_000;
	limits.allocationBytes = 96 * 1024 * 1024;
	limits.validationSteps = 1_000_000;
	limits.bindings = 16_384;
	limits.maxJobs = 10_000;
	limits.maxModuleBytes = 32 * 1024 * 1024;
	return limits;
}

final class ChartSession {
	private Document doc;
	private Interpreter vm;
	private NativeGeometry geometry;
	private LocalPlatformHost platform;
	private LocalDomFacadeHost host;
	private SessionDiagnostic diagnostic;
	private Program renderProgram;
	private NodeId canvasId;
	private uint width, height;
	private bool libraryLoaded;
	private char[64] libraryVersion = 0;
	ModulePackStats pack;
	ModulePackDiagnostic packError;
	ChartStage stage;
	ChartTimings timing;

nothrow:
	/// Explicit close is required before the worker-owned fonts expire.
	void close()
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
		canvasId = 0;
		width = height = 0;
		libraryLoaded = false;
		libraryVersion[0] = 0;
		diagnostic.clear();
		stage = ChartStage.none;
		timing = ChartTimings.init;
	}

	const(char)* errorCString() const
	{
		return diagnostic.errorCString;
	}

	const(char)* chartVersion() const
	{
		return libraryVersion.ptr;
	}

	uint lastJsJobs() const
	{
		return vm is null ? 0 : vm.lastJobsExecuted;
	}

	size_t geometryQueries() const
	{
		return geometry is null ? 0 : geometry.queries;
	}

	size_t geometryFailures() const
	{
		return geometry is null ? 0 : geometry.failures;
	}

	size_t allocatedPixels() const
	{
		return host is null ? 0 : host.allocatedCanvasPixels;
	}

	bool prepare(const(char)* packPath, ref Font regular, ref Font mono, uint w, uint h)
	{
		diagnostic.clear();
		if (vm !is null || doc !is null) {
			diagnostic.set("Chart.js session is already prepared");
			return false;
		}
		if (!w || !h || w > maxSurfaceDimension || h > maxSurfaceDimension
				|| !regular.pixelSize || !mono.pixelSize) {
			diagnostic.set("Invalid chart viewport or local font");
			return false;
		}
		width = w;
		height = h;
		try {
			stage = ChartStage.document;
			auto began = MonoTime.currTime;
			HtmlDiagnostic issue;
			if (!parseHtml("<html><head></head><body><canvas id=\"pb740-chart\"></canvas></body></html>",
					doc, issue)) {
				diagnostic.set("Cannot create local Chart.js document");
				return false;
			}
			canvasId = doc.findById("pb740-chart");
			if (!canvasId || !doc.setAttribute(canvasId, "width",
					w.to!string) || !doc.setAttribute(canvasId, "height", h.to!string)) {
				diagnostic.set("Cannot set local Chart.js canvas dimensions");
				return false;
			}
			timing.documentMs = elapsedMs(began);
			geometry = new NativeGeometry;
			geometry.font = &regular;
			geometry.viewport = SvgViewport(0, 0, w, h);
			stage = ChartStage.vm;
			began = MonoTime.currTime;
			vm = new Interpreter(chartLimits());
			timing.vmMs = elapsedMs(began);
			// Intl.NumberFormat is installed while the QuickJS realm is
			// created (numberformat.js); no separate JS shim stage.
			timing.numberFormatMs = 0;
			stage = ChartStage.platform;
			began = MonoTime.currTime;
			platform = new LocalPlatformHost(vm);
			platform.install();
			timing.timersMs = platform.timersUs / 1000.0;
			timing.graphemeMs = platform.graphemeUs / 1000.0;
			timing.platformMs = elapsedMs(began) - timing.timersMs - timing.graphemeMs;
			stage = ChartStage.dom;
			began = MonoTime.currTime;
			host = new LocalDomFacadeHost(doc, geometry.provider());
			stage = ChartStage.canvas;
			const canvasBegan = MonoTime.currTime;
			host.enableCanvas(&regular, &mono);
			timing.canvasMs = elapsedMs(canvasBegan);
			stage = ChartStage.dom;
			host.install(vm);
			// The shared DOM facade installs its canvas methods during
			// installation; canvasMs accounts only for native attachment.
			timing.domMs = elapsedMs(began) - timing.canvasMs;
			stage = ChartStage.bundle;
			began = MonoTime.currTime;
			pack = registerChartPack(vm, packPath);
			packError = ModulePackDiagnostic.init;
			timing.packMs = elapsedMs(began);
			return true;
		} catch (NativeModulePackError failure) {
			packError = failure.diagnostic;
			diagnostic.capture(vm, failure);
		} catch (Exception failure)
			diagnostic.capture(vm, failure);
		return false;
	}

	bool loadLibrary()
	{
		diagnostic.clear();
		if (vm is null || libraryLoaded || stage != ChartStage.bundle) {
			diagnostic.set("Chart.js session has no prepared library");
			return false;
		}
		stage = ChartStage.importLibrary;
		try {
			const began = MonoTime.currTime;
			vm.registerModule(libraryEntry, bootstrap);
			auto ns = vm.executeModule(libraryEntry);
			auto versionValue = vm.get(ns, "version"w);
			if (versionValue.kind != ValueKind.text) {
				diagnostic.set("Chart.js bundle returned no version");
				return false;
			}
			auto text = versionValue.asText.to!string;
			if (!text.length || text.length >= libraryVersion.length) {
				diagnostic.set("Invalid Chart.js version");
				return false;
			}
			libraryVersion[0 .. text.length] = text[];
			libraryVersion[text.length] = 0;
			vm.bind("__pbChartRenderer", vm.get(ns, "render"w));
			renderProgram = parse(invocation);
			timing.importMs = elapsedMs(began);
			libraryLoaded = true;
			return true;
		} catch (Exception failure)
			diagnostic.capture(vm, failure);
		return false;
	}

	/// Borrowed pixels remain valid until the next render or close().
	/// JSON configuration data cannot inject JS source or host filesystem I/O.
	bool render(const(char)[] jsonConfig, out GraySurface* surface)
	{
		surface = null;
		stage = ChartStage.render;
		diagnostic.clear();
		const began = MonoTime.currTime;
		if (!libraryLoaded) {
			diagnostic.set("Chart.js library is not loaded");
			return false;
		}
		try {
			vm.bind("__pbChartConfig", chartInput(jsonConfig));
			scope (exit)
				vm.unbindHost("__pbChartConfig");
			auto result = settledResult(vm.execute(renderProgram));
			if (result.kind != ValueKind.text || result.asText != "rendered"w) {
				diagnostic.set("Chart.js did not finish local rendering");
				return false;
			}
			stage = ChartStage.output;
			surface = host.canvasSurfaceFor(canvasId);
			if (surface is null || !surface.valid || surface.width != width
					|| surface.height != height) {
				diagnostic.set("Chart.js did not render requested D canvas pixels");
				surface = null;
				return false;
			}
			timing.renderMs = elapsedMs(began);
			return true;
		} catch (Exception failure) {
			diagnostic.capture(vm, failure);
			surface = null;
		}
		return false;
	}
}
