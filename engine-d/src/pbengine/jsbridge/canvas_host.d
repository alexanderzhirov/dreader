/// Script Canvas binding. All pixels, gradients, paths and drawing state
/// live in the existing renderer's D Canvas2D/CanvasRegistry, keyed by real
/// local DOM node IDs. No network or synthetic pixels.
module pbengine.jsbridge.canvas_host;

import pbengine.script : Interpreter, Value, ValueKind, JsObject, JsError, ErrorKind, Span;
import pbengine.script : NativeContext, retainScriptValue, sameScriptObject;
import pbengine.jsbridge.canvas_binding;
import pbengine.jsbridge.canvas_methods : installCanvasMethods;
import pbengine.jsbridge.canvas_styles : installCanvasStyles;
import pbengine.dom : Document, NodeId, asciiEqual;
import pbengine.canvas : Canvas2D, CanvasGradient;
import pbengine.canvas.web.registry : CanvasRegistry;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import pbengine.svg.colors : parseColor;
import std.conv : to;
import std.math : isFinite, trunc, fmod;
import std.string : strip;

private final class JsCanvasElement : JsObject {
	private LocalCanvasHost host;
	private NodeId node;
	this(LocalCanvasHost host, NodeId id, JsObject prototype)
	{
		super(prototype);
		this.host = host;
		this.node = id;
	}

	override @property wstring typeTag() const
	{
		return "HTMLCanvasElement"w;
	}
}

package final class JsCanvasContext : JsObject {
	private LocalCanvasHost host;
	private NodeId node;
	private Value element;
	this(LocalCanvasHost host, NodeId id, Value element, JsObject prototype)
	{
		super(prototype);
		this.host = host;
		this.node = id;
		this.element = element;
	}

	override @property wstring typeTag() const
	{
		return "CanvasRenderingContext2D"w;
	}

	@property Value canvas()
	{
		host.requireOpen();
		return element;
	}

	@property Canvas2D* nativeContext()
	{
		return host.contextFor(node);
	}

	void chargePaint(NativeContext context)
	{
		// Native rasterizer work is bounded independently of JS steps. Charge
		// the entire surface conservatively for repeated drawing operations.
		auto surface = host.surfaceFor(node);
		if (surface !is null)
			context.tick(Span.init, 1 + surface.pixels.length / 1024);
	}

	bool clipAvailable()
	{
		auto surface = host.surfaceFor(node);
		return surface !is null && host.registry.clipBudget(surface.pixels.length);
	}

	Value createGradient(NativeContext context, bool delegate(ref CanvasGradient) create)
	{
		return host.makeGradient(context, create);
	}

	Value gradientValue(const(void)* identity)
	{
		return host.gradientValue(identity);
	}

	CanvasGradient* asGradient(Value value)
	{
		return host.asGradient(value);
	}
}

package JsCanvasContext canvasReceiver(Value value)
{
	if (value.kind == ValueKind.object)
		if (auto receiver = cast(JsCanvasContext) value.asObject)
			return receiver;
	throw new JsError(ErrorKind.type, Span.init, "incompatible Canvas2D receiver");
}

private final class JsCanvasGradient : JsObject {
	private LocalCanvasHost host;
	private uint id;
	this(LocalCanvasHost host, uint id, JsObject prototype)
	{
		super(prototype);
		this.host = host;
		this.id = id;
	}

	override @property wstring typeTag() const
	{
		return "CanvasGradient"w;
	}

	@property CanvasGradient* nativeGradient()
	{
		host.requireOpen();
		auto gradient = host.registry.gradientAt(id);
		if (gradient is null)
			throw new JsError(ErrorKind.type, Span.init, "invalid canvas gradient");
		return gradient;
	}
}

final class LocalCanvasHost {
	private Document document;
	private CanvasRegistry registry;
	private Interpreter vm;
	private JsObject canvasPrototype, contextPrototype, gradientPrototype;
	private JsCanvasContext[NodeId] contexts;
	private JsCanvasGradient[uint] gradients;

	this(Document tree, Font* regular = null, Font* mono = null)
	{
		document = tree;
		if (!registry.initialize(tree, regular, mono))
			throw new JsError(ErrorKind.type, Span.init, "cannot attach canvas to local document");
	}

