/// A bounded read-only mxGraph model: cell ids, parents, vertices and edges.
module pbengine.drawio.graph;
import pbengine.dom : DocumentView, Document, NodeId, NodeKind, byteEqual;
import pbengine.drawio.document : DrawioError;
import pbengine.drawio.style : CellStyle, parseStyle, number;
import pbengine.vector : Point, bounded;
import core.stdc.stdlib : calloc, free;
import std.algorithm.comparison : min, max;

package enum maxCells = 4096, maxEdgePoints = 128;
package struct Rect {
	double x = 0, y = 0, w = 0, h = 0;
	@property Point center() const pure nothrow @nogc
	{
		return Point(x + w / 2, y + h / 2);
	}

	@property bool valid() const pure nothrow @nogc
	{
		return bounded(x) && bounded(y) && w > 0 && h > 0 && bounded(w)
			&& bounded(h) && bounded(x + w) && bounded(y + h);
	}
}

package struct Cell {
	NodeId node, geometry;
	const(char)[] id, parent, source, target, label;
	CellStyle style;
	Rect box;
	int parentIndex = -1;
	bool vertex, edge, relative, hidden;
	ubyte visited;
}

package struct Bounds {
	double left = 0, top = 0, right = 0, bottom = 0;
	bool set;
	void include(Point p) pure nothrow @nogc
	{
		if (!set) {
			left = right = p.x;
			top = bottom = p.y;
			set = true;
			return;
		}
		left = min(left, p.x);
		right = max(right, p.x);
		top = min(top, p.y);
		bottom = max(bottom, p.y);
	}

	void include(Rect r) pure nothrow @nogc
	{
		include(Point(r.x, r.y));
		include(Point(r.x + r.w, r.y + r.h));
	}
}

