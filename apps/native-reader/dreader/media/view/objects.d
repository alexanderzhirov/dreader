/// Geometry of actual visible Markdown objects. Bounded, allocation-free
/// recording on the foreground layout pass; IDs never escape the session.
module dreader.media.view.objects;
import pbengine.dom : Document, NodeId, asciiEqual;
import pbengine.layout : LayoutObjectBox;
import dreader.diagrams.source : isMermaidBlock;
import dreader.media.source : mediaKind;
import reader.native_media : MediaKind;

enum ViewObjectKind : ubyte {
	none,
	diagram,
	code,
	table,
	image,
	chart,
	math,
	drawio
}

struct ViewObject {
	NodeId node;
	ViewObjectKind kind;
	LayoutObjectBox box;
	size_t section = size_t.max; // qualified identity for a continuous viewport
}

ViewObjectKind objectKind(const Document doc, NodeId id) nothrow @nogc
{
	const name = doc.name(id);
	if (asciiEqual(name, "img"))
		return ViewObjectKind.image;
	if (asciiEqual(name, "table"))
		return ViewObjectKind.table;
	if (isMermaidBlock(doc, id))
		return ViewObjectKind.diagram;
	MediaKind kind;
	if (mediaKind(doc, id, kind)) {
		final switch (kind) {
		case MediaKind.chart:
			return ViewObjectKind.chart;
		case MediaKind.math:
		case MediaKind.inlineMath:
			return ViewObjectKind.math;
		case MediaKind.highlight:
			return ViewObjectKind.code;
		case MediaKind.drawio:
			return ViewObjectKind.drawio;
		}
	}
	return asciiEqual(name, "pre") ? ViewObjectKind.code : ViewObjectKind.none;
}

struct VisibleObjects {
	private ViewObject[128] storage;
	private size_t count;
	void clear() nothrow @nogc
	{
		count = 0;
	}

	void observe(const Document doc, NodeId id, const ref LayoutObjectBox box) nothrow @nogc
	{
		const kind = objectKind(doc, id);
		if (kind == ViewObjectKind.none || count == storage.length || !box.visibleHeight)
			return;
		storage[count++] = ViewObject(id, kind, box);
	}

	@property const(ViewObject)[] items() const nothrow @nogc
	{
		return storage[0 .. count];
	}

	ViewObject hit(int x, int y) const nothrow @nogc
	{
		// Tables and ancestor blocks may overlap descendants. Prefer the
		// smallest actual visible object, not an unrelated parent block.
		ViewObject best;
		ulong area = ulong.max;
		foreach (ref const item; items) {
			const ref b = item.box;
			if (x < b.x || cast(long) x >= cast(long) b.x + b.width || y < 0
					|| cast(uint) y < b.visibleTop
					|| cast(ulong) y >= cast(ulong) b.visibleTop + b.visibleHeight)
				continue;
			const a = cast(ulong) b.width * b.visibleHeight;
			if (a < area) {
				best = item;
				area = a;
			}
		}
		return best;
	}
}
