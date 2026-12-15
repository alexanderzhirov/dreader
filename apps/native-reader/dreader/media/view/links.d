/// Borrowed native link hit regions for one published viewport. Keep one
/// rectangle per wrapped run, so no invisible boxes cover adjacent text.
module dreader.media.view.links;
import pbengine.dom : Document, NodeId, asciiEqual;
import pbengine.layout : LayoutObjectBox;

struct ViewLink {
	NodeId node;
	LayoutObjectBox box;
	const(char)[] href;
	size_t section = size_t.max;
	/// A `details` summary label: a tap opens or closes its block.
	bool toggle;
}

ViewLink hitLink(scope const(ViewLink)[] items, int x, int y) nothrow @nogc
{
	foreach (ref const item; items) {
		const ref b = item.box;
		if (x >= b.x && cast(long) x < cast(long) b.x + b.width && y >= 0
				&& cast(uint) y >= b.visibleTop
				&& cast(ulong) y < cast(ulong) b.visibleTop + b.visibleHeight)
			return item;
	}
	return ViewLink.init;
}

struct VisibleLinks {
	private ViewLink[512] storage;
	private size_t count;
	void clear() nothrow @nogc
	{
		// Discard references to the former immutable DOM's source strings.
		storage[0 .. count] = ViewLink.init;
		count = 0;
	}

	void observe(const Document doc, NodeId id, const ref LayoutObjectBox box) nothrow @nogc
	{
		if (count == storage.length || !box.visibleHeight)
			return;
		const toggle = asciiEqual(doc.name(id), "summary");
		const href = toggle ? null : doc.attribute(id, "href");
		// The Markdown serializer intentionally removes unsafe hrefs.
		// Observe their label too, so tapping an inert link cannot page.
		storage[count++] = ViewLink(id, box, href, size_t.max, toggle);
	}

	@property const(ViewLink)[] items() const nothrow @nogc
	{
		return storage[0 .. count];
	}
}