package struct Graph {
	DocumentView doc;
	private Cell* storage;
	private int* indexTable;
	private size_t count, capacity, tableSize;
	@disable this(this);
	~this() nothrow @nogc
	{
		close();
	}

nothrow @nogc:
	void close()
	{
		free(storage);
		free(indexTable);
		storage = null;
		indexTable = null;
		count = capacity = tableSize = 0;
		doc = null;
	}

	Cell[] cells()
	{
		return storage[0 .. count];
	}

	private uint hash(const(char)[] text) const
	{
		uint h = 2166136261u;
		foreach (c; text) {
			h ^= cast(ubyte) c;
			h *= 16777619u;
		}
		return h;
	}

	int find(const(char)[] key) const
	{
		if (!key.length || !tableSize)
			return -1;
		auto slot = cast(size_t) hash(key) & (tableSize - 1);
		for (size_t i = 0; i < tableSize; ++i) {
			const value = indexTable[slot];
			if (!value)
				return -1;
			if (byteEqual(storage[value - 1].id, key))
				return value - 1;
			slot = (slot + 1) & (tableSize - 1);
		}
		return -1;
	}

	private bool insert(uint index)
	{
		auto key = storage[index].id;
		if (!key.length || key.length > 256 || find(key) >= 0)
			return false;
		auto slot = cast(size_t) hash(key) & (tableSize - 1);
		while (indexTable[slot])
			slot = (slot + 1) & (tableSize - 1);
		indexTable[slot] = cast(int) index + 1;
		return true;
	}

	private bool place(size_t i, uint depth = 0)
	{
		auto c = &storage[i];
		if (c.visited == 2)
			return true;
		if (c.visited == 1 || depth > 64)
			return false;
		c.visited = 1;
		if (c.parent.length) {
			const p = find(c.parent);
			if (p < 0 || !place(cast(size_t) p, depth + 1))
				return false;
			c.parentIndex = p;
			auto parent = &storage[p];
			c.hidden |= parent.hidden;
			if (parent.vertex) {
				if (c.vertex && c.relative) {
					c.box.x *= parent.box.w;
					c.box.y *= parent.box.h;
				}
				c.box.x += parent.box.x;
				c.box.y += parent.box.y;
			}
		}
		if (c.vertex && !c.box.valid)
			return false;
		c.visited = 2;
		return true;
	}

	bool open(const Document tree, NodeId model, out DrawioError error)
	{
		close();
		doc = tree;
		NodeId root;
		for (NodeId id = doc.node(model).firstChild; id; id = doc.node(id).nextSibling)
			if (doc.name(id) == "root") {
				if (root) {
					error = DrawioError.structure;
					return false;
				}
				root = id;
			}
		if (!root) {
			error = DrawioError.structure;
			return false;
		}
		for (NodeId id = doc.node(root).firstChild; id; id = doc.node(id).nextSibling)
			if (doc.node(id).kind == NodeKind.element)
				++capacity;
		if (!capacity || capacity > maxCells) {
			error = DrawioError.limit;
			return false;
		}
		storage = cast(Cell*) calloc(capacity, Cell.sizeof);
		tableSize = 8;
		while (tableSize < capacity * 2)
			tableSize *= 2;
		indexTable = cast(int*) calloc(tableSize, int.sizeof);
		if (storage is null || indexTable is null) {
			error = DrawioError.allocation;
			return false;
		}
		for (NodeId entry = doc.node(root).firstChild; entry; entry = doc.node(entry).nextSibling) {
			if (doc.node(entry).kind != NodeKind.element)
				continue;
			NodeId id = entry, wrapper;
			if (doc.name(id) != "mxCell") {
				if (doc.name(id) != "object" && doc.name(id) != "UserObject") {
					error = DrawioError.unsupported;
					return false;
				}
				wrapper = id;
				id = 0;
				for (NodeId ch = doc.node(wrapper).firstChild; ch; ch = doc.node(ch).nextSibling)
					if (doc.name(ch) == "mxCell") {
						if (id) {
							error = DrawioError.structure;
							return false;
						}
						id = ch;
					}
				if (!id) {
					error = DrawioError.structure;
					return false;
				}
			}
			auto c = &storage[count];
			*c = Cell.init;
			c.node = id;
			c.id = doc.attribute(id, "id");
			if (!c.id.length && wrapper)
				c.id = doc.attribute(wrapper, "id");
			c.parent = doc.attribute(id, "parent");
			c.source = doc.attribute(id, "source");
			c.target = doc.attribute(id, "target");
			c.label = wrapper ? doc.attribute(wrapper, "label") : doc.attribute(id, "value");
			if (c.label.length > 16 * 1024) {
				error = DrawioError.limit;
				return false;
			}
			c.vertex = doc.attribute(id, "vertex") == "1";
			c.edge = doc.attribute(id, "edge") == "1";
			c.hidden = doc.attribute(id, "visible") == "0";
			c.style = parseStyle(doc.attribute(id, "style"));
			if (c.vertex && c.edge) {
				error = DrawioError.structure;
				return false;
			}
			for (NodeId ch = doc.node(id).firstChild; ch; ch = doc.node(ch).nextSibling)
				if (doc.name(ch) == "mxGeometry") {
					if (c.geometry) {
						error = DrawioError.structure;
						return false;
					}
					c.geometry = ch;
				}
			if (c.vertex || c.edge) {
				if (!c.geometry) {
					error = DrawioError.geometry;
					return false;
				}
				const g = c.geometry;
				if (!attrNumber(doc, g, "x", 0, c.box.x) || !attrNumber(doc, g,
						"y", 0, c.box.y) || !attrNumber(doc, g, "width", 0,
						c.box.w) || !attrNumber(doc, g, "height", 0, c.box.h)) {
					error = DrawioError.geometry;
					return false;
				}
				c.relative = doc.attribute(g, "relative") == "1";
			}
			if (!insert(cast(uint) count)) {
				error = DrawioError.structure;
				return false;
			}
			++count;
		}
		foreach (i; 0 .. count)
			if (!place(i)) {
				error = DrawioError.geometry;
				return false;
			}
		return true;
	}
}

package bool attrNumber(const Document doc, NodeId id, const(char)[] attr,
		double def, out double value) nothrow @nogc
{
	const s = doc.attribute(id, attr);
	if (!s.length) {
		value = def;
		return true;
	}
	return number(s, value);
}
