/// Local fixed reading viewport and genuine SVG transform composition.
module pbengine.webgeometry.viewport;

import pbengine.dom : Document, NodeId, DomNamespace, asciiEqual;
import pbengine.svg : SvgViewport, svgNodeTransform, svgViewportTransform;
import pbengine.vector : Matrix;
import core.stdc.stdlib : strtod;
import core.stdc.string : memcpy;
import core.stdc.math : isfinite;

private bool lengthValue(const(char)[] text, double percentBase, double fallback, out double value) @nogc nothrow
{
	value = fallback;
	if (!text.length)
		return true;
	if (text.length >= 64)
		return false;
	char[64] buffer = 0;
	memcpy(buffer.ptr, text.ptr, text.length);
	char* end;
	auto number = strtod(buffer.ptr, &end);
	if (end == buffer.ptr || !isfinite(number) || number < 0 || number > 16_000_000)
		return false;
	if (*end == '%') {
		++end;
		number = number * percentBase / 100;
	} else if (end[0] == 'p' && end[1] == 'x')
		end += 2;
	while (*end == ' ' || *end == '\t')
		++end;
	if (*end)
		return false;
	value = number;
	return true;
}

bool elementViewport(const Document doc, NodeId node, SvgViewport containing, out SvgViewport own) @nogc nothrow
{
	return lengthValue(doc.attribute(node, "x"), containing.width, 0, own.x) && lengthValue(doc.attribute(node,
			"y"), containing.height, 0, own.y) && lengthValue(doc.attribute(node, "width"),
			containing.width, 300, own.width) && lengthValue(doc.attribute(node,
			"height"), containing.height, 150, own.height);
}

bool treeTransform(const Document doc, NodeId node, SvgViewport viewport, out Matrix matrix) @nogc nothrow
{
	NodeId[256] chain;
	size_t depth;
	for (auto id = node; id; id = doc.node(id).parent) {
		auto entry = doc.node(id);
		if (entry is null)
			return false;
		if (entry.namespaceId != DomNamespace.svg)
			break;
		if (depth == chain.length)
			return false;
		chain[depth++] = id;
	}
	if (!depth)
		return false;
	matrix = Matrix.init;
	while (depth) {
		const id = chain[--depth];
		Matrix local;
		if (!svgNodeTransform(doc, id, local))
			return false;
		matrix = matrix.multiply(local);
		if (asciiEqual(doc.name(id), "svg")) {
			SvgViewport own;
			Matrix view;
			if (!elementViewport(doc, id, viewport, own)
					|| !svgViewportTransform(doc, id, own, view))
				return false;
			matrix = matrix.multiply(view);
			viewport = own;
		}
	}
	return matrix.valid;
}
