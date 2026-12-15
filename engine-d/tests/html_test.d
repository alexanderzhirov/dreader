module html_test;

import pbengine.dom;
import pbengine.html;
import core.stdc.stdio : printf;
import core.stdc.stdlib : exit;

private void check(bool result, const(char)* label) nothrow @nogc
{
	if (!result) {
		printf("FAIL html: %s\n", label);
		exit(1);
	}
}

private bool eq(const(char)[] a, const(char)[] b) pure nothrow @nogc @safe
{
	return byteEqual(a, b);
}

private NodeId child(Document)(const Document doc, NodeId parent, uint index) nothrow @nogc
{
	auto node = doc.node(parent);
	if (node is null)
		return invalidNode;
	NodeId at = node.firstChild;
	while (index > 0 && at != invalidNode) {
		at = doc.node(at).nextSibling;
		--index;
	}
	return at;
}

private void expectFailure(const(char)[] input, HtmlError error, ref Document tree,
		HtmlLimits limits = HtmlLimits.init) nothrow
{
	HtmlDiagnostic diagnostic;
	const count = tree.nodeCount;
	const preserved = tree.findById("anchor");
	check(!parseHtml(input, tree, diagnostic, limits), "expected failure");
	check(diagnostic.error == error, "specific failure code");
	check(diagnostic.offset <= input.length && diagnostic.line >= 1
			&& diagnostic.column >= 1, "bounded diagnostic location");
	check(tree.nodeCount == count && tree.findById("anchor") == preserved,
			"failed parse replaced old tree");
}

