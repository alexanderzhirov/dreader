/// Initial explicit local DOM embedding. Only the methods actually implemented
/// here are exposed. No browser, file access, timers or network capabilities.
module pbengine.jsbridge.domhost;

import pbengine.script : Interpreter, Value, ValueKind, JsObject, JsError, ErrorKind, Span;
import pbengine.dom : Document, NodeId, NodeKind, DomNamespace, DomLimits,
	DomFailure, namespaceUri, parseNamespace;
import pbengine.script : PropertyDescriptor;
import pbengine.jsbridge.canvas_host : LocalCanvasHost;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import pbengine.jsbridge.dom_query : selectNodes, textContent;
import pbengine.webdom.geometry : GeometryRect, GeometryKind;
import std.string : toUpper;
import std.array : split, join;
import std.conv : to;
import std.utf : UTFException;

private void requireArguments(Value[] args, size_t count)
{
	if (args.length != count)
		throw new JsError(ErrorKind.type, Span.init, "DOM method argument count");
}

private string localString(Value value)
{
	if (value.kind != ValueKind.text)
		throw new JsError(ErrorKind.type, Span.init, "DOM bridge requires a string");
	try {
		return value.asText.to!string;
	} catch (UTFException) {
		throw new JsError(ErrorKind.unsupported, Span.init,
				"unpaired UTF-16 surrogate at UTF-8 DOM boundary");
	}
}

private void requireName(string name)
{
	if (!name.length)
		throw new JsError(ErrorKind.type, Span.init, "empty element or attribute name");
	// The integration milestone supports ordinary HTML/SVG ASCII names only.
	foreach (i, c; name) {
		const letter = c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c == '_';
		if (!letter && !(i && (c >= '0' && c <= '9' || c == '-' || c == ':')))
			throw new JsError(ErrorKind.unsupported, Span.init, "unsupported DOM name");
	}
}

/// Owns a real native renderer Document and one stable JS wrapper per node.
/// Identity is checked by object reference, not by user-editable properties.
final class LocalDomHost {
	private Document document;
	private JsObject[NodeId] wrappers;
	private NodeId[JsObject] handles;
	private bool active;
	private Interpreter vm;
	alias Geometry = GeometryRect delegate(const Document, NodeId, GeometryKind);
	private Geometry geometry;
	private LocalCanvasHost canvas;

	void setGeometryProvider(Geometry provider)
	{
		geometry = provider;
	}

	/// Select real local drawing, optionally with caller-owned opened fonts.
	/// Enable before install; fonts must remain alive until close.
	void enableCanvas(Font* regular = null, Font* mono = null)
	{
		requireOpen();
		if (vm !is null || canvas !is null)
			throw new JsError(ErrorKind.type, Span.init,
					"canvas must be enabled before document install");
		canvas = new LocalCanvasHost(document, regular, mono);
	}

	GraySurface* canvasSurfaceFor(NodeId id)
	{
		requireOpen();
		return canvas is null ? null : canvas.surfaceFor(id);
	}

	this(DomLimits limits = DomLimits(4096, 8192, 1_048_576))
	{
		document = new Document;
		if (!document.initialize(limits))
			throw new JsError(ErrorKind.resourceLimit, Span.init, "cannot initialize local DOM");
		active = true;
	}

	void close()
	{
		active = false;
		if (canvas !is null)
			canvas.close();
		canvas = null;
		document = null;
		wrappers = null;
		handles = null;
		vm = null;
		geometry = null;
	}

	@property const(Document) tree() const
	{
		if (!active)
			throw new JsError(ErrorKind.type, Span.init, "local DOM closed");
		return document;
	}

	private void requireOpen() const
	{
		if (!active)
			throw new JsError(ErrorKind.type, Span.init, "local DOM closed");
	}

