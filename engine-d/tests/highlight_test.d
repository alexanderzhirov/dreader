// Real upstream highlight.js -> verified native D DOM spans -> native
// CSS cascade and grayscale code layout. This isn't a JS mock.
module highlight_test;
import pbengine.highlight;
import pbengine.dom : Document, NodeId, NodeKind, DomLimits, byteEqual, asciiEqual;
import pbengine.css : StyleSheet, CssDiagnostic, CascadedStyle, cascade;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import pbengine.layout : LayoutOptions, LayoutResult, layoutDocument;
import core.stdc.stdio : printf, puts;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC;
import std.algorithm.searching : count;
import core.sys.posix.sys.resource : rusage, getrusage, RUSAGE_SELF;

private enum dCode = q"D
// D BetterC: чтение локального текста
import core.stdc.stdio : printf;
struct Page {
    immutable int number = 42;
    @nogc nothrow int index() const { return number; }
}
extern(C) int main() {
    printf("HTML <tag> & Unicode: Привет\n");
    return 0;
}
D";
private enum bashCode = q"SH
#!/bin/sh
# Локальная проверка
for file in *.md; do
    printf '%s\n' "$file"
    test -r "$file" || exit 1
done
SH";
private enum cppCode = q"CPP
// C++ struct and constexpr
#include <array>
struct Page {
    constexpr int count() const { return 4; }
};
const auto pages = std::array<Page, 2>{};
CPP";
private enum jsonCode = q"JSON
{
  "reader": "PB740",
  "offline": true,
  "count": 24,
  "pages": ["Схема", "<script> & raw"],
  "theme": null
}
JSON";
private double now() nothrow @nogc
{
	timespec t;
	if (clock_gettime(CLOCK_MONOTONIC, &t))
		return 0;
	return cast(double) t.tv_sec * 1000 + t.tv_nsec / 1_000_000.0;
}

private bool verify(const Document doc, NodeId parent, const(char)[] source,
		ref size_t offset, ref size_t spans) nothrow @nogc
{
	auto node = doc.node(parent);
	if (node is null)
		return false;
	for (NodeId child = node.firstChild; child; child = doc.node(child).nextSibling) {
		auto n = doc.node(child);
		if (n.kind == NodeKind.text) {
			auto text = doc.text(child);
			if (offset > source.length || text.length > source.length - offset
					|| !byteEqual(text, source[offset .. offset + text.length]))
				return false;
			offset += text.length;
		} else if (n.kind == NodeKind.element && asciiEqual(doc.name(child),
				"span") && n.attributeCount == 1) {
			++spans;
			if (!verify(doc, child, source, offset, spans))
				return false;
		} else
			return false;
	}
	return true;
}

private bool exact(const Document doc, NodeId code, const(char)[] text, size_t expectedSpans) nothrow @nogc
{
	size_t offset, spans;
	return verify(doc, code, text, offset, spans) && offset == text.length && spans == expectedSpans;
}

private bool addBlock(ref Document doc, const(char)[] title,
		const(char)[] className, const(char)[] code, out NodeId id) nothrow
{
	NodeId heading, text, pre;
	return doc.appendNode(NodeKind.element, doc.root, "h2", "", heading)
		&& doc.appendNode(NodeKind.text, heading, "", title, text)
		&& doc.appendNode(NodeKind.element, doc.root, "pre", "", pre)
		&& doc.appendNode(NodeKind.element, pre, "code", "", id)
		&& doc.appendAttribute(id, "class", className)
		&& doc.appendNode(NodeKind.text, id, "", code, text);
}