	~this()
	{
		registry.dispose();
	}

	void close()
	{
		registry.dispose();
		document = null;
		vm = null;
		contexts = null;
		gradients = null;
		canvasPrototype = contextPrototype = gradientPrototype = null;
	}

	package void requireOpen() const
	{
		if (document is null)
			throw new JsError(ErrorKind.type, Span.init, "local canvas host closed");
	}

	@property size_t allocatedPixels() const nothrow
	{
		return registry.allocatedPixels;
	}

	bool isCanvas(NodeId id)
	{
		return document !is null && registry.canvasNode(id);
	}

	GraySurface* surfaceFor(NodeId id)
	{
		requireOpen();
		return registry.surfaceFor(id);
	}

	private Canvas2D* contextFor(NodeId id)
	{
		requireOpen();
		auto canvas = registry.openContext(id);
		if (canvas is null)
			throw new JsError(ErrorKind.resourceLimit, Span.init,
					"native canvas dimensions/allocation limit");
		return canvas;
	}

	void attributeChanged(NodeId id, string key)
	{
		if (isCanvas(id) && (asciiEqual(key, "width") || asciiEqual(key,
				"height")) && !registry.resetContext(id))
			throw new JsError(ErrorKind.resourceLimit, Span.init, "native canvas resize limit");
	}
	/// Immediate reset on writes to width/height, including same-value writes.
	private void resize(NativeContext c, NodeId id, string key, Value value)
	{
		double number = c.number(value);
		if (!isFinite(number))
			number = 0;
		number = fmod(trunc(number), 4294967296.0);
		if (number < 0)
			number += 4294967296.0;
		auto dimension = cast(uint) number;
		if (!document.setAttribute(id, key, dimension.to!string))
			throw new JsError(ErrorKind.resourceLimit, Span.init,
					"canvas dimension attribute limit");
		attributeChanged(id, key);
	}

	private uint dimension(NodeId id, string key, uint fallback)
	{
		auto raw = document.attribute(id, key).strip;
		if (!raw.length)
			return fallback;
		uint result;
		foreach (ch; raw) {
			if (ch < '0' || ch > '9' || result > (uint.max - (ch - '0')) / 10)
				return fallback;
			result = result * 10 + ch - '0';
		}
		return result;
	}

	private NodeId elementId(Value receiver)
	{
		requireOpen();
		if (receiver.kind == ValueKind.object)
			if (auto element = cast(JsCanvasElement) receiver.asObject)
				if (element.host is this)
					return element.node;
		throw new JsError(ErrorKind.type, Span.init, "incompatible local canvas element");
	}

	private Value getContext(NativeContext c, Value receiver, Value[] args)
	{
		const id = elementId(receiver);
		if (c.text(argument(args, 0)) != "2d"w)
			return Value.nullValue;
		contextFor(id);
		if (auto found = id in contexts)
			return Value.object(*found);
		c.allocate(Span.init, 128);
		auto context = new JsCanvasContext(this, id, receiver, contextPrototype);
		contexts[id] = context;
		return Value.object(context);
	}
	/// Adapter for the shared DOM facade: its WeakMap has already validated
	/// the element identity and supplied the actual local node ID.
	Value facadeContext(NodeId id, Value element, wstring operation)
	{
		requireOpen();
		if (!isCanvas(id) || element.kind != ValueKind.object)
			throw new JsError(ErrorKind.type, Span.init, "invalid local facade canvas");
		if (operation == "resize"w) {
			if (!registry.resetContext(id))
				throw new JsError(ErrorKind.resourceLimit, Span.init,
						"native canvas resize limit");
			return Value.undefinedValue;
		}
		if (operation != "get"w)
			throw new JsError(ErrorKind.type, Span.init, "unknown local canvas operation");
		contextFor(id);
		if (auto found = id in contexts) {
			if (!sameScriptObject((*found).canvas, element))
				throw new JsError(ErrorKind.type, Span.init, "canvas wrapper identity mismatch");
			return Value.object(*found);
		}
		vm.allocate(Span.init, 128);
		auto result = new JsCanvasContext(this, id, element, contextPrototype);
		retainScriptValue(vm, element);
		contexts[id] = result;
		return Value.object(result);
	}

