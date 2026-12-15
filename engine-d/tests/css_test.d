module css_test;

import pbengine.dom;
import pbengine.html : parseHtml, HtmlDiagnostic;
import pbengine.css;
import core.stdc.stdio : printf, puts, snprintf;

nothrow:
private void value(const ref CascadedStyle style, const(char)[] name, const(char)[] expected)
{
	const(char)[] result;
	assert(style.get(name, result));
	assert(byteEqual(result, expected));
}

private void absent(const ref CascadedStyle style, const(char)[] name)
{
	const(char)[] result;
	assert(!style.get(name, result));
}

int main()
{
	Document doc;
	scope (exit)
		doc = null;
	HtmlDiagnostic htmlIssue;
	const html = q"EOFHTML
<main id="top">
<section class="outer">
  <div><section class="inner"><span id="target" class="x y" style="color: purple; margin: 5px; background: gray !important; --Mode: inline; --mode: lower">text</span></section></div>
</section>
<div id="other" class="x">other</div>
</main>
EOFHTML";
	assert(parseHtml(html, doc, htmlIssue));
	const target = doc.findById("target"), other = doc.findById("other");
	assert(target != invalidNode && other != invalidNode);
	StyleSheet sheet;
	CascadedStyle style;
	scope (exit) {
		sheet = null;
		style.dispose();
	}
	CssDiagnostic issue;
	const css = q"EOFCSS
/* comments are not selectors */
* { color:black; font: serif }
span { color:red; padding: 1px }
.x/**/.y { color:blue; compound: yes; }
main > section span { branch: correct }
main > section > span { wrong: direct-child }
main/**/>/**/section span { comment-combinator: yes }
.x /* explicit whitespace */ .y { wrong2: descendant }
#target { color:green; background:white !important }
.x, #target { from-list: most-specific; }
.x.y { from-list: less-specific; }
#target { color:yellow ! IMPORTANT /* trailing */; margin: 4px; }
SPAN { padding:2px; content: "!important ; {}" }
#target { url-value: url("image;a.png"); math: calc(2px + (3px)); --Mode: sheet; --mode: sheet-lower; --empty: ; }
#target { priority: earlier!important; priority: later; }
#target { priority: last-important !/**/important; }
EOFCSS";
	assert(parseStylesheet(css, sheet, issue));
	assert(sheet.rules.length == 15);
	assert(sheet.selectors.length == 16);
	const expectedSpecificity = Specificity(1, 0, 0);
	assert(compareSpecificity(sheet.selectors[9].specificity, expectedSpecificity) == 0);
	assert(matchSelector(doc, target, sheet, 2) == MatchStatus.matched);
	// Nearest matching section is NOT a direct child of main, but an
	// outer section is. The descendant/child matcher must backtrack via DP.
	assert(matchSelector(doc, target, sheet, 3) == MatchStatus.matched);
	assert(matchSelector(doc, target, sheet, 4) == MatchStatus.noMatch);
	assert(matchSelector(doc, target, sheet, 5) == MatchStatus.matched);
	assert(matchSelector(doc, target, sheet, 6) == MatchStatus.noMatch);
	assert(matchSelector(doc, doc.root, sheet, 0) == MatchStatus.invalid);

	assert(cascade(doc, target, sheet, style, issue));
	value(style, "COLOR", "yellow"); // important sheet beats ordinary inline
	value(style, "background", "gray"); // important inline beats sheet important
	value(style, "margin", "5px");
	value(style, "padding", "2px");
	value(style, "compound", "yes");
	value(style, "branch", "correct");
	value(style, "comment-combinator", "yes");
	value(style, "from-list", "most-specific");
	value(style, "content", "\"!important ; {}\"");
	value(style, "url-value", "url(\"image;a.png\")");
	value(style, "math", "calc(2px + (3px))");
	value(style, "--Mode", "inline");
	value(style, "--mode", "lower");
	value(style, "--empty", "");
	value(style, "priority", "last-important");
	absent(style, "--MODE");
	absent(style, "wrong");
	absent(style, "wrong2");

	assert(cascade(doc, target, sheet, style, issue, false));
	value(style, "background", "white");
	value(style, "margin", "4px");
	value(style, "--Mode", "sheet");
	assert(cascade(doc, other, sheet, style, issue));
	value(style, "color", "black");
	value(style, "from-list", "most-specific");
	absent(style, "compound");

	const previous = sheet.rules.length;
	assert(!parseStylesheet("a:hover {color:red}", sheet, issue));
	assert(issue.problem == CssProblem.unsupported && sheet.rules.length == previous);
	assert(!parseStylesheet("a[title!=example] {color:red}", sheet, issue));
	assert(issue.problem == CssProblem.unsupported);
	assert(!parseStylesheet("a + b {color:red}", sheet, issue));
	assert(issue.problem == CssProblem.unsupported);
	assert(!parseStylesheet("@media screen { p {color:red} }", sheet, issue));
	assert(issue.problem == CssProblem.unsupported);
	assert(!parseStylesheet("a { content:'unclosed }", sheet, issue));
	assert(issue.problem == CssProblem.syntax);
	assert(!parseStylesheet("p { value: calc(1px + 2px; }", sheet, issue));
	assert(issue.problem == CssProblem.unsupported || issue.problem == CssProblem.syntax);
	assert(!parseStylesheet("/* unclosed", sheet, issue));
	assert(issue.problem == CssProblem.syntax);
	assert(!parseStylesheet("a, {color:red}", sheet, issue));
	assert(issue.problem == CssProblem.syntax);
	CssLimits limits;
	limits.maxSelectors = 1;
	assert(!parseStylesheet("p,a {color:red}", sheet, issue, limits));
	assert(issue.problem == CssProblem.limit && sheet.rules.length == previous);
	assert(!parseInlineDeclarations("value:'broken", sheet, issue));
	assert(issue.problem == CssProblem.syntax && sheet.rules.length == previous);
	assert(!cascade(doc, invalidNode, sheet, style, issue));
	assert(issue.problem == CssProblem.invalidNode);
	value(style, "color", "black");

	// A UTF-8 BOM is allowed; malformed UTF-8 is explicit syntax failure.
	char[2] invalidUtf8 = [cast(char) 0xC0, cast(char) 0x80];
	assert(!parseStylesheet(invalidUtf8, sheet, issue));
	assert(issue.problem == CssProblem.syntax && sheet.rules.length == previous);
	assert(parseStylesheet("\xEF\xBB\xBF #target{color:black}", sheet, issue));
	assert(cascade(doc, target, sheet, style, issue, false));
	value(style, "color", "black");

	// Exercise growing property hash index and replacement in source order.
	char[16384] many;
	size_t used = cast(size_t) snprintf(many.ptr, many.length, "#target {");
	foreach (uint i; 0 .. 300) {
		const n = snprintf(many.ptr + used, many.length - used, "p%u:v%u;", i, i);
		assert(n > 0 && cast(size_t) n < many.length - used);
		used += cast(size_t) n;
	}
	const n = snprintf(many.ptr + used, many.length - used, "p0:again; color:black }");
	assert(n > 0 && cast(size_t) n < many.length - used);
	used += cast(size_t) n;
	assert(parseStylesheet(many[0 .. used], sheet, issue));
	assert(cascade(doc, target, sheet, style, issue, false));
	assert(style.entries.length == 301);
	value(style, "p0", "again");
	value(style, "p299", "v299");
	value(style, "color", "black");

	// Static Mermaid CSS commonly includes attribute selectors and at-rules.
	assert(parseStylesheet(":root {root:yes} main [id='target'][class] {hit:yes} [id=other]{hit:no}",
			sheet, issue));
	assert(cascade(doc, target, sheet, style, issue, false));
	value(style, "hit", "yes");
	absent(style, "root");
	assert(cascade(doc, doc.findById("top"), sheet, style, issue, false));
	value(style, "root", "yes");
	LocalCssReport local;
	assert(parseLocalStylesheet("@keyframes x{from {color:red} to {color:blue}} #target:hover{bad:1} #target {color:green} #target {color:black}",
			sheet, issue, local));
	assert(local.acceptedRules == 2 && local.atRules == 1
			&& local.unsupportedRules == 1 && local.invalidRules == 0);
	assert(cascade(doc, target, sheet, style, issue, false));
	value(style, "color", "black");
	absent(style, "bad");
	assert(!parseLocalStylesheet("#target {color:red", sheet, issue, local));
	assert(issue.problem == CssProblem.syntax && sheet.rules.length == 2);

	// Structural pseudos count element siblings, not mixed text/comment nodes.
	enum structuralHtml = q"HTML
<svg><g id='a' class='x'/> ignored<!-- comment --><g id='b' class='x'/><rect id='c'/>
<g id='d'/><g id='e' style="undefined;;;color:red!important;content:'x;y';stroke-width:2;junk;color:blue"/></svg>
HTML";
	assert(parseHtml(structuralHtml, doc, htmlIssue));
	enum structural = q"CSS
g:nth-child(2) { exact:yes }
g:nth-last-child(2) { reverse:yes }
g:nth-child(ODD) { odd:yes }
g:nth-child(even) { even:yes }
g:nth-child(-2n + 5) { descending:yes }
g:nth-child(+n - 2) { all:yes }
g:nth-child(2N/**/+ 1) { comments:yes }
g:not(:first-child) { not-first:yes }
g:not(.x, #d) { neg-list:yes }
g:not(:not(.x)) { double-neg:yes }
g:not(rect.x) { neg-type:yes }
g:not(.x#b) { compound-neg:yes }
g:not(.foo)#b.x { order:yes }
g:not(#missing,.missing) { specificity:Id }
.x.x { specificity:classes }
g:not(*) { impossible:yes }
g:nth-child(-2147483648n+1) { min-integer:yes }
CSS";
	assert(parseStylesheet(structural, sheet, issue));
	assert(sheet.negationCompounds.length >= 9);
	const negationSpecificity = Specificity(1, 0, 1);
	assert(compareSpecificity(sheet.selectors[13].specificity, negationSpecificity) == 0);
	const a = doc.findById("a"), b = doc.findById("b"), d = doc.findById("d"),
		e = doc.findById("e");
	assert(cascade(doc, a, sheet, style, issue, false));
	value(style, "odd", "yes");
	value(style, "descending", "yes");
	value(style, "all", "yes");
	value(style, "comments", "yes");
	value(style, "double-neg", "yes");
	value(style, "neg-type", "yes");
	value(style, "compound-neg", "yes");
	value(style, "specificity", "Id");
	value(style, "min-integer", "yes");
	absent(style, "exact");
	absent(style, "reverse");
	absent(style, "not-first");
	absent(style, "neg-list");
	absent(style, "impossible");
	assert(cascade(doc, b, sheet, style, issue, false));
	value(style, "exact", "yes");
	value(style, "even", "yes");
	value(style, "not-first", "yes");
	value(style, "all", "yes");
	value(style, "double-neg", "yes");
	value(style, "order", "yes");
	absent(style, "compound-neg");
	absent(style, "descending");
	absent(style, "min-integer");
	assert(cascade(doc, d, sheet, style, issue, false));
	value(style, "reverse", "yes");
	value(style, "even", "yes");
	absent(style, "neg-list");
	assert(cascade(doc, e, sheet, style, issue));
	value(style, "odd", "yes");
	value(style, "neg-list", "yes");
	value(style, "descending", "yes");
	value(style, "color", "red");
	value(style, "content", "'x;y'");
	value(style, "stroke-width", "2");
	assert(style.inlineDiagnostics.acceptedDeclarations == 4
			&& style.inlineDiagnostics.invalidDeclarations == 2
			&& !style.inlineDiagnostics.unsupportedDeclarations);
	absent(style, "double-neg");

	const structuralRules = sheet.rules.length;
	assert(!parseStylesheet("g:nth-child(2 n+1){x:y}", sheet, issue)
			&& issue.problem == CssProblem.syntax);
	assert(!parseStylesheet("g:nth-child(n+-1){x:y}", sheet, issue)
			&& issue.problem == CssProblem.syntax);
	assert(!parseStylesheet("g:nth-child(2147483648){x:y}", sheet, issue)
			&& issue.problem == CssProblem.limit);
	assert(!parseStylesheet("g:nth-child(2n+1 of g){x:y}", sheet, issue)
			&& issue.problem == CssProblem.unsupported);
	assert(!parseStylesheet("g:not(g > .x){x:y}", sheet, issue)
			&& issue.problem == CssProblem.unsupported);
	assert(!parseStylesheet("g:not(:hover){x:y}", sheet, issue)
			&& issue.problem == CssProblem.unsupported);
	assert(!parseStylesheet("g:not(){x:y}", sheet, issue) && issue.problem == CssProblem.syntax);
	assert(!parseStylesheet("g:not(.x,){x:y}", sheet, issue) && issue.problem == CssProblem.syntax);
	assert(sheet.rules.length == structuralRules);
	limits = CssLimits.init;
	limits.maxCompounds = 1;
	assert(!parseStylesheet(":not(.x){x:y}", sheet, issue, limits)
			&& issue.problem == CssProblem.limit);
	assert(sheet.rules.length == structuralRules);

	StyleSheet inlineOnly;
	scope (exit)
		inlineOnly = null;
	LocalInlineReport inlineReport;
	assert(!parseInlineDeclarations("undefined;;;undefined", inlineOnly, issue));
	assert(parseLocalInlineDeclarations("undefined;;;undefined", inlineOnly, issue, inlineReport));
	assert(!inlineReport.acceptedDeclarations && inlineReport.invalidDeclarations == 2);
	assert(parseLocalInlineDeclarations("color:red; broken; content:'x;y'; calc:calc(1px + (2px));"
			~ " invalid:; stroke:blue !important; stroke:red; tail:'unterminated",
			inlineOnly, issue, inlineReport));
	assert(inlineReport.acceptedDeclarations == 5 && inlineReport.invalidDeclarations == 3);
	assert(inlineOnly.declarations.length == 5 && inlineOnly.declarations[3].important);
	assert(byteEqual(inlineOnly.text(inlineOnly.declarations[1].value), "'x;y'"));
	assert(byteEqual(inlineOnly.text(inlineOnly.declarations[2].value), "calc(1px + (2px))"));

	// Attribute operators used by Mermaid ER, with ASCII case flags
	// and exact CSS token/substring behavior.
	enum attributes = q"ATTR
<svg><g id="Entity-background" data-tags="one  Two three" lang="en-US" data-empty="" data-unicode="ЯЁ"/>
<g id="Other-Foreground" data-tags="OneTwo" lang="eng" data-unicode="яё"/></svg>
ATTR";
	assert(parseHtml(attributes, doc, htmlIssue));
	enum attributeCss = q"CSS
g[id*="-background"] { substring:yes }
g[id^="Entity"] { prefix:yes }
g[id$="background"] { suffix:yes }
g[data-tags~="Two"] { token:yes }
g[lang|="en"] { language:yes }
g[id="entity-background" i] { folded:yes }
g[id^="other" I][id$="foreground" i] { folded2:yes }
g[data-tags~="two" i] { folded-token:yes }
g[id="entity-background" s] { wrong-case:yes }
g[data-unicode="яё" i] { unicode:yes }
g[data-empty=""] { empty-exact:yes }
g[data-empty*=""],g[data-empty^=""],g[data-empty$=""],g[data-empty~=""] { wrong-empty:yes }
g[data-tags~="one Two"] { wrong-token:yes }
g[id*="BACKGROUND" i] { folded-substring:yes }
CSS";
	assert(parseStylesheet(attributeCss, sheet, issue));
	const entity = doc.findById("Entity-background"), foreground = doc.findById("Other-Foreground");
	assert(cascade(doc, entity, sheet, style, issue, false));
	value(style, "substring", "yes");
	value(style, "prefix", "yes");
	value(style, "suffix", "yes");
	value(style, "token", "yes");
	value(style, "language", "yes");
	value(style, "folded", "yes");
	value(style, "folded-token", "yes");
	value(style, "empty-exact", "yes");
	value(style, "folded-substring", "yes");
	absent(style, "folded2");
	absent(style, "wrong-case");
	absent(style, "wrong-empty");
	absent(style, "wrong-token");
	absent(style, "unicode");
	assert(cascade(doc, foreground, sheet, style, issue, false));
	value(style, "folded2", "yes");
	value(style, "unicode", "yes");
	absent(style, "substring");
	absent(style, "token");
	absent(style, "language");
	absent(style, "folded-token");
	absent(style, "empty-exact");
	assert(!parseStylesheet("g[id ^= 'x' z]{x:y}", sheet, issue)
			&& issue.problem == CssProblem.unsupported);
	assert(!parseStylesheet("g[id ^ 'x']{x:y}", sheet, issue) && issue.problem == CssProblem.syntax);

	// A cascade result owns its values rather than borrowing DOM/sheet data.
	sheet.dispose();
	doc.dispose();
	value(style, "folded2", "yes");
	puts("PASS independent CSS syntax, selector DP, attribute ops, An+B and negation, author cascade, inline recovery, important, transactional errors");
	return 0;
}