int main()
{
	Document tree;
	scope (exit)
		tree = null;
	HtmlDiagnostic diagnostic;

	enum string example = "\xEF\xBB\xBF<!DOCTYPE html><!-- заголовок --><HTML lang=ru><BODY>"
		~ "<h2 ID='anchor'>Схема &amp; HTML &nbsp;</h2>"
		~ "<p class=note data-example=\"5 &lt; 7\" disabled>Привет &#x1F642; &unknown;"
		~ "<br>конец</p><img src='test.png' alt=\"A &#169;\"></BODY></HTML>";
	check(parseHtml(example, tree, diagnostic), "well-formed HTML fragment");
	check(diagnostic.error == HtmlError.none && diagnostic.unknownEntities == 1,
			"unknown entity warning");
	check(tree.root == 1 && tree.node(tree.root).kind == NodeKind.document, "document root");
	auto doctype = child(tree, tree.root, 0);
	auto comment = child(tree, tree.root, 1);
	auto html = child(tree, tree.root, 2);
	check(tree.node(doctype).kind == NodeKind.doctype && eq(tree.text(doctype), "html"), "doctype");
	check(tree.node(comment).kind == NodeKind.comment && eq(tree.text(comment),
			" заголовок "), "comment Unicode");
	check(eq(tree.name(html), "html") && eq(tree.attribute(html, "LANG"), "ru"),
			"HTML case folding");
	auto body = tree.firstElementByTag("BODY");
	check(body != invalidNode && tree.node(body).parent == html, "body parent");
	auto heading = child(tree, body, 0), paragraph = child(tree, body, 1),
		image = child(tree, body, 2);
	check(tree.findById("anchor") == heading && eq(tree.name(heading), "h2"), "id query");
	check(eq(tree.text(child(tree, heading, 0)), "Схема & HTML \u00A0"), "decoded text");
	check(tree.node(paragraph).previousSibling == heading && tree.node(heading)
			.nextSibling == paragraph && tree.node(image)
			.previousSibling == paragraph, "sibling links");
	check(eq(tree.attribute(paragraph, "data-example"), "5 < 7"), "decoded attribute");
	const(char)[] value;
	check(tree.getAttribute(paragraph, "disabled", value) && value.length == 0, "boolean attribute");
	check(!tree.getAttribute(paragraph, "missing", value), "missing attribute");
	auto firstAttr = tree.attr(tree.node(paragraph).firstAttribute);
	check(firstAttr !is null && eq(tree.string(firstAttr.name), "class")
			&& eq(tree.string(firstAttr.value), "note"), "attribute iteration");
	check(tree.node(paragraph).attributeCount == 3, "attribute count");
	check(eq(tree.text(child(tree, paragraph, 0)),
			"Привет 🙂 &unknown;"), "UTF-8 numeric and unknown entity");
	auto br = child(tree, paragraph, 1);
	check(eq(tree.name(br), "br") && tree.node(br).firstChild == invalidNode, "void tag children");
	check(eq(tree.text(child(tree, paragraph, 2)), "конец"), "text past void tag");
	check(eq(tree.attribute(image, "src"), "test.png")
			&& eq(tree.attribute(image, "alt"), "A ©"), "image attributes");
	size_t visited = 0;
	for (auto id = tree.root; id != invalidNode; id = tree.nextInTree(id))
		++visited;
	check(visited == tree.nodeCount, "tree traversal reaches every node");

	expectFailure("<div a='bad", HtmlError.unterminatedAttribute, tree);
	expectFailure("<div", HtmlError.unterminatedTag, tree);
	expectFailure("<!- hello>", HtmlError.unsupportedDeclaration, tree);
	expectFailure("<!-- missing", HtmlError.unterminatedComment, tree);
	expectFailure("<!DOCTYPE html", HtmlError.unterminatedDoctype, tree);
	expectFailure("<!DOCTYPE>", HtmlError.malformedDoctype, tree);
	expectFailure("<div a=x=y>", HtmlError.malformedAttribute, tree);
	expectFailure("<div@x>", HtmlError.invalidName, tree);
	expectFailure("abc\xC0\xAF", HtmlError.invalidUtf8, tree);
	expectFailure("abc\xED\xA0\x80", HtmlError.invalidUtf8, tree);
	expectFailure("abc\xF4\x90\x80\x80", HtmlError.invalidUtf8, tree);
	expectFailure("abc\0def", HtmlError.nulByte, tree);
	HtmlLimits limited;
	limited.maxInputBytes = 4;
	expectFailure("five!", HtmlError.inputLimit, tree, limited);
	limited = HtmlLimits.init;
	limited.dom.maxNodes = 2;
	expectFailure("<p>x", HtmlError.nodeLimit, tree, limited);
	limited = HtmlLimits.init;
	limited.dom.maxAttributes = 0;
	expectFailure("<p id=x>", HtmlError.attributeLimit, tree, limited);
	limited = HtmlLimits.init;
	limited.dom.maxStringBytes = 3;
	expectFailure("<div>x", HtmlError.stringLimit, tree, limited);
	limited = HtmlLimits.init;
	limited.maxDepth = 1;
	expectFailure("<div><p>x", HtmlError.depthLimit, tree, limited);
	limited = HtmlLimits.init;
	limited.maxDepth = 1025;
	expectFailure("<p>x", HtmlError.invalidLimits, tree, limited);

	check(!parseHtml("a\r\n<!-- bad", tree, diagnostic) && diagnostic.error == HtmlError.unterminatedComment
			&& diagnostic.line == 2 && diagnostic.column == 1
			&& diagnostic.offset == 3, "error line/column");

	// Explicitly inert raw text and RCDATA; source URLs are data only.
	enum string raw = "<style>p::before { content: '<&'; }\r\n</STYLE>"
		~ "<script src='https://example.invalid/a.js'>let s = '</scripture>&amp;'; 2 < 3;</script>"
		~ "<title>A &amp; B</title><textarea>1\r2<b>&lt;</textarea>"
		~ "2 < 3 &amp;lt; &#0; &#xD800; &#128;";
	check(parseHtml(raw, tree, diagnostic), "raw-text HTML");
	auto style = tree.firstElementByTag("style");
	auto script = tree.firstElementByTag("script");
	auto title = tree.firstElementByTag("title");
	auto textarea = tree.firstElementByTag("textarea");
	check(eq(tree.text(child(tree, style, 0)),
			"p::before { content: '<&'; }\n"), "raw style and CRLF normalization");
	check(eq(tree.text(child(tree, script, 0)),
			"let s = '</scripture>&amp;'; 2 < 3;"), "raw script");
	check(eq(tree.attribute(script, "src"), "https://example.invalid/a.js"), "URL attribute inert");
	check(eq(tree.text(child(tree, title, 0)), "A & B"), "RCDATA title");
	check(eq(tree.text(child(tree, textarea, 0)), "1\n2<b><"), "RCDATA textarea");
	auto tail = tree.node(textarea).nextSibling;
	check(eq(tree.text(tail), "2 < 3 &lt; � � €")
			&& diagnostic.invalidNumericEntities == 3, "literal < and one-pass references");

	check(parseHtml("<p>one <em>two<div>x</div><ul><li>a<li>b</ul>"
			~ "<table><tr><td>1<td>2<tr><td>3</table>" ~ "<input checked CHECKED=yes><span/><img src=x/></p>",
			tree, diagnostic), "defined recovery");
	auto p = tree.firstElementByTag("p");
	auto div = tree.firstElementByTag("div");
	auto ul = tree.firstElementByTag("ul");
	auto table = tree.firstElementByTag("table");
	check(tree.node(p).nextSibling == div && tree.node(div).parent == tree.root,
			"implicit p closure");
	auto li1 = child(tree, ul, 0), li2 = child(tree, ul, 1);
	check(eq(tree.name(li1), "li") && eq(tree.name(li2), "li") && tree.node(li2)
			.nextSibling == 0, "implicit list closure");
	auto tr1 = child(tree, table, 0), tr2 = child(tree, table, 1);
	check(eq(tree.name(tr1), "tr") && eq(tree.name(tr2), "tr")
			&& eq(tree.name(child(tree, tr1, 1)), "td"), "implicit table cell/row closure");
	auto input = tree.firstElementByTag("input"), img = tree.firstElementByTag("img");
	check(tree.getAttribute(input, "checked", value) && value.length == 0
			&& tree.node(input).attributeCount == 1, "duplicate first wins");
	check(eq(tree.attribute(img, "src"), "x/"), "unquoted trailing slash semantics");
	check(diagnostic.duplicateAttributes == 1 && diagnostic.nonVoidSelfClosing == 1
			&& diagnostic.unmatchedCloseTags == 1
			&& diagnostic.implicitClosures > 0, "recovery counters");

	check(parseHtml("<div><p>text", tree, diagnostic)
			&& diagnostic.unclosedElements == 2, "unclosed elements counted");
	check(parseHtml("", tree, diagnostic) && tree.nodeCount == 1
			&& tree.node(tree.root).firstChild == 0, "empty document");

	// DOM mutations and memory growth preserve IDs and queryable attributes.
	NodeId node;
	check(tree.appendNode(NodeKind.element, tree.root, "DIV", "", node)
			&& node == 2, "append DOM element");
	check(tree.appendAttribute(node, "ID", "anchor"), "append DOM attribute");
	check(!tree.appendAttribute(node, "id", "duplicate")
			&& tree.lastFailure == DomFailure.invalid, "reject duplicate mutation");
	for (size_t i = 0; i < 512; ++i) {
		NodeId added;
		check(tree.appendNode(NodeKind.text, node, "", "owned текст",
				added), "grow nodes and strings");
	}
	check(tree.findById("anchor") == node && tree.node(tree.root)
			.firstChild == node && tree.nodeCount == 514, "stable IDs across realloc");
	check(!tree.appendNode(NodeKind.text, node, "", tree.name(node), node),
			"reject aliased mutation input");

	check(parseHtml("<section></section><div id='repeat'></div>", tree,
			diagnostic), "mutation ordering fixture");
	auto section = tree.firstElementByTag("section");
	NodeId appended;
	check(tree.appendNode(NodeKind.element, section, "div", "", appended)
			&& tree.appendAttribute(appended, "id", "repeat"), "append to earlier parent");
	check(tree.findById("repeat") == appended
			&& tree.firstElementByTag("div") == appended, "document order after mutation");

	printf("PASS HTML tokenizer/tree, references, recovery, limits, ownership\n");
	return 0;
}
