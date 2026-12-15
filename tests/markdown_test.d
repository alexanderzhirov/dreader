module markdown_test;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;

import reader.markdown;
import core.stdc.stdio : printf, puts;
import core.stdc.string : strlen;
import std.algorithm.searching : canFind;

nothrow:

private const(char)[] text(const(char)* p)
{
	return p is null ? null : p[0 .. strlen(p)];
}

private bool has(const(char)[] haystack, const(char)[] needle)
{
	return (cast(const(ubyte)[]) haystack).canFind(cast(const(ubyte)[]) needle);
}

private bool hasId(const ref Document doc, const(char)[] id)
{
	foreach (const ref heading; doc.headings[0 .. doc.headingCount])
		if (text(heading.id) == id)
			return true;
	return false;
}

private void structure(const ref Document doc)
{
	size_t diagrams, headings, charts, maths, highlights, inlineMath;
	foreach (index, const ref section; doc.sections[0 .. doc.sectionCount]) {
		assert(section.html !is null && section.title !is null);
		assert(section.htmlLength == strlen(section.html));
		assert(section.firstHeading == headings);
		headings += section.headingCount;
		diagrams += section.diagramCount;
		charts += section.chartCount;
		maths += section.mathCount;
		highlights += section.highlightCount;
		inlineMath += section.inlineMathCount;
		foreach (const ref h; doc.headings[section.firstHeading .. headings]) {
			assert(h.sectionIndex == index);
			assert(h.title !is null && h.id !is null);
			assert(h.level > 0 && h.level <= 6);
			// Every indexed heading corresponds to an actual HTML id
			assert(has(text(section.html), text(h.id)));
		}
	}
	assert(headings == doc.headingCount);
	assert(diagrams == doc.diagramCount);
	assert(charts == doc.chartCount && maths == doc.mathCount);
	assert(highlights == doc.highlightCount && inlineMath == doc.inlineMathCount);
}

