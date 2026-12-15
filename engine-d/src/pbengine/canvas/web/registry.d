// Actual canvas pixels and contexts keyed by stable D-owned HTML DOM IDs.
module pbengine.canvas.web.registry;

import pbengine.canvas : Canvas2D, CanvasGradient;
import pbengine.dom : Document, NodeId, NodeKind, DomNamespace, asciiEqual;
import pbengine.font : Font;
import pbengine.surface : GraySurface, maxSurfaceDimension;
import core.stdc.stdlib : calloc, free;

private enum size_t maxCanvases = 32, maxCanvasPixels = 32 * 1024 * 1024, maxGradients = 512;
package struct Entry {
	NodeId id;
	GraySurface surface;
	Canvas2D context;
}

private bool whitespace(char c) pure nothrow @nogc @safe
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f';
}

private bool dimension(const Document doc, NodeId id, const(char)[] name,
		uint fallback, out uint value) nothrow @nogc
{
	auto raw = doc.attribute(id, name);
	while (raw.length && whitespace(raw[0]))
		raw = raw[1 .. $];
	while (raw.length && whitespace(raw[$ - 1]))
		raw = raw[0 .. $ - 1];
	if (!raw.length) {
		value = fallback;
		return true;
	}
	foreach (c; raw) {
		if (c < '0' || c > '9') {
			value = fallback;
			return true;
		}
		const digit = cast(uint)(c - '0');
		if (value > (uint.max - digit) / 10) {
			value = fallback;
			return true;
		}
		value = value * 10 + digit;
	}
	// Zero-dimension backing surfaces aren't representable by GraySurface;
	// return an explicit unsupported-limit error rather than fake 1x1 pixels.
	return value > 0 && value <= maxSurfaceDimension;
}

struct CanvasRegistry {
	private Document document;
	private Font* regular;
	private Font* mono;
	private Entry*[maxCanvases] entries;
	private size_t used, pixelBytes;
	private CanvasGradient*[maxGradients] gradients;
	private size_t gradientCount;
	package char[4096] reply;

	@disable this(this);
	~this() nothrow @nogc
	{
		dispose();
	}

nothrow @nogc:
	@property size_t count() const
	{
		return used;
	}

	@property size_t allocatedPixels() const
	{
		return pixelBytes;
	}

	void dispose()
	{
		foreach (ref e; entries[0 .. used]) {
			e.context.dispose();
			e.surface.dispose();
			free(e);
			e = null;
		}
		foreach (ref g; gradients[0 .. gradientCount]) {
			g.clear();
			free(g);
			g = null;
		}
		gradientCount = 0;
		used = pixelBytes = 0;
		document = null;
		regular = mono = null;
	}

	bool initialize(Document doc, Font* regularFont, Font* monoFont)
	{
		dispose();
		if (doc is null || !doc.root)
			return false;
		document = doc;
		regular = regularFont;
		mono = monoFont;
		return true;
	}

	bool canvasNode(NodeId id) const
	{
		if (document is null)
			return false;
		auto n = document.node(id);
		return n !is null && n.kind == NodeKind.element
			&& n.namespaceId == DomNamespace.html && asciiEqual(document.name(id), "canvas");
	}

	private Entry* find(NodeId id)
	{
		foreach (e; entries[0 .. used])
			if (e.id == id)
				return e;
		return null;
	}
	// Borrowed pixels; querying a canvas that hasn't produced a context
	// returns null. The calling document/registry/VM must share a lifetime.
	GraySurface* surfaceFor(NodeId id)
	{
		auto e = find(id);
		return e is null || !e.surface.valid ? null : &e.surface;
	}

	Canvas2D* contextFor(NodeId id)
	{
		auto e = find(id);
		return e is null || !e.surface.valid ? null : &e.context;
	}
	// Gradients are canvas-neutral within the attached document. Registry
	// bounds objects independently of the JS heap and owns their handles.
	CanvasGradient* allocateGradient(out uint id)
	{
		if (gradientCount == gradients.length)
			return null;
		auto g = cast(CanvasGradient*) calloc(1, CanvasGradient.sizeof);
		if (g is null)
			return null;
		gradients[gradientCount++] = g;
		id = cast(uint) gradientCount;
		return g;
	}

	void discardLastGradient(uint id)
	{
		if (id && id == gradientCount) {
			auto g = gradients[--gradientCount];
			g.clear();
			free(g);
			gradients[gradientCount] = null;
		}
	}

	CanvasGradient* gradientAt(uint id)
	{
		return id && id <= gradientCount ? gradients[id - 1] : null;
	}

	uint gradientId(const(void)* identity) const
	{
		if (identity is null)
			return 0;
		foreach (i, g; gradients[0 .. gradientCount])
			if (g.identity is identity)
				return cast(uint) i + 1;
		return 0;
	}

	bool clipBudget(size_t requested) const
	{
		size_t current = 0;
		foreach (e; entries[0 .. used])
			current += e.context.allocatedClipBytes;
		return current <= 32 * 1024 * 1024 && requested <= 32 * 1024 * 1024 - current;
	}
	/// Native local embedding: create or refresh the actual context when
	/// dimensions change. The borrowed result is stable until dispose/reset.
	Canvas2D* openContext(NodeId id)
	{
		Entry* entry;
		return access(id, false, true, entry) && entry !is null ? &entry.context : null;
	}
	/// Width/height attribute changes reset all state and pixels.
	/// An element without a context has no backing bitmap to reset.
	bool resetContext(NodeId id)
	{
		Entry* entry;
		if (access(id, true, false, entry))
			return true;
		// A failed dimension update must not leave old pixels observable
		// under the new node dimensions.
		if (entry !is null && entry.surface.valid) {
			pixelBytes -= entry.surface.pixels.length;
			entry.context.dispose();
			entry.surface.dispose();
		}
		return false;
	}

	package bool access(NodeId id, bool reset, bool create, out Entry* entry)
	{
		if (!canvasNode(id))
			return false;
		entry = find(id);
		if (!create && entry is null)
			return true; // resize uninitialized node
		uint w, h;
		if (!dimension(document, id, "width", 300, w) || !dimension(document,
				id, "height", 150, h))
			return false;
		if (entry !is null && entry.surface.valid && !reset
				&& entry.surface.width == w && entry.surface.height == h)
			return true;
		const old = entry is null ? 0 : cast(size_t) entry.surface.width * entry.surface.height;
		const requested = cast(size_t) w * h;
		if (requested > maxCanvasPixels - (pixelBytes - old))
			return false;
		if (entry is null) {
			if (used == entries.length)
				return false;
			entry = cast(Entry*) calloc(1, Entry.sizeof);
			if (entry is null)
				return false;
			entry.id = id;
			entries[used++] = entry;
		}
		entry.context.dispose();
		entry.surface.dispose();
		pixelBytes -= old;
		if (!entry.surface.create(w, h) || !entry.context.initialize(entry.surface, regular, mono))
			return false;
		pixelBytes += requested;
		return true;
	}
}
