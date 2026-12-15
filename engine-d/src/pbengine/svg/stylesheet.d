// Collect local inline SVG stylesheet text without executing or resolving URLs.
module pbengine.svg.stylesheet;
import pbengine.dom : Document, NodeId, NodeKind, asciiEqual;
import pbengine.css;
import pbengine.svg.model;
import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcpy;

package NodeId enclosingSvg(const Document doc, NodeId id) nothrow
{
	auto n = doc.node(id);
	while (n !is null) {
		if (n.kind == NodeKind.element && asciiEqual(doc.name(id), "svg"))
			return id;
		id = n.parent;
		n = doc.node(id);
	}
	return 0;
}

package bool svgStyles(const Document doc, NodeId svg, ref StyleSheet result, ref SvgResult report) nothrow
{
	if (!svg)
		return true; // disconnected geometry query
	char* bytes;
	size_t size;
	// A subtree terminates when traversal would leave its root.
	auto root = doc.node(svg);
	NodeId stop = svg;
	while (stop && !doc.node(stop).nextSibling)
		stop = doc.node(stop).parent;
	if (stop)
		stop = doc.node(stop).nextSibling;
	scope (exit)
		free(bytes);
	for (int pass = 0; pass < 2; ++pass) {
		size_t used;
		for (auto at = svg; at && at != stop; at = doc.nextInTree(at)) {
			auto n = doc.node(at);
			if (n.kind != NodeKind.element || !asciiEqual(doc.name(at), "style"))
				continue;
			for (NodeId child = n.firstChild; child; child = doc.node(child).nextSibling) {
				if (doc.node(child).kind != NodeKind.text)
					continue;
				auto t = doc.text(child);
				if (t.length >= 1024 * 1024 - used) {
					report.error = SvgError.limit;
					report.errorNode = at;
					return false;
				}
				if (pass) {
					memcpy(bytes + used, t.ptr, t.length);
					bytes[used + t.length] = '\n';
				}
				used += t.length + 1;
			}
		}
		if (!pass) {
			if (!used)
				return true;
			size = used;
			bytes = cast(char*) malloc(size);
			if (bytes is null) {
				report.error = SvgError.allocation;
				return false;
			}
		}
	}
	LocalCssReport skipped;
	if (!parseLocalStylesheet(bytes[0 .. size], result, report.css, skipped)) {
		report.error = SvgError.css;
		report.errorNode = svg;
		return false;
	}
	// Animation keyframes change nothing in a static picture.
	report.skippedCssRules = skipped.unsupportedRules + skipped.invalidRules
		+ skipped.atRules - skipped.animationRules;
	return true;
}
