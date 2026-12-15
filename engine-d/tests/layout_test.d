module layout_test;

import pbengine.dom;
import pbengine.html;
import pbengine.css;
import pbengine.surface;
import pbengine.font;
import pbengine.layout;
import core.stdc.stdio : printf, puts;
import std.algorithm.searching : any, count;
import std.algorithm.comparison : equal, max;

/// Rows of column `x` whose pixel is exactly the code frame shade.
private size_t frameRows(const ref GraySurface s, uint x)
{
	size_t rows;
	foreach (y; 0 .. s.height)
		if (s.pixels[cast(size_t) y * s.width + x] == 0xb4)
			++rows;
	return rows;
}
/// A light frame (shade 0xb4) surrounds code blocks at the content edges,
/// with white inner padding before the code; paragraphs have none; a code
/// block taller than the viewport shows both sides across the whole view.
private bool codeFrame(ref Font regular, ref Font mono)
{
	Document doc;
	scope (exit)
		doc = null;
	StyleSheet sheet;
	scope (exit)
		sheet = null;
	HtmlDiagnostic hd;
	CssDiagnostic cd;
	GraySurface page;
	if (!page.create(600, 400) || !parseStylesheet("", sheet, cd))
		return false;
	LayoutOptions options;
	options.margin = 40;
	options.baseFontSize = 30;
	LayoutResult result;
	enum left = 40u, right = 559u, pad = 10u;
	if (!parseHtml("<p>до</p><pre>line one\nline two</pre><p>после</p>", doc,
			hd) || !layoutDocument(doc, sheet, page, regular, result, options, &mono)) {
		puts("FAIL code frame layout");
		return false;
	}
	const sides = frameRows(page, left), other = frameRows(page, right);
	size_t paddingInk;
	foreach (y; 0 .. page.height) {
		const row = cast(size_t) y * page.width;
		// Side rows only: the top and bottom border rows cross the padding.
		if (page.pixels[row + left] != 0xb4 || page.pixels[row + left + 1] == 0xb4)
			continue;
		foreach (x; left + 1 .. left + pad)
			if (page.pixels[row + x] != 255)
				++paddingInk;
	}
	if (sides < 60 || other != sides || paddingInk) {
		printf("FAIL code frame sides=%zu/%zu padding_ink=%zu\n", sides, other, paddingInk);
		return false;
	}
	if (!parseHtml("<p>только текст без кода</p>", doc, hd)
			|| !layoutDocument(doc, sheet, page, regular, result, options, &mono)
			|| frameRows(page, left)) {
		puts("FAIL code frame on a paragraph");
		return false;
	}
	string code = "<pre>";
	foreach (i; 0 .. 40)
		code ~= "строка кода\n";
	options.scrollY = 300;
	if (!parseHtml(code ~ "</pre>", doc, hd) || !layoutDocument(doc, sheet,
			page, regular, result, options, &mono) || frameRows(page,
			left) != page.height || frameRows(page, right) != page.height) {
		printf("FAIL code frame across the viewport %zu/%zu\n", frameRows(page,
				left), frameRows(page, right));
		return false;
	}
	puts("PASS code blocks are framed with inner padding");
	return true;
}

/// Rows with ink grouped into bands separated by blank rows.
private uint[2][] inkBands(const ref GraySurface s)
{
	uint[2][] bands;
	bool open;
	foreach (y; 0 .. s.height) {
		const row = s.pixels[cast(size_t) y * s.width .. cast(size_t)(y + 1) * s.width];
		const inked = row.any!((p) => p < 200);
		if (inked && !open)
			bands ~= [y, y];
		if (inked)
			bands[$ - 1][1] = y;
		open = inked;
	}
	return bands;
}

/// First columns of the ink runs in one band, left to right.
private uint[] inkRuns(const ref GraySurface s, uint[2] band)
{
	uint[] starts;
	bool open;
	foreach (x; 0 .. s.width) {
		bool inked;
		foreach (y; band[0] .. band[1] + 1)
			inked = inked || s.pixels[cast(size_t) y * s.width + x] < 200;
		if (inked && !open)
			starts ~= x;
		open = inked;
	}
	return starts;
}

/// Last ink column of one band.
private uint inkRight(const ref GraySurface s, uint[2] band)
{
	uint last;
	foreach (y; band[0] .. band[1] + 1)
		foreach (x; 0 .. s.width)
			if (s.pixels[cast(size_t) y * s.width + x] < 200)
				last = max(last, x);
	return last;
}

