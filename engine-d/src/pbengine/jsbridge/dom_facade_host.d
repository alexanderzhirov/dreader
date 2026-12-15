/// Full local DOM facade backed by the same D dispatcher as the working
/// renderer. No duplicate DOM tree, QuickJS linkage, network, or OS APIs.
module pbengine.jsbridge.dom_facade_host;

import pbengine.script;
import pbengine.jsbridge.canvas_host : LocalCanvasHost;
import pbengine.dom : Document, NodeId;
import pbengine.webdom.dispatch : DomDispatcher;
import pbengine.webdom.facade : domFacade;
import pbengine.webdom.geometry : GeometryProvider;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import std.conv : to;
import std.math : isFinite, trunc;
import std.utf : UTFException;

final class LocalDomFacadeHost {
	private Document document;
	private DomDispatcher dispatcher;
	private LocalCanvasHost canvas;
	private Interpreter vm;
	private bool active;

	this(Document tree, GeometryProvider geometry = GeometryProvider.init)
	{
		if (tree is null || !tree.root)
			throw new JsError(ErrorKind.type, Span.init, "local document required");
		document = tree;
		dispatcher = new DomDispatcher(tree, geometry);
		active = true;
	}

	void enableCanvas(Font* regular, Font* mono)
	{
		if (!active || vm !is null || canvas !is null)
			throw new JsError(ErrorKind.type, Span.init,
					"configure local facade canvas before install");
		canvas = new LocalCanvasHost(document, regular, mono);
	}

	private Value dispatch(Value[] args)
	{
		if (!active || !args.length || args.length > 16)
			throw new JsError(ErrorKind.type, Span.init, "invalid local DOM call");
		vm.tick(Span.init, args.length);
		const(char)[][] strings = new const(char)[][args.length];
		foreach (i, arg; args) {
			if (arg.kind != ValueKind.text)
				throw new JsError(ErrorKind.type, Span.init,
						"local DOM dispatcher expects strings");
			try
				strings[i] = scriptUtf8(arg);
			catch (UTFException) {
				throw new JsError(ErrorKind.unsupported, Span.init,
						"unpaired surrogate in local DOM call");
			}
		}
		const(char)[] text;
		if (!dispatcher.invoke(strings, text))
			throw new JsError(ErrorKind.type, Span.init, text.idup);
		// Copy the response before the next operation can mutate its buffer.
		vm.allocate(Span.init, text.length * 2);
		return scriptText(text.idup);
	}

	private Value canvasFactory(Value[] args)
	{
		if (!active || canvas is null || args.length != 3
				|| args[0].kind != ValueKind.number || args[2].kind != ValueKind.text)
			throw new JsError(ErrorKind.type, Span.init, "invalid local canvas call");
		const id = args[0].asNumber;
		if (!isFinite(id) || id < 1 || id > NodeId.max || id != trunc(id))
			throw new JsError(ErrorKind.type, Span.init, "invalid local canvas node ID");
		return canvas.facadeContext(cast(NodeId) id, args[1], args[2].asText);
	}

	void install(Interpreter interpreter)
	{
		if (!active || vm !is null)
			throw new JsError(ErrorKind.type, Span.init,
					"local DOM facade already installed/closed");
		vm = interpreter;
		vm.bind("__pbengineDOM", &dispatch);
		scope (failure)
			vm.unbindHost("__pbengineDOM");
		vm.execute(parse(domFacade));
		vm.unbindHost("__pbengineDOM");
		auto global = vm.intrinsic("globalThis");
		// The strict-subset global environment exposes explicit bindings;
		// publish the actual objects created by the shared facade, never
		// substitute dummy DOM constructors or independent node maps.
		foreach (name; [
			"window", "self", "document", "EventTarget", "Event", "CustomEvent",
			"addEventListener", "removeEventListener", "dispatchEvent", "Node",
			"Element", "HTMLElement", "HTMLCanvasElement", "HTMLTemplateElement",
			"SVGElement", "SVGGraphicsElement", "SVGSVGElement", "CharacterData",
			"Text", "Comment", "Attr", "Document", "DocumentFragment",
			"DocumentType", "DOMTokenList", "CSSStyleDeclaration", "DOMRect",
			"DOMMatrix", "DOMPoint", "DOMImplementation", "DOMParser",
			"NodeFilter", "NodeIterator", "XMLSerializer", "getComputedStyle"
		]) {
			auto value = vm.get(global, name.to!wstring);
			if (value.kind == ValueKind.undefined)
				throw new JsError(ErrorKind.type, Span.init,
						"local DOM facade did not expose " ~ name);
			vm.bind(name, value);
		}
		if (canvas !is null) {
			canvas.install(vm, false);
			auto install = vm.get(global, "__pbengineInstallCanvas"w);
			if (install.kind != ValueKind.object)
				throw new JsError(ErrorKind.type, Span.init, "local DOM canvas factory missing");
			vm.call(install, global, [Value.nativeFunction(&canvasFactory)]);
		}
	}

	@property const(Document) tree() const
	{
		return document;
	}

	@property size_t allocatedCanvasPixels() const nothrow
	{
		return canvas is null ? 0 : canvas.allocatedPixels;
	}

	GraySurface* canvasSurfaceFor(NodeId id)
	{
		return canvas is null ? null : canvas.surfaceFor(id);
	}

	void close()
	{
		if (!active)
			return;
		active = false;
		if (canvas !is null)
			canvas.close();
		if (dispatcher !is null)
			dispatcher.close();
		canvas = null;
		dispatcher = null;
		document = null;
		vm = null;
	}
}
