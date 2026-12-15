// Queries share the real D CSS selector parser and matcher.
module pbengine.webdom.select;

import pbengine.dom;
import pbengine.css : StyleSheet, CssDiagnostic, MatchStatus, parseStylesheet, matchSelector;
import pbengine.webdom.tree : nextWithin;
import pbengine.webdom.buffer : DomBuffer;

package bool querySelector(const Document doc, NodeId root, const(char)[] selector,
		bool all, bool testSelf, ref DomBuffer result) nothrow
{
	if (!selector.length || selector.length > 8192 || doc.node(root) is null)
		return false;
	DomBuffer source;
	scope (exit)
		source.dispose();
	if (!source.append(selector) || !source.append("{}"))
		return false;
	StyleSheet style;
	scope (exit)
		style = null;
	CssDiagnostic issue;
	if (!parseStylesheet(source.text, style, issue) || style.rules.length != 1
			|| style.selectors.length == 0)
		return false;
	auto current = testSelf ? root : doc.node(root).firstChild;
	size_t matches, visits;
	for (; current; current = testSelf ? 0 : nextWithin(doc, current, root)) {
		if (++visits > 65_536)
			return false;
		if (doc.node(current).kind != NodeKind.element)
			continue;
		foreach (i; 0 .. style.selectors.length) {
			const status = matchSelector(doc, current, style, i);
			if (status == MatchStatus.noMatch)
				continue;
			if (status != MatchStatus.matched)
				return false;
			if (matches++ && !result.put(','))
				return false;
			if (!result.number(current))
				return false;
			if (!all)
				return true;
			break;
		}
	}
	return true;
}