/// List markers hang left of their item's text, on its first line: a
/// wrapped line starts under the text, numbers of different widths keep
/// the text in one column, an item made of paragraphs looks like a plain
/// one, nested markers share the line and an empty item keeps its marker.
private bool listMarkers(ref Font regular, ref Font mono)
{
	Document doc;
	scope (exit)
		doc = null;
	StyleSheet sheet;
	scope (exit)
		sheet = null;
	HtmlDiagnostic hd;
	CssDiagnostic cd;
	GraySurface page, other;
	if (!page.create(600, 400) || !other.create(600, 400)
			|| !parseStylesheet("p { margin-top: 0; margin-bottom: 0 }", sheet, cd))
		return false;
	LayoutOptions options;
	options.margin = 40;
	options.baseFontSize = 30;
	LayoutResult result;
	bool render(string html, ref GraySurface target)
	{
		if (parseHtml(html, doc, hd) && layoutDocument(doc, sheet, target,
				regular, result, options, &mono))
			return true;
		printf("FAIL list layout %.*s\n", cast(int) html.length, html.ptr);
		return false;
	}

	string words = "<ul><li>";
	foreach (i; 0 .. 24)
		words ~= "ааа ";
	if (!render(words ~ "</li></ul>", page))
		return false;
	auto bands = inkBands(page);
	if (bands.length < 2)
		return false;
	const first = inkRuns(page, bands[0]), second = inkRuns(page, bands[1]);
	if (first.length < 2 || second[0] != first[1]) {
		printf("FAIL wrapped item line starts at %u, its text at %u\n", second[0], first[1]);
		return false;
	}

	if (!render("<ol start='9'><li>ааа</li><li>ааа</li></ol>", page))
		return false;
	bands = inkBands(page);
	if (bands.length != 2 || inkRight(page, bands[0]) != inkRight(page, bands[1])) {
		puts("FAIL items 9 and 10 do not share the text column");
		return false;
	}

	if (!render("<ul><li>один два</li><li>три</li></ul>", page)
			|| !render("<ul><li><p>один два</p></li><li><p>три</p></li></ul>", other))
		return false;
	if (!equal(page.pixels, other.pixels)) {
		printf("FAIL paragraph items differ from plain ones: bands %zu/%zu\n",
				inkBands(page).length, inkBands(other).length);
		return false;
	}

	if (!render("<ul><li><ul><li>ааа</li></ul></li></ul>", page) || inkBands(page).length != 1) {
		puts("FAIL nested markers are not on one line");
		return false;
	}
	if (!render("<ul><li></li><li>ааа</li></ul>", page) || inkBands(page).length != 2) {
		puts("FAIL an empty item lost its marker");
		return false;
	}
	puts("PASS list markers hang beside the first line of their item");
	return true;
}