	private void ensure(bool success)
	{
		if (success)
			return;
		final switch (document.lastFailure) {
		case DomFailure.allocation:
		case DomFailure.nodeLimit:
		case DomFailure.attributeLimit:
		case DomFailure.stringLimit:
			throw new JsError(ErrorKind.resourceLimit, Span.init, "native DOM resource limit");
		case DomFailure.invalid:
		case DomFailure.none:
			throw new JsError(ErrorKind.type, Span.init, "native DOM operation failed");
		}
	}

	private NodeId handle(Value value)
	{
		requireOpen();
		if (value.kind == ValueKind.object) {
			if (auto id = value.asObject in handles)
				return *id;
		}
		throw new JsError(ErrorKind.type, Span.init, "expected node from this local document");
	}

	private Value create(NodeKind kind, DomNamespace ns, string name, string value = "")
	{
		requireOpen();
		if (kind == NodeKind.element)
			requireName(name);
		NodeId id;
		ensure(document.createNode(kind, ns, name, value, id));
		return wrap(id);
	}

	private Value hostFunction(Value delegate(Value[]) callback)
	{
		auto result = Value.nativeFunction(callback);
		// The actual method remains a D native callable; attaching the
		// prototype permits normal Function.call/apply on it.
		if (vm !is null) {
			auto intrinsic = vm.intrinsic("Function");
			if (intrinsic.kind == ValueKind.object)
				result.asObject.setPrototype(vm.get(intrinsic, "prototype"w).asObject);
		}
		return result;
	}

	private void accessor(JsObject object, wstring key, Value delegate() getter,
			void delegate(Value) setter = null)
	{
		auto getValue = hostFunction((Value[] args) {
			requireOpen();
			return getter();
		});
		auto setValue = setter is null ? Value.undefinedValue : hostFunction((Value[] args) {
			requireOpen();
			requireArguments(args, 1);
			setter(args[0]);
			return Value.undefinedValue;
		});
		object.defineOwn(key, PropertyDescriptor.access(getValue, setValue, true, true));
	}

	private string domString(Value value)
	{
		return localString(Value.text(vm.text(value)));
	}

	private Value nodeArray(NodeId[] ids)
	{
		Value[] values;
		foreach (id; ids)
			values ~= wrap(id);
		return vm.newArray(values);
	}

	private Value childArray(NodeId id, bool elementsOnly)
	{
		NodeId[] ids;
		for (NodeId child = document.node(id).firstChild; child; child = document.node(child)
				.nextSibling)
			if (!elementsOnly || document.node(child).kind == NodeKind.element)
				ids ~= child;
		return nodeArray(ids);
	}

	private Value rect(NodeId id, GeometryKind kind)
	{
		if (geometry is null)
			throw new JsError(ErrorKind.unsupported, Span.init,
					"local geometry provider not configured");
		auto data = geometry(document, id, kind);
		auto value = vm.newObject(vm.prototypeFor(ValueKind.object));
		value.asObject.setOwn("x"w, Value.number(data.x));
		value.asObject.setOwn("y"w, Value.number(data.y));
		value.asObject.setOwn("width"w, Value.number(data.width));
		value.asObject.setOwn("height"w, Value.number(data.height));
		value.asObject.setOwn("left"w, Value.number(data.x));
		value.asObject.setOwn("top"w, Value.number(data.y));
		value.asObject.setOwn("right"w, Value.number(data.x + data.width));
		value.asObject.setOwn("bottom"w, Value.number(data.y + data.height));
		return value;
	}