	JsObject wrap(NodeId id)
	{
		requireOpen();
		if (!isCanvas(id) || canvasPrototype is null)
			throw new JsError(ErrorKind.type, Span.init, "canvas element not installed");
		return new JsCanvasElement(this, id, canvasPrototype);
	}

	private Value makeGradient(NativeContext c, bool delegate(ref CanvasGradient) create)
	{
		requireOpen();
		c.allocate(Span.init, 128);
		uint id;
		auto gradient = registry.allocateGradient(id);
		if (gradient is null)
			throw new JsError(ErrorKind.resourceLimit, Span.init, "canvas gradient limit");
		if (!create(*gradient)) {
			registry.discardLastGradient(id);
			throw new JsError(ErrorKind.range, Span.init,
					"invalid or unavailable canvas gradient");
		}
		auto wrapper = new JsCanvasGradient(this, id, gradientPrototype);
		gradients[id] = wrapper;
		return Value.object(wrapper);
	}

	private Value gradientValue(const(void)* identity)
	{
		requireOpen();
		if (auto wrapper = registry.gradientId(identity) in gradients)
			return Value.object(*wrapper);
		throw new JsError(ErrorKind.type, Span.init, "missing native canvas gradient");
	}

	private CanvasGradient* asGradient(Value value)
	{
		requireOpen();
		if (value.kind == ValueKind.object)
			if (auto gradient = cast(JsCanvasGradient) value.asObject) {
				if (gradient.host !is this)
					throw new JsError(ErrorKind.type, Span.init,
							"gradient from another canvas host");
				return gradient.nativeGradient;
			}
		return null;
	}

	void install(Interpreter interpreter, bool installElement = true)
	{
		requireOpen();
		if (vm !is null)
			throw new JsError(ErrorKind.type, Span.init, "canvas host already installed");
		vm = interpreter;
		canvasPrototype = new JsObject(vm.prototypeFor(ValueKind.object));
		contextPrototype = new JsObject(vm.prototypeFor(ValueKind.object));
		gradientPrototype = new JsObject(vm.prototypeFor(ValueKind.object));
		if (installElement)
			hostConstructor(vm, canvasPrototype, "HTMLCanvasElement");
		hostConstructor(vm, contextPrototype, "CanvasRenderingContext2D");
		hostConstructor(vm, gradientPrototype, "CanvasGradient");
		if (installElement) {
			hostMethod(vm, canvasPrototype, "getContext"w, 1, &getContext);
			hostAccessor(vm, canvasPrototype, "width"w, (NativeContext c, Value receiver,
					Value[] args) => Value.number(dimension(elementId(receiver),
					"width", 300)), (NativeContext c, Value receiver, Value[] args) {
				resize(c, elementId(receiver), "width", argument(args, 0));
				return Value.undefinedValue;
			});
			hostAccessor(vm, canvasPrototype, "height"w, (NativeContext c, Value receiver,
					Value[] args) => Value.number(dimension(elementId(receiver),
					"height", 150)), (NativeContext c, Value receiver, Value[] args) {
				resize(c, elementId(receiver), "height", argument(args, 0));
				return Value.undefinedValue;
			});
		}
		hostAccessor(vm, contextPrototype, "canvas"w, (NativeContext c,
				Value receiver, Value[] args) => canvasReceiver(receiver).canvas);
		hostMethod(vm, gradientPrototype, "addColorStop"w, 2, (NativeContext c,
				Value receiver, Value[] args) {
			requireCount(args, 2);
			auto gradient = asGradient(receiver);
			if (gradient is null)
				throw new JsError(ErrorKind.type, Span.init,
					"incompatible canvas gradient receiver");
			const offset = c.number(args[0]);
			auto color = utf8(c, args[1]);
			ubyte shade, alpha;
			if (color.length > 512 || !parseColor(color, shade, alpha))
				throw new JsError(ErrorKind.syntax, Span.init, "invalid canvas gradient color");
			if (!gradient.addColorStop(offset, shade, alpha))
				throw new JsError(ErrorKind.range, Span.init, "canvas gradient offset/stop limit");
			return Value.undefinedValue;
		});
		installCanvasMethods(vm, contextPrototype);
		installCanvasStyles(vm, contextPrototype);
	}
}
