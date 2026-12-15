/// DOM queries use the actual native CSS selector parser and matcher.
module pbengine.jsbridge.dom_query;

import pbengine.dom : Document, NodeId, NodeKind;
import pbengine.css : StyleSheet, CssDiagnostic, MatchStatus, parseStylesheet, matchSelector;
import pbengine.script : JsError, ErrorKind, Span;

package NodeId nextWithin(const Document doc, NodeId current, NodeId root)
{
	auto node = doc.node(current);
	if (node is null)
		return 0;
	if (node.firstChild)
		return node.firstChild;
	while (current && current != root) {
		node = doc.node(current);
		if (node is null)
			return 0;
		if (node.nextSibling)
			return node.nextSibling;
		current = node.parent;
	}
	return 0;
}

package NodeId[] selectNodes(const Document doc, NodeId root, string selector,
		bool all = true, bool testSelf = false)
{
	if (!selector.length || selector.length > 8192 || doc.node(root) is null)
		throw new JsError(ErrorKind.syntax, Span.init, "invalid local CSS selector");
	StyleSheet style;
	scope (exit)
		style = null;
	CssDiagnostic issue;
	if (!parseStylesheet(selector ~ "{}", style, issue)
			|| style.rules.length != 1 || !style.selectors.length)
		throw new JsError(ErrorKind.syntax, Span.init,
				"unsupported or invalid local CSS selector");
	NodeId[] result;
	auto current = testSelf ? root : doc.node(root).firstChild;
	size_t visits;
	while (current) {
		if (++visits > 65_536)
			throw new JsError(ErrorKind.resourceLimit, Span.init, "selector visit limit");
		if (doc.node(current).kind == NodeKind.element) {
			foreach (index; 0 .. style.selectors.length) {
				auto status = matchSelector(doc, current, style, index);
				if (status == MatchStatus.noMatch)
					continue;
				if (status != MatchStatus.matched)
					throw new JsError(ErrorKind.unsupported, Span.init,
							"unsupported CSS selector");
				result ~= current;
				if (!all)
					return result;
				break;
			}
		}
		current = testSelf ? 0 : nextWithin(doc, current, root);
	}
	return result;
}

package string textContent(const Document doc, NodeId id)
{
	auto node = doc.node(id);
	if (node is null)
		return "";
	if (node.kind == NodeKind.text || node.kind == NodeKind.comment)
		return doc.text(id).idup;
	import std.array : appender;

	auto result = appender!string();
	for (NodeId current = node.firstChild; current; current = nextWithin(doc, current, id))
		if (doc.node(current).kind == NodeKind.text)
			result.put(doc.text(current));
	return result.data;
}