	private Value wrap(NodeId id)
	{
		requireOpen();
		if (!id)
			return Value.nullValue;
		if (auto object = id in wrappers)
			return Value.object(*object);
		auto node = document.node(id);
		if (node is null)
			throw new JsError(ErrorKind.type, Span.init, "invalid local node");
		auto object = canvas !is null && canvas.isCanvas(id)
			? canvas.wrap(id) : new JsObject(vm.prototypeFor(ValueKind.object));
		wrappers[id] = object;
		handles[object] = id;
		accessor(object, "parentNode"w, () => wrap(document.node(id).parent));
		accessor(object, "firstChild"w, () => wrap(document.node(id).firstChild));
		accessor(object, "lastChild"w, () => wrap(document.node(id).lastChild));
		accessor(object, "nextSibling"w, () => wrap(document.node(id).nextSibling));
		accessor(object, "previousSibling"w, () => wrap(document.node(id).previousSibling));
		accessor(object, "ownerDocument"w, () => wrap(document.node(id).ownerDocumentId));
		accessor(object, "childNodes"w, () => childArray(id, false));
		accessor(object, "textContent"w, () => Value.text(textContent(document,
				id).to!wstring), (Value value) {
			ensure(document.setTextContent(id, value.isNullish ? "" : domString(value)));
		});
		accessor(object, "nodeType"w, () {
			final switch (document.node(id).kind) {
			case NodeKind.element:
				return Value.number(1);
			case NodeKind.text:
				return Value.number(3);
			case NodeKind.comment:
				return Value.number(8);
			case NodeKind.document:
				return Value.number(9);
			case NodeKind.doctype:
				return Value.number(10);
			case NodeKind.fragment:
				return Value.number(11);
			}
		});
		accessor(object, "nodeName"w, () {
			auto n = document.node(id);
			if (n.kind == NodeKind.text)
				return Value.text("#text"w);
			if (n.kind == NodeKind.comment)
				return Value.text("#comment"w);
			if (n.kind == NodeKind.document)
				return Value.text("#document"w);
			if (n.kind == NodeKind.fragment)
				return Value.text("#document-fragment"w);
			auto name = document.name(id).idup;
			return Value.text((n.namespaceId == DomNamespace.html ? name.toUpper : name)
				.to!wstring);
		});
		if (node.kind == NodeKind.document || node.kind == NodeKind.element
				|| node.kind == NodeKind.fragment)
			object.setOwn("appendChild"w, hostFunction((Value[] args) {
					requireArguments(args, 1);
					auto child = handle(args[0]);
					ensure(document.appendChild(id, child));
					return args[0];
				}));
		if (node.kind == NodeKind.document || node.kind == NodeKind.element
				|| node.kind == NodeKind.fragment) {
			object.setOwn("insertBefore"w, hostFunction((Value[] args) {
					requireArguments(args, 2);
					auto child = handle(args[0]);
					ensure(document.insertBefore(id, child, args[1].isNullish ? 0 : handle(args[1])));
					return args[0];
				}));
			object.setOwn("removeChild"w, hostFunction((Value[] args) {
					requireArguments(args, 1);
					auto child = handle(args[0]);
					if (document.node(child).parent != id)
						throw new JsError(ErrorKind.type, Span.init, "not a child of this node");
					ensure(document.removeNode(child));
					return args[0];
				}));
			object.setOwn("querySelector"w, hostFunction((Value[] args) {
					requireOpen();
					requireArguments(args, 1);
					auto ids = selectNodes(document, id, domString(args[0]), false);
					return wrap(ids.length ? ids[0] : 0);
				}));
			object.setOwn("querySelectorAll"w, hostFunction((Value[] args) {
					requireOpen();
					requireArguments(args, 1);
					return nodeArray(selectNodes(document, id, domString(args[0])));
				}));
			accessor(object, "children"w, () => childArray(id, true));
		}
		if (node.kind == NodeKind.element) {
			accessor(object, "tagName"w, () => Value.text((document.node(id)
					.namespaceId == DomNamespace.html ? document.name(id)
					.idup.toUpper : document.name(id).idup).to!wstring));
			accessor(object, "namespaceURI"w,
					() => Value.text(namespaceUri(document.node(id).namespaceId).to!wstring));
			accessor(object, "id"w, () => Value.text(document.attribute(id,
					"id").to!wstring), (Value value) {
				ensure(document.setAttribute(id, "id", domString(value)));
			});
			object.setOwn("remove"w, hostFunction((Value[] args) {
					requireOpen();
					ensure(document.removeNode(id));
					return Value.undefinedValue;
				}));
			object.setOwn("hasAttribute"w, hostFunction((Value[] args) {
					requireOpen();
					requireArguments(args, 1);
					const(char)[] value;
					return Value.boolean(document.getAttribute(id, domString(args[0]), value));
				}));
			object.setOwn("removeAttribute"w, hostFunction((Value[] args) {
					requireOpen();
					requireArguments(args, 1);
					auto name = domString(args[0]);
					ensure(document.removeAttribute(id, name));
					if (canvas !is null)
						canvas.attributeChanged(id, name);
					return Value.undefinedValue;
				}));
			object.setOwn("matches"w, hostFunction((Value[] args) {
					requireOpen();
					requireArguments(args, 1);
					return Value.boolean(selectNodes(document, id,
					domString(args[0]), false, true).length != 0);
				}));
			object.setOwn("getBBox"w, hostFunction((Value[] args) {
					requireOpen();
					return rect(id, GeometryKind.bounds);
				}));
			object.setOwn("getBoundingClientRect"w, hostFunction((Value[] args) {
					requireOpen();
					return rect(id, GeometryKind.clientRect);
				}));
			object.setOwn("setAttribute"w, hostFunction((Value[] args) {
					requireOpen();
					requireArguments(args, 2);
					const name = domString(args[0]);
					requireName(name);
					ensure(document.setAttribute(id, name, domString(args[1])));
					if (canvas !is null)
						canvas.attributeChanged(id, name);
					return Value.undefinedValue;
				}));
			object.setOwn("getAttribute"w, hostFunction((Value[] args) {
					requireOpen();
					requireArguments(args, 1);
					const(char)[] value;
					if (!document.getAttribute(id, domString(args[0]), value))
						return Value.nullValue;
					return Value.text(value.to!wstring);
				}));
		}
		if (node.kind == NodeKind.document) {
			accessor(object, "documentElement"w, () {
				for (NodeId child = document.node(id).firstChild; child; child = document.node(child)
					.nextSibling)
					if (document.node(child).kind == NodeKind.element)
						return wrap(child);
				return Value.nullValue;
			});
			accessor(object, "body"w, () => wrap(document.firstElementByTag("body")));
			accessor(object, "head"w, () => wrap(document.firstElementByTag("head")));
			object.setOwn("createDocumentFragment"w, hostFunction((Value[] args) {
					requireOpen();
					return create(NodeKind.fragment, DomNamespace.none, "");
				}));
			object.setOwn("createComment"w, hostFunction((Value[] args) {
					requireArguments(args, 1);
					return create(NodeKind.comment, DomNamespace.none, "", domString(args[0]));
				}));
			object.setOwn("createElement"w, hostFunction((Value[] args) {
					requireArguments(args, 1);
					return create(NodeKind.element, DomNamespace.html, domString(args[0]));
				}));
			object.setOwn("createElementNS"w, hostFunction((Value[] args) {
					requireArguments(args, 2);
					const ns = domString(args[0]);
					DomNamespace kind;
					if (!parseNamespace(ns, kind))
						throw new JsError(ErrorKind.unsupported, Span.init,
						"unsupported DOM namespace");
					return create(NodeKind.element, kind, domString(args[1]));
				}));
			object.setOwn("createTextNode"w, hostFunction((Value[] args) {
					requireArguments(args, 1);
					return create(NodeKind.text, DomNamespace.none, "", domString(args[0]));
				}));
			object.setOwn("getElementById"w, hostFunction((Value[] args) {
					requireOpen();
					requireArguments(args, 1);
					return wrap(document.findById(domString(args[0])));
				}));
		}
		return Value.object(object);
	}

	void install(Interpreter vm)
	{
		requireOpen();
		this.vm = vm;
		if (canvas !is null)
			canvas.install(vm);
		vm.bind("document", wrap(document.root));
	}
}