private int run(int argc, char** argv)
{

	if (argc != 4) {
		puts("Usage: highlight-test PACK.pbm MONO.ttf OUTPUT.png");
		return 2;
	}
	Font mono;
	if (!mono.open(argv[2], 24)) {
		puts("FAIL font");
		return 1;
	}
	auto session = new HighlightSession;
	scope (exit)
		session.close();
	const start = now();
	if (!session.prepare(argv[1])) {
		printf("FAIL prepare stage=%u pack=%u error=%s\n", cast(uint) session.stage,
				cast(uint) session.packDiagnostic.problem, session.errorCString);
		return 1;
	}
	const prepared = now();
	if (!session.loadLibrary()) {
		printf("FAIL load stage=%u error=%s\n", cast(uint) session.stage, session.errorCString);
		return 1;
	}
	printf("TIMING highlight.js 11.12.0 prepare=%.3f ms import=%.3f ms modules=%u bytes=%zu\n",
			prepared - start, now() - prepared, session.pack.modules, session.pack.sourceBytes);
	HighlightedCode result;
	// A real background worker starts with an unprepared registry. Auto
	// must also pass as the first render, not merely after warm grammars.
	const coldStart = now();
	if (!session.highlight(jsonCode, result) || !result.report.highlighted
			|| !byteEqual(result.report.detectedLanguage, "json") || result.report.spanCount != 27
			|| !exact(result.document, result.code, jsonCode, result.report.spanCount)) {
		printf("FAIL cold highlightAuto status=%u error=%s\n",
				cast(uint) result.report.disposition, session.errorCString);
		return 1;
	}
	printf("PASS cold highlightAuto language=json spans=%zu ms=%.3f\n",
			result.report.spanCount, now() - coldStart);
	static immutable languages = ["d", "bash", "cpp", "json"];
	static immutable codes = [dCode, bashCode, cppCode, jsonCode];
	foreach (i, lang; languages) {
		auto t = now();
		if (!session.highlight(codes[i], result, HighlightMode.explicitLanguage,
				lang) || !result.report.highlighted || !result.report.spanCount
				|| !byteEqual(result.report.detectedLanguage, lang)
				|| !exact(result.document, result.code, codes[i], result.report.spanCount)) {
			printf("FAIL %.*s status=%u spans=%zu error=%s\n", cast(int) lang.length, lang.ptr,
					cast(uint) result.report.disposition,
					result.report.spanCount, session.errorCString);
			return 1;
		}
		printf("PASS explicit %.*s spans=%zu relevance=%.3f ms=%.3f\n", cast(int) lang.length,
				lang.ptr, result.report.spanCount, result.report.relevance, now() - t);
	}
	auto autoStart = now();
	if (!session.highlight(jsonCode, result) || !result.report.highlighted
			|| !exact(result.document, result.code, jsonCode, result.report.spanCount)) {
		printf("FAIL highlightAuto status=%u error=%s\n",
				cast(uint) result.report.disposition, session.errorCString);
		return 1;
	}
	auto detected = result.report.detectedLanguage;
	printf("PASS highlightAuto language=%.*s spans=%zu ms=%.3f\n",
			cast(int) detected.length, detected.ptr, result.report.spanCount, now() - autoStart);
	enum hostile = q"JS
const s = "</span><script>notExecutable()</script> & \" \\";
const tricky = "\u2028 \u2029";
JS";
	if (!session.highlight(hostile, result, HighlightMode.explicitLanguage,
			"javascript") || !result.report.highlighted || !exact(result.document,
			result.code, hostile, result.report.spanCount)
			|| result.document.firstElementByTag("script")) {
		puts("FAIL escaped code/source preservation");
		return 1;
	}
	if (!session.highlight(dCode, result, HighlightMode.explicitLanguage, "pb740-no-such-language")
			|| result.report.disposition != HighlightDisposition.rawUnknownLanguage
			|| !exact(result.document, result.code, dCode, 0)) {
		puts("FAIL unknown language raw fallback");
		return 1;
	}
	if (!session.highlight("x\r\ny", result, HighlightMode.explicitLanguage, "d")
			|| result.report.disposition != HighlightDisposition.rawInvalidMarkup
			|| !exact(result.document, result.code, "x\r\ny", 0)) {
		puts("FAIL raw byte-preserving normalization fallback");
		return 1;
	}
	if (!session.highlight(bashCode, result, HighlightMode.plainText)
			|| result.report.disposition != HighlightDisposition.rawDisabled
			|| !exact(result.document, result.code, bashCode, 0)) {
		puts("FAIL explicit raw mode");
		return 1;
	}

	auto page = new Document;
	scope (exit)
		page.dispose();
	if (!page.initialize())
		return 1;
	static immutable titles = ["D / BetterC", "Bash", "C++", "JSON"];
	static immutable classes = [
		"language-d", "language-bash", "language-cpp", "language-json"
	];
	size_t totalSpans;
	foreach (i, language; classes) {
		NodeId id;
		if (!addBlock(page, titles[i], language, codes[i], id))
			return 1;
		HighlightReport applied;
		if (!applyHighlight(page, id, session, applied)
				|| !applied.highlighted || !applied.spanCount || !exact(page,
					id, codes[i], applied.spanCount)) {
			printf("FAIL apply block %zu status=%u\n", i, cast(uint) applied.disposition);
			return 1;
		}
		totalSpans += applied.spanCount;
	}
	NodeId raw;
	if (!addBlock(page, "Plain fallback", "language-unknown", "unchanged <raw> & data", raw))
		return 1;
	HighlightReport fallback;
	if (!applyHighlight(page, raw, session, fallback) || fallback.highlighted
			|| !exact(page, raw, "unchanged <raw> & data", 0)) {
		puts("FAIL apply raw fallback");
		return 1;
	}

	// The original block remains readable if the destination DOM cannot
	// allocate the detached highlighted subtree.
	auto limited = new Document;
	scope (exit)
		limited.dispose();
	DomLimits limits;
	limits.maxNodes = 6;
	if (!limited.initialize(limits))
		return 1;
	NodeId cramped;
	if (!addBlock(limited, "Bounded", "language-d", dCode, cramped))
		return 1;
	if (!applyHighlight(limited, cramped, session, fallback)
			|| fallback.disposition != HighlightDisposition.rawLimit
			|| !exact(limited, cramped, dCode, 0)) {
		puts("FAIL staged raw fallback on DOM limit");
		return 1;
	}

	StyleSheet palette;
	scope (exit)
		palette = null;
	CssDiagnostic css;
	if (!parseHighlightPalette(palette, css)) {
		printf("FAIL palette css=%u\n", cast(uint) css.problem);
		return 1;
	}
	size_t knownTokens;
	for (auto at = page.root; at; at = page.nextInTree(at)) {
		if (!asciiEqual(page.name(at), "span"))
			continue;
		auto cls = page.attribute(at, "class");
		const(char)[] expect;
		if (cls == "hljs-keyword")
			expect = "#000000";
		else if (cls == "hljs-comment")
			expect = "#777777";
		else if (cls == "hljs-number")
			expect = "#383838";
		else if (cls == "hljs-string")
			expect = "#555555";
		else
			continue;
		CascadedStyle style;
		scope (exit)
			style.dispose();
		const(char)[] value;
		if (!cascade(page, at, palette, style, css) || !style.get("color",
				value) || !byteEqual(value, expect)) {
			puts("FAIL token palette cascade");
			return 1;
		}
		++knownTokens;
	}
	GraySurface surface;
	if (!surface.create(1404, 1872))
		return 1;
	LayoutOptions options;
	options.margin = 48;
	options.baseFontSize = 26;
	LayoutResult layout;
	if (!layoutDocument(page, palette, surface, mono, layout, options, &mono)
			|| layout.missingMonoFont || layout.unsupportedProperties || layout.unsupportedValues
			|| knownTokens < 10 || layout.glyphs < 250 || !surface.writePng(argv[3])) {
		printf("FAIL code layout err=%u tokens=%zu shade-props=%zu/%zu glyphs=%zu height=%u\n",
				cast(uint) layout.error, knownTokens,
				layout.unsupportedProperties, layout.unsupportedValues,
				layout.glyphs, layout.contentHeight);
		return 1;
	}
	const ink = surface.pixels.count!((p) => p < 128);
	const comments = surface.pixels.count!((p) => p == 119);
	if (ink < 1000 || comments < 100) {
		printf("FAIL grayscale ink=%zu comments=%zu\n", ink, comments);
		return 1;
	}
	rusage usage;
	getrusage(RUSAGE_SELF, &usage);
	printf("PASS actual highlight.js -> native DOM/cascade/JetBrains Mono raster spans=%zu recognized tokens=%zu glyphs=%zu total_ms=%.3f peak_rss_kib=%ld\n",
			totalSpans, knownTokens, layout.glyphs, now() - start, usage.ru_maxrss);
	return 0;
}

int main(string[] args)
{
	import std.string : toStringz;

	auto argv = new char*[args.length + 1];
	foreach (i, arg; args)
		argv[i] = cast(char*) arg.toStringz();
	return run(cast(int) args.length, argv.ptr);
}