private void basic()
{
	Document doc;
	scope (exit)
		destroyDocument(doc);
	const(char)[] markdown = q"END
# Русский &amp; **заголовок**!
## 0. Шпаргалка
[вверх](#русский--заголовок) [guide](nested/book.md)
A *b* **c** ~~deleted~~ and `x < y` &lt; &#x1F600;.
### Вложенный
> **quote**
>
> ## внутри цитаты
> text

- [x] done
- [ ] pending
  - nested

4. numbered

| a | b |
|---|---:|
| c | d |

---

```mermaid
graph TD
 A["<script>"] --> B & C
```

```bash
printf "<b>%s</b>"
```

![**картинка**](images/diagram.png "local &quot;image&quot;")
![remote](https://example.invalid/image.png)
[bad](javascript&#58;alert%281%29)
[bad](../outside)
[bad](%2e%2e/outside)
[bad](%2F%2Fexample.invalid/a)
[bad](file:///etc/passwd)
<script>not JavaScript</script>

## 0. Шпаргалка
## 0. Шпаргалка
## 0. Шпаргалка-1
## 0. Шпаргалка
END";
	assert(parseMarkdown(markdown, doc));
	assert(doc.sectionCount == 6 && doc.headingCount == 8 && doc.diagramCount == 1);
	assert(doc.highlightCount == 1 && !doc.chartCount && !doc.mathCount && !doc.inlineMathCount);
	structure(doc);
	assert(text(doc.headings[0].title) == "Русский & заголовок!");
	assert(text(doc.headings[0].id) == "русский--заголовок");
	assert(text(doc.headings[1].id) == "0-шпаргалка");
	assert(text(doc.headings[2].id) == "вложенный");
	assert(text(doc.headings[3].id) == "внутри-цитаты");
	assert(text(doc.headings[4].id) == "0-шпаргалка-1");
	assert(text(doc.headings[5].id) == "0-шпаргалка-2");
	assert(text(doc.headings[6].id) == "0-шпаргалка-1-1");
	assert(text(doc.headings[7].id) == "0-шпаргалка-3");

	const html = text(doc.sections[1].html);
	assert(has(html, "<a href=\"#русский--заголовок\">"));
	assert(has(html, "<a href=\"nested/book.md\">"));
	assert(has(html, "<em>b</em>"));
	assert(has(html, "<strong>c</strong>"));
	assert(has(html, "<del>deleted</del>"));
	assert(has(html, "<code>x &lt; y</code>"));
	assert(has(html, "😀"));
	assert(has(html, "<blockquote>"));
	assert(has(html, "<span class=\"task-check\">■</span>"));
	assert(has(html, "<span class=\"task-check\">□</span>"));
	assert(has(html, "<ol start=\"4\">"));
	assert(has(html, "<table>"));
	assert(has(html, "style=\"text-align:right\""));
	assert(has(html, "<hr>"));
	assert(has(html, "<pre data-pb740-mermaid data-pb740-reserve-height=\"320\">"));
	assert(has(html, "A[&quot;&lt;script&gt;&quot;] --&gt; B &amp; C"));
	assert(has(html, "<pre data-pb740-highlight><code class=\"language-bash\">printf"));
	assert(has(html,
			"<img src=\"images/diagram.png\" alt=\"картинка\" title=\"local &quot;image&quot;\">"));
	assert(has(html, "<span class=\"blocked-image\">remote</span>"));
	assert(has(html, "<a class=\"blocked-link\">bad</a>"));
	assert(!has(html, "<script>"));
	assert(!has(html, "href=\"javascript"));
	assert(!has(html, "href=\"../"));
	assert(!has(html, "href=\"%2e"));
	assert(!has(html, "href=\"%2F"));
	assert(!has(html, "href=\"file:"));
	assert(!has(html, "src=\"https:"));
	assert(has(html, "&lt;script&gt;not JavaScript&lt;/script&gt;"));

	const hash = doc.contentHash;
	const sectionPtr = doc.sections;
	char[2] invalid = [cast(char) 0xC0, cast(char) 0x80];
	assert(!parseMarkdown(invalid, doc));
	assert(doc.contentHash == hash && doc.sections == sectionPtr && doc.sectionCount == 6);
	assert(markdownError() !is null);
	assert(!loadMarkdown("not-absolute", doc));
	assert(doc.sections == sectionPtr);
	assert(parseMarkdown(markdown, doc) && doc.contentHash == hash);
	structure(doc);
	// Empty document and UTF8 BOM are legal.
	assert(parseMarkdown(null, doc));
	assert(doc.sectionCount == 1 && doc.headingCount == 0 && doc.sections[0].htmlLength == 0);
	assert(parseMarkdown("\xEF\xBB\xBF# X\n", doc));
	assert(doc.headingCount == 1 && text(doc.headings[0].id) == "x");
	puts("PASS Markdown model / GFM / Unicode anchors / local URL policy / transactional ownership");
}

private void media()
{
	Document doc;
	scope (exit)
		destroyDocument(doc);
	// "\frac" spells the form feed byte this input has always had; a raw
	// form feed inside the heredoc would not survive dfmt.
	const source = q"MD
# Media

```chart
{"label":"<tag> & raw","data":[1,2]}
```

~~~CHARTJS
{"type":"bar"}
~~~

```math
x < y & 	ext{Unicode Привет}
```

```latex
MD" ~ "\frac{1}{2}\n" ~ q"MD
```

```KaTeX
a = b
```

$$
MD" ~ "\frac{a}{b} < x\n" ~ q"MD
$$

Inline $a < b$ and display $$z > 0$$ mixed.

$$ x+y $$

**$$a+b$$**

| Formula |
|---|
| $$x+y$$ |

# Code

```D
int x=1;
```

```c++
std::vector<int> x;
```

```unknown-language
raw fallback later
```

```nohighlight
not highlighted
```

```text
plain text
```

```plaintext
raw
```

```
unspecified
```

    indented code

```mermaid
graph TD
A --> B
```
MD";
	assert(parseMarkdown(source, doc));
	structure(doc);
	assert(doc.sectionCount == 2 && doc.chartCount == 2 && doc.mathCount == 5
			&& doc.inlineMathCount == 4 && doc.highlightCount == 3 && doc.diagramCount == 1);
	assert(doc.sections[0].chartCount == 2 && doc.sections[0].mathCount == 5
			&& doc.sections[0].inlineMathCount == 4);
	assert(doc.sections[1].highlightCount == 3 && doc.sections[1].diagramCount == 1);
	const html = text(doc.sections[0].html), code = text(doc.sections[1].html);
	assert(has(html, "<pre data-pb740-chart>{&quot;label&quot;:&quot;&lt;tag&gt; &amp; raw&quot;"));
	assert(has(html, "<pre data-pb740-chart>{&quot;type&quot;:&quot;bar&quot;}"));
	assert(has(html, "<pre data-pb740-math>x &lt; y &amp; \text{Unicode Привет}"));
	assert(has(html, "<pre data-pb740-math> \frac{a}{b} &lt; x </pre>"));
	assert(has(html, "<pre data-pb740-math> x+y </pre>"));
	assert(has(html, "<p>Inline <code data-pb740-math-inline>a &lt; b</code> and display <code data-pb740-math-inline data-pb740-math-display>z &gt; 0</code> mixed.</p>"));
	assert(has(html,
			"<strong><code data-pb740-math-inline data-pb740-math-display>a+b</code></strong>"));
	assert(has(html, "<td><code data-pb740-math-inline data-pb740-math-display>x+y</code></td>"));
	assert(!has(html, "<p><pre") && !has(html, "<strong><pre") && !has(html, "<td><pre"));
	assert(has(code, "<pre data-pb740-highlight><code class=\"language-D\">int x=1;"));
	assert(has(code,
			"<pre data-pb740-highlight><code class=\"language-c++\">std::vector&lt;int&gt;"));
	assert(has(code, "<pre data-pb740-highlight><code class=\"language-unknown-language\">"));
	assert(has(code, "<pre><code class=\"language-nohighlight\">not highlighted"));
	assert(has(code, "<pre><code class=\"language-text\">plain text"));
	assert(has(code, "<pre><code class=\"language-plaintext\">raw"));
	assert(has(code, "<pre><code>unspecified") && has(code, "<pre><code>indented code"));
	assert(has(code, "<pre data-pb740-mermaid data-pb740-reserve-height=\"320\">graph TD"));
	assert(!has(html, "<tag>"));
	puts("PASS Markdown media markers / counts / display versus inline math / plain fence policy");
}

private void guide(const(char)* filename)
{
	Document doc;
	scope (exit)
		destroyDocument(doc);
	assert(loadMarkdown(filename, doc));
	structure(doc);
	printf(
			"guide bytes=%zu sections=%zu headings=%zu diagrams=%zu charts=%zu math=%zu highlight=%zu inline-math=%zu\n",
			doc.sourceBytes, doc.sectionCount, doc.headingCount,
			doc.diagramCount, doc.chartCount, doc.mathCount,
			doc.highlightCount, doc.inlineMathCount);
	assert(doc.sectionCount == 19 && doc.headingCount == 95 && doc.diagramCount == 24);
	static immutable anchors = [
		"0-шпаргалка", "1-что-такое-initrd-и-initramfs",
		"2-место-initramfs-в-процессе-загрузки",
		"3-формат-образа", "4-архитектура-initramfs-tools",
		"5-конфигурация",
		"6-update-initramfs-жизненный-цикл-образа",
		"7-mkinitramfs-как-собирается-образ",
		"8-hook-скрипты-этап-сборки",
		"9-init-и-boot-скрипты-этап-загрузки",
		"10-параметры-командной-строки-ядра",
		"11-отладка-и-диагностика",
		"12-практические-сценарии",
		"13-инструменты-из-этого-руководства",
		"14-типовые-ошибки-и-их-решение",
		"15-initramfs-tools-и-dracut", "16-справочник"
	];
	foreach (anchor; anchors) {
		if (!hasId(doc, anchor))
			printf("missing: %.*s\n", cast(int) anchor.length, anchor.ptr);
		assert(hasId(doc, anchor));
	}
	puts("PASS real initramfs guide (parse-only), TOC anchors and all Mermaid fences");
}

private void nativeBoundaries()
{
	Document doc;
	scope (exit)
		destroyDocument(doc);
	// Native behavior fixes two reference quirks: an implicitly closed
	// container cannot swallow an outer fence; a sibling task after a
	// nested quote is still a task.
	assert(parseMarkdown("> ```\n```md\ntext\n", doc));
	const html = text(doc.sections[0].html);
	assert(has(html, "</blockquote>\n<pre data-pb740-highlight><code class=\"language-md\">text"));
	assert(doc.highlightCount == 1);
	assert(parseMarkdown("- > quote\n- [x] text\n", doc));
	assert(has(text(doc.sections[0].html), "<span class=\"task-check\">■</span> text"));
	const sections = doc.sections, hash = doc.contentHash;
	char[133] deep;
	foreach (i; 0 .. 66) {
		deep[2 * i] = '>';
		deep[2 * i + 1] = ' ';
	}
	deep[$ - 1] = 'a';
	assert(!parseMarkdown(deep[], doc));
	assert(doc.sections == sections && doc.contentHash == hash && markdownError() !is null);
	puts("PASS native container limits / rollback / explicit reference-quirk corrections");
}

/// GitHub reader dialect: alerts, footnotes, hidden comments and the raw
/// HTML allowlist. The escape policy (MD4C reference) keeps all literal.
private void readerDialect()
{
	import reader.markdown.parser : parseMarkdownNative, HtmlPolicy;

	enum source = "# Дока\n\n> [!TIP]\n> Совет **важный**\n\n> [!note]\n> Заметка\n\n" ~ "> [!TIP] текст в строке\n\n> Обычная\n\nТекст[^a] и[^b] ещё[^a] и[^нет].\n\n" ~ "<!-- скрыто\nдва -->\n\nВидно <!-- нет --> x<sup>2</sup> H<sub>2</sub>O <kbd>E</kbd>\n\n" ~ "<details>\n<summary>Ответ</summary>\n\nвнутри\n\n</details>\n\n" ~ "[^b]: Вторая[^c].\n[^a]: Первая\n  строка два.\n[^c]: Третья.\n\n## Конец\n\nтекст\n";
	Document doc;
	scope (exit)
		destroyDocument(doc);
	assert(parseMarkdown(source, doc) && doc.sectionCount == 2);
	const a = text(doc.sections[0].html), b = text(doc.sections[1].html);
	assert(has(a, "<blockquote data-pb740-alert=\"tip\">\n<p><strong>Совет</strong></p>\n<p>Совет <strong>важный</strong></p>"));
	assert(has(a,
			"<blockquote data-pb740-alert=\"note\">\n<p><strong>Примечание</strong></p>"));
	// The marker must stand alone on the first line, as on GitHub.
	assert(has(a, "<blockquote>\n<p>[!TIP] текст в строке</p>")
			&& has(a, "<blockquote>\n<p>Обычная</p>"));
	// Numbers follow first references; undefined labels stay literal.
	assert(has(a, "Текст<sup><a href=\"#fn-1\" id=\"fnref-1\">1</a></sup> и<sup><a href=\"#fn-2\" id=\"fnref-2\">2</a></sup>"));
	assert(has(a, "ещё<sup><a href=\"#fn-1\">1</a></sup> и[^нет]."));
	assert(!has(a, "скрыто") && !has(a, "&lt;!--") && has(a,
			"Видно  x<sup>2</sup> H<sub>2</sub>O <kbd>E</kbd>"));
	assert(has(a, "<details>\n<summary>Ответ</summary>") && !has(a,
			"Первая") && !has(a, "[^b]:"));
	// Definitions are listed after the document (in its last section);
	// a footnote referenced only from another footnote is listed too.
	assert(has(b,
			"<ol class=\"footnotes\">\n<li id=\"fn-1\">Первая\nстрока два. <a href=\"#fnref-1\">"));
	assert(has(b, "<li id=\"fn-2\">Вторая<sup><a href=\"#fn-3\" id=\"fnref-3\">3</a></sup>."));
	assert(has(b, "<li id=\"fn-3\">Третья."));
	size_t section;
	assert(doc.anchorSection("fn-1", section) && section == 1);
	assert(doc.anchorSection("fnref-2", section) && section == 0);
	assert(doc.anchorSection("fnref-3", section) && section == 1);

	Document plain;
	scope (exit)
		destroyDocument(plain);
	assert(parseMarkdownNative(source, plain));
	const p = text(plain.sections[0].html);
	// Without the dialect `[^b]: …` is an ordinary CommonMark link
	// reference definition (as in MD4C); unknown labels stay literal.
	assert(has(p, "<p>[!TIP]\nСовет") && has(p, "[^нет]") && has(p, "&lt;!-- скрыто"));
	assert(!has(p, "data-pb740-alert") && !has(p, "<sup>") && !plain.anchorSections.length);
	puts("PASS reader dialect: GitHub alerts, footnotes, hidden comments, raw HTML allowlist");
}

/// Reader dialect: a list item's fence keeps program output pasted without
/// the item's indentation when its closing fence follows at item level.
private void listItemFences()
{
	import reader.markdown.parser : parseMarkdownNative;

	static string dialect(string source)
	{
		Document doc;
		scope (exit)
			destroyDocument(doc);
		assert(parseMarkdown(source, doc) && doc.sectionCount == 1);
		return text(doc.sections[0].html).idup;
	}

	static string commonMark(string source)
	{
		Document doc;
		scope (exit)
			destroyDocument(doc);
		assert(parseMarkdownNative(source, doc) && doc.sectionCount == 1);
		return text(doc.sections[0].html).idup;
	}

	enum pasted = "1. Счёт:\n\n   ```text\n  342 init\n 1066 hooks\n\n 1408 total\n   ```\n\n"
		~ "   Итог.\n\n2. Дальше\n";
	const a = dialect(pasted);
	assert(has(a, "<pre><code class=\"language-text\">  342 init\n 1066 hooks\n\n 1408 total\n</code></pre>\n<p>Итог.</p>\n</li>\n<li><p>Дальше</p>"),
			a);
	assert(!has(commonMark(pasted), "  342 init\n 1066"));

	// A nested item's fence: indentation present at each level is removed,
	// only the missing part stays as the line's own spaces.
	const nested = dialect("- A\n  - B\n    ```\n    x\n   y\n    ```\n  - C\n");
	assert(has(nested, "<pre><code>x\n y\n</code></pre>\n</li>\n<li>C</li>"), nested);
	// Inside a quote the explicit quote prefix still has to be present.
	const quoted = dialect("> 1. a\n>    ```\n>  x\n>    ```\n");
	assert(has(quoted, "<pre><code> x\n</code></pre>"), quoted);

	// Without a closing fence at item level, or when a list marker or
	// another fence loses the indentation first, CommonMark applies.
	foreach (source; [
		"1. Run:\n   ```sh\n   cmd\n2. Next\n   ```\n   x\n   ```\n",
		"- A\n  - B\n    ```\n    code\n  text in A\n  - C\n    ```\n    more\n    ```\n",
		"1. a\n   ```\n   x\n```\ny\n```\n", "1. a\n   ```\n   x\nпосле\n"
	])
		assert(dialect(source) == commonMark(source), source);
	puts("PASS reader dialect: list item fences keep unindented program output");
}

private int applicationMain(int argc, char** argv)
{
	basic();
	media();
	nativeBoundaries();
	readerDialect();
	listItemFences();
	if (argc > 1)
		guide(argv[1]);
	return 0;
}
