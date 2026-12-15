module dom_gc_test;

import core.memory : GC;
import pbengine.dom;
import pbengine.html;
import pbengine.css;
import std.conv : to;
import std.stdio : writeln;

int main()
{
	Document tree;
	HtmlDiagnostic diagnostic;
	assert(parseHtml("<p id='anchor'>stable text</p>", tree, diagnostic));
	auto original = tree;
	auto first = tree.findById("anchor");
	auto textNode = tree.node(first).firstChild;
	auto held = tree.text(textNode);
	DocumentView view = DocumentView(tree);
	// Force several reallocations of each typed arena, then a collection.
	foreach (i; 0 .. 2048) {
		NodeId id;
		assert(tree.appendNode(NodeKind.element, tree.root, "span", "", id));
		assert(tree.setAttribute(id, "title", i.to!string));
	}
	GC.collect();
	assert(tree.findById("anchor") == first && tree.text(textNode) == "stable text");
	assert(held == "stable text");
	assert(tree.nodeCount > 2048 && tree.attributeCount > 2048);
	assert(!parseHtml("<bad@x>", tree, diagnostic));
	assert(tree is original && tree.findById("anchor") == first);
	assert(parseHtml("<p>new</p>", tree, diagnostic));
	assert(tree !is original);
	original = null;
	GC.collect();
	assert(view.findById("anchor") == first && view.text(textNode) == "stable text");
	auto limited = new Document;
	assert(limited.initialize(DomLimits(2, 1, 12)));
	NodeId element, failure;
	assert(limited.appendNode(NodeKind.element, limited.root, "p", "", element));
	assert(!limited.appendNode(NodeKind.element, limited.root, "div", "", failure));
	assert(limited.lastFailure == DomFailure.nodeLimit && limited.nodeCount == 2);
	assert(limited.setAttribute(element, "id", "a"));
	assert(!limited.setAttribute(element, "title", "b"));
	assert(limited.lastFailure == DomFailure.attributeLimit);
	// CSS owns separate GC arenas. Earlier reference and string slices
	// remain valid across transactional restores and a collection.
	StyleSheet sheet;
	CssDiagnostic css;
	assert(parseStylesheet("p{color:red;font-size:18px;}", sheet, css));
	StyleSheetView oldStyle = StyleSheetView(sheet);
	auto savedValue = sheet.text(sheet.declarations[0].value);
	auto oldSheet = sheet;
	assert(!parseStylesheet("p[", sheet, css));
	assert(sheet is oldSheet);
	assert(parseStylesheet("p{color:black;}", sheet, css));
	assert(sheet !is oldSheet);
	oldSheet = null;
	GC.collect();
	assert(oldStyle.text(oldStyle.declarations[0].value) == "red" && savedValue == "red");
	// No author stylesheet is a valid empty reference; inline style works.
	Document styled;
	assert(parseHtml("<p id='inline' style='color:blue'>x</p>", styled, diagnostic));
	CascadedStyle result;
	scope (exit)
		result.dispose();
	assert(cascade(styled, styled.findById("inline"), null, result, css));
	const(char)[] color;
	assert(result.get("color", color) && color == "blue");
	writeln("DOM_GC PASS nodes=", view.nodeCount, " attributes=",
			view.attributeCount, " css=transactional");

	return 0;
}
