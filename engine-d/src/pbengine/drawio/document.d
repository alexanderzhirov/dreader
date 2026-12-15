/// Owns outer mxfile XML; compressed pages decoded on demand, not at open.
module pbengine.drawio.document;
import pbengine.dom : DocumentView, Document, NodeId, NodeKind, byteEqual;
import pbengine.drawio.xml : parseXml, XmlDiagnostic, XmlError;
import pbengine.drawio.buffer : Bytes, trim;
import pbengine.drawio.compressed : decodeCompressedPage;

enum DrawioError : ubyte {
	none,
	xml,
	compression,
	structure,
	limit,
	allocation,
	unsupported,
	geometry,
	paint
}

enum maxDrawioPages = 256;

package struct DiagramPage {
	private Document decoded;
	DocumentView doc;
	NodeId model;
	@disable this(this);
}

struct DrawioDocument {
	private Document outer;
	private NodeId[maxDrawioPages] pages;
	private uint count;
	DrawioError error;
	size_t xmlOffset;
	@disable this(this);
	~this() nothrow
	{
		close();
	}

nothrow:
	void close()
	{
		outer = null;
		count = 0;
		error = DrawioError.none;
		xmlOffset = 0;
	}

	private bool fail(DrawioError problem)
	{
		error = problem;
		return false;
	}

	@property uint pageCount() const
	{
		return count;
	}

	const(char)[] pageName(uint index) const
	{
		return index < count ? outer.attribute(pages[index], "name") : null;
	}

	bool open(const(char)[] source)
	{
		close();
		XmlDiagnostic diagnostic;
		if (!parseXml(source, outer, diagnostic)) {
			xmlOffset = diagnostic.offset;
			return fail(DrawioError.xml);
		}
		const root = outer.node(outer.root).firstChild;
		if (outer.name(root) == "mxGraphModel" || outer.name(root) == "diagram") {
			pages[0] = root;
			count = 1;
			return true;
		}
		if (outer.name(root) != "mxfile")
			return fail(DrawioError.structure);
		for (NodeId id = outer.node(root).firstChild; id; id = outer.node(id).nextSibling) {
			if (outer.node(id).kind == NodeKind.text) {
				if (trim(outer.text(id)).length)
					return fail(DrawioError.structure);
				continue;
			}
			if (outer.name(id) != "diagram")
				continue; // mxfile metadata
			if (count == pages.length)
				return fail(DrawioError.limit);
			pages[count++] = id;
		}
		return count != 0 || fail(DrawioError.structure);
	}

	package bool page(uint index, ref DiagramPage output)
	{
		error = DrawioError.none;
		if (index >= count)
			return fail(DrawioError.structure);
		const id = pages[index];
		if (outer.name(id) == "mxGraphModel") {
			output.doc = outer;
			output.model = id;
			return true;
		}
		NodeId model;
		Bytes compressed;
		for (NodeId child = outer.node(id).firstChild; child; child = outer.node(child).nextSibling) {
			if (outer.node(child).kind == NodeKind.text) {
				if (!compressed.append(outer.text(child)))
					return fail(DrawioError.limit);
			} else if (outer.name(child) == "mxGraphModel" && !model)
				model = child;
			else
				return fail(DrawioError.structure);
		}
		if (model) {
			if (trim(compressed.text).length)
				return fail(DrawioError.structure);
			output.doc = outer;
			output.model = model;
			return true;
		}
		Bytes xml;
		if (!decodeCompressedPage(compressed.text, xml))
			return fail(DrawioError.compression);
		XmlDiagnostic diagnostic;
		if (!parseXml(xml.text, output.decoded, diagnostic)) {
			xmlOffset = diagnostic.offset;
			return fail(DrawioError.xml);
		}
		const decodedRoot = output.decoded.node(output.decoded.root).firstChild;
		if (output.decoded.name(decodedRoot) != "mxGraphModel")
			return fail(DrawioError.structure);
		output.doc = output.decoded;
		output.model = decodedRoot;
		return true;
	}
}