private int run(int argc, char** argv)
{

	if (argc != 4) {
		puts("usage: layout_test REGULAR.ttf MONO.ttf OUTPUT.png");
		return 2;
	}
	Font regular, mono;
	if (!regular.open(argv[1], 30) || !mono.open(argv[2], 30)) {
		puts("FAIL open fonts");
		return 1;
	}
	Document doc;
	scope (exit)
		doc = null;
	HtmlDiagnostic hd;
	StyleSheet sheet;
	scope (exit)
		sheet = null;
	CssDiagnostic cd;
	GraySurface surface;
	if (!surface.create(1404, 1872)) {
		puts("FAIL surface");
		return 1;
	}

	// No external assets or scripts; CSS is a separately parsed local source.
	enum string html = "<!doctype html><html><head><title>Скрытый заголовок</title></head><body>" ~ "<h1>PB740 · собственный D-движок</h1>" ~ "<p class='note'>Настоящее дерево HTML, CSS-каскад и растеризация текста. " ~ "<span class='accent'>Кириллица и Unicode</span>.<br>Локальный просмотр без сети.</p>" ~ "<h2>Блок кода</h2><pre><code>const format = \"HTML\";\nconst output = \"PNG\";\n  // JetBrains Mono</code></pre>" ~ "<h2>Поток текста</h2><p>Документ разделяется на строки с учётом ширины области чтения, " ~ "слова переносятся на следующую строку. Вложенные элементы сохраняют цвет и размер шрифта.</p>" ~ "<ul><li>HTML tokenizer и DOM</li><li>Авторский CSS-каскад</li><li>Серый bitmap через FreeType</li></ul>" ~ "<hr><p>Проверка общего block-flow пройдена.</p>" ~ "<p class='hidden'>Этот текст не должен быть виден.</p></body></html>";
	enum string css = "body { font-size: 34px; color: #111; } "
		~ "h1 { font-size: 54px; margin-top: 24px; margin-bottom: 32px; } "
		~ "h2 { font-size: 40px; margin-top: 24px; margin-bottom: 12px; } "
		~ "p.note { margin-bottom:20px; } .note > .accent { color:#777; font-size:38px; } "
		~ "pre { margin-left:24px; margin-bottom:24px; white-space:pre-wrap; } "
		~ "ul { margin-left:40px; } #unused { color:red; } .hidden { display:none; }";
	if (!parseHtml(html, doc, hd)) {
		printf("FAIL HTML code=%u offset=%zu\n", cast(uint) hd.error, hd.offset);
		return 1;
	}
	if (!parseStylesheet(css, sheet, cd)) {
		printf("FAIL CSS offset=%zu\n", cd.byteOffset);
		return 1;
	}
	LayoutOptions options;
	options.margin = 64;
	options.baseFontSize = 34;
	LayoutResult result;
	if (!layoutDocument(doc, sheet, surface, regular, result, options, &mono)) {
		printf("FAIL layout error=%u node=%u css=%u\n", cast(uint) result.error,
				result.errorNode, cast(uint) result.css.problem);
		return 1;
	}
	const ink = surface.pixels.count!((p) => p < 128);
	const grayInk = surface.pixels.count!((p) => p == 119);
	if (ink < 10_000 || grayInk < 10 || result.lines < 14 || result.glyphs < 200
			|| result.blocks < 10 || result.contentHeight < 600
			|| result.contentHeight > surface.height || result.clippedLines
			|| result.unsupportedElements || result.unsupportedProperties || result.unsupportedValues
			|| result.missingMonoFont || !result.ignoredNonVisual || !surface.writePng(argv[3])) {
		printf("FAIL render checks ink=%zu grayInk=%zu glyphs=%zu lines=%zu blocks=%zu height=%u "
				~ "unknownElements=%zu properties=%zu values=%zu missingMono=%zu clipped=%zu\n",
				ink, grayInk, result.glyphs, result.lines,
				result.blocks, result.contentHeight, result.unsupportedElements, result.unsupportedProperties,
				result.unsupportedValues, result.missingMonoFont, result.clippedLines);
		return 1;
	}
	printf("PASS native D HTML/CSS block flow nodes=%zu lines=%zu glyphs=%zu blocks=%zu height=%u ink=%zu\n",
			doc.nodeCount, result.lines, result.glyphs, result.blocks, result.contentHeight, ink);

	// Explicit unsupported values/properties/elements; script text is never
	// executed or rendered. Image alt is a real text fallback.
	if (!parseHtml("<p>Текст</p><svg>Unsupported SVG</svg><img src=x alt='alt'><script>inert()</script>"
			~ "<p>Продолжение</p>", doc, hd)
			|| !parseStylesheet("p{display:flex;color:var(--value);position:absolute}",
				sheet, cd) || !layoutDocument(doc, sheet, surface, regular, result, options, &mono)
			|| result.unsupportedElements != 2 || result.unsupportedProperties != 2
			|| result.unsupportedValues != 4 || result.ignoredNonVisual != 1) {
		puts("FAIL unsupported diagnostics");
		return 1;
	}

	// White-space collapses across DOM inline boundaries; scrolling does
	// not alter the layout height or logical glyph count.
	GraySurface another;
	if (!surface.create(300, 100) || !another.create(300, 100))
		return 1;
	options.margin = 8;
	options.baseFontSize = 24;
	LayoutResult compact;
	if (!parseStylesheet("", sheet, cd) || !parseHtml("<p>a   <span>b</span> c</p>",
			doc, hd) || !layoutDocument(doc, sheet, surface, regular, compact, options,
			&mono) || !parseHtml("<p>a b c</p>", doc, hd) || !layoutDocument(doc,
			sheet, another, regular, result, options, &mono) || compact.glyphs != 5
			|| result.glyphs != 5 || !equal(surface.pixels, another.pixels)) {
		puts("FAIL inline whitespace");
		return 1;
	}
	if (!parseHtml("<p>один два три четыре пять шесть семь восемь девять десять одиннадцать " ~ "двенадцать тринадцать четырнадцать пятнадцать шестнадцать</p>",
			doc, hd) || !layoutDocument(doc, sheet, surface, regular, result,
			options, &mono) || result.lines < 4 || result.clippedLines == 0) {
		puts("FAIL wrap/clipping");
		return 1;
	}
	const total = result.contentHeight, logical = result.glyphs;
	options.scrollY = 70;
	if (!layoutDocument(doc, sheet, another, regular, result, options,
			&mono) || result.contentHeight != total || result.glyphs != logical
			|| equal(surface.pixels, another.pixels)) {
		puts("FAIL scrolling flow");
		return 1;
	}
	puts("PASS native D inline collapse, scroll clipping and unsupported diagnostics");
	if (!codeFrame(regular, mono) || !listMarkers(regular, mono))
		return 1;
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
