// The style declaration object uses attributes in the D document, and
// computed lookups read the same CSS parser/cascade as the renderer.
module pbengine.webdom.style;

import pbengine.dom;
import pbengine.css : StyleSheet, CssDiagnostic, CascadedStyle,
	parseInlineDeclarations, parseLocalStylesheet, LocalCssReport, cascade;
import pbengine.webdom.buffer : DomBuffer;
import pbengine.webdom.tree : textContent;

private bool loadInline(const Document doc, NodeId id, ref StyleSheet sheet) nothrow
{
	CssDiagnostic issue;
	return parseInlineDeclarations(doc.attribute(id, "style"), sheet, issue);
}

private bool sameProperty(const(char)[] a, const(char)[] b) nothrow
{
	return (a.length >= 2 && a[0 .. 2] == "--") || (b.length >= 2
			&& b[0 .. 2] == "--") ? byteEqual(a, b) : asciiEqual(a, b);
}

package bool inlineProperty(const Document doc, NodeId id, const(char)[] key,
		bool priority, ref DomBuffer result) nothrow
{
	StyleSheet sheet;
	scope (exit)
		sheet = null;
	if (!loadInline(doc, id, sheet))
		return false;
	// Later declarations normally win except for earlier !important.
	size_t chosen = size_t.max;
	foreach (i, ref decl; sheet.declarations)
		if (sameProperty(sheet.text(decl.property), key)
				&& (chosen == size_t.max || decl.important || !sheet.declarations[chosen].important))
			chosen = i;
	if (chosen == size_t.max)
		return true;
	const decl = sheet.declarations[chosen];
	return result.append(priority ? (decl.important ? "important" : "") : sheet.text(decl.value));
}

package bool inlineNames(const Document doc, NodeId id, ref DomBuffer result) nothrow
{
	StyleSheet sheet;
	scope (exit)
		sheet = null;
	if (!loadInline(doc, id, sheet))
		return false;
	foreach (i, ref decl; sheet.declarations) {
		const name = sheet.text(decl.property);
		bool duplicate;
		foreach (ref prior; sheet.declarations[0 .. i])
			if (sameProperty(sheet.text(prior.property), name)) {
				duplicate = true;
				break;
			}
		if (!duplicate && (!result.append(name) || !result.put('\0')))
			return false;
	}
	return true;
}

package bool setInlineProperty(ref Document doc, NodeId id, const(char)[] key,
		const(char)[] value, const(char)[] priority) nothrow
{
	if (!key.length || key.length > 1024 || (priority.length && !asciiEqual(priority, "important")))
		return false;
	StyleSheet sheet;
	scope (exit)
		sheet = null;
	if (!loadInline(doc, id, sheet))
		return false;
	DomBuffer updated;
	scope (exit)
		updated.dispose();
	foreach (const ref decl; sheet.declarations) {
		auto property = sheet.text(decl.property);
		if (sameProperty(property, key))
			continue;
		if (!updated.append(property) || !updated.put(':')
				|| !updated.append(sheet.text(decl.value)) || (decl.important
					&& !updated.append(" !important")) || !updated.put(';'))
			return false;
	}
	if (value.length) {
		DomBuffer added;
		scope (exit)
			added.dispose();
		if (!added.append(key) || !added.put(':') || !added.append(value)
				|| (priority.length && !added.append(" !important")) || !added.put(';'))
			return false;
		StyleSheet checked;
		CssDiagnostic issue;
		scope (exit)
			checked = null;
		if (!parseInlineDeclarations(added.text, checked, issue)
				|| checked.declarations.length != 1 || !sameProperty(checked.text(
					checked.declarations[0].property), key) || !updated.append(added.text))
			return false;
	}
	return doc.setAttribute(id, "style", updated.text);
}

private bool inherited(const(char)[] key) nothrow
{
	foreach (name; [
		"color", "font", "font-family", "font-size", "font-style",
		"font-weight", "line-height", "letter-spacing", "text-align",
		"visibility", "fill", "fill-opacity", "stroke", "stroke-width",
		"stroke-opacity", "text-anchor"
	])
		if (asciiEqual(name, key))
			return true;
	return key.length >= 2 && key[0 .. 2] == "--";
}

package bool computedProperty(const Document doc, NodeId id, const(char)[] key, ref DomBuffer result) nothrow
{
	DomBuffer source;
	scope (exit)
		source.dispose();
	for (NodeId at = doc.root; at; at = doc.nextInTree(at)) {
		if (doc.node(at).kind == NodeKind.element && asciiEqual(doc.name(at), "style")) {
			if (!textContent(doc, at, source) || !source.put('\n'))
				return false;
		}
	}
	StyleSheet sheet;
	scope (exit)
		sheet = null;
	CssDiagnostic issue;
	LocalCssReport report;
	if (!parseLocalStylesheet(source.text, sheet, issue, report))
		return false;
	for (NodeId current = id; current; current = doc.node(current).parent) {
		if (doc.node(current).kind != NodeKind.element)
			continue;
		CascadedStyle style;
		scope (exit)
			style.dispose();
		if (!cascade(doc, current, sheet, style, issue))
			return false;
		const(char)[] value;
		if (style.get(key, value) && !asciiEqual(value, "inherit"))
			return result.append(value);
		if (doc.getAttribute(current, key, value))
			return result.append(value);
		if (!inherited(key))
			break;
	}
	return true;
}
