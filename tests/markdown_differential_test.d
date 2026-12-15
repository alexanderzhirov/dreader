/// Exact output oracle for the independent D parser. MD4C is used only as
/// the existing reader's behaviour reference, not as a parsing fallback.
module markdown_differential_test;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;

import reader.markdown;
import reader.markdown.parser : parseMarkdownReference;
import reader.markdown.native.parser : parseMarkdownNative;
import core.stdc.stdio : printf, fopen, fclose, fseek, ftell, fread, fwrite, SEEK_END, SEEK_SET;
import core.stdc.stdlib : malloc, free, getenv;
import core.stdc.string : strlen;
import core.sys.posix.sys.stat : mkdir;
import std.algorithm.comparison : min;

nothrow:

private const(char)[] text(const(char)* p)
{
	return p is null ? null : p[0 .. strlen(p)];
}

private void snippet(const(char)[] s, size_t offset)
{
	const begin = offset > 25 ? offset - 25 : 0;
	const end = min(s.length, offset + 100);
	foreach (c; s[begin .. end]) {
		if (c == '\n')
			printf("\\n");
		else if (c == '\r')
			printf("\\r");
		else if (c == '\t')
			printf("\\t");
		else if (c >= ' ' || cast(ubyte) c >= 128)
			printf("%c", c);
		else
			printf("\\x%02x", cast(uint) cast(ubyte) c);
	}
}

private bool sameBytes(const(char)[] a, const(char)[] b, const(char)* label, size_t index)
{
	if (a == b)
		return true;
	size_t i;
	while (i < a.length && i < b.length && a[i] == b[i])
		++i;
	printf("DIFF %s index=%zu pos=%zu old_len=%zu new_len=%zu\n old: ", label,
			index, i, a.length, b.length);
	snippet(a, i);
	printf("\n new: ");
	snippet(b, i);
	printf("\n");
	return false;
}

private bool equalModel(const ref Document a, const ref Document b)
{
	bool ok = true;
	if (a.sectionCount != b.sectionCount || a.headingCount != b.headingCount
			|| a.diagramCount != b.diagramCount || a.chartCount != b.chartCount
			|| a.mathCount != b.mathCount || a.highlightCount != b.highlightCount
			|| a.inlineMathCount != b.inlineMathCount || a.drawioCount != b.drawioCount
			|| a.contentHash != b.contentHash || a.sourceBytes != b.sourceBytes) {
		printf("DIFF model sections=%zu/%zu headings=%zu/%zu mermaid=%zu/%zu charts=%zu/%zu math=%zu/%zu highlight=%zu/%zu inline=%zu/%zu drawio=%zu/%zu\n",
				a.sectionCount, b.sectionCount, a.headingCount, b.headingCount,
				a.diagramCount, b.diagramCount, a.chartCount, b.chartCount,
				a.mathCount, b.mathCount, a.highlightCount, b.highlightCount,
				a.inlineMathCount, b.inlineMathCount, a.drawioCount, b.drawioCount);
		ok = false;
	}
	foreach (i; 0 .. min(a.sectionCount, b.sectionCount)) {
		const ref x = a.sections[i];
		const ref y = b.sections[i];
		if (!sameBytes(text(x.title), text(y.title), "section title", i))
			ok = false;
		if (!sameBytes(x.html[0 .. x.htmlLength], y.html[0 .. y.htmlLength], "section HTML", i))
			ok = false;
		if (x.firstHeading != y.firstHeading || x.headingCount != y.headingCount
				|| x.diagramCount != y.diagramCount || x.chartCount != y.chartCount
				|| x.mathCount != y.mathCount || x.highlightCount != y.highlightCount
				|| x.inlineMathCount != y.inlineMathCount || x.drawioCount != y.drawioCount) {
			printf("DIFF section counters index=%zu\n", i);
			ok = false;
		}
	}
	foreach (i; 0 .. min(a.headingCount, b.headingCount)) {
		const ref x = a.headings[i];
		const ref y = b.headings[i];
		if (!sameBytes(text(x.title), text(y.title), "heading title", i))
			ok = false;
		if (!sameBytes(text(x.id), text(y.id), "heading id", i))
			ok = false;
		if (x.sectionIndex != y.sectionIndex || x.level != y.level) {
			printf("DIFF heading geometry index=%zu\n", i);
			ok = false;
		}
	}
	return ok;
}

private bool check(const(char)[] input, const(char)* name)
{
	Document a, b;
	scope (exit) {
		destroyDocument(a);
		destroyDocument(b);
	}
	printf("CASE %s bytes=%zu\n", name, input.length);
	if (!parseMarkdownReference(input, a)) {
		printf("FAIL reference %s\n", markdownError());
		return false;
	}
	if (!parseMarkdownNative(input, b)) {
		printf("FAIL native %s\n", markdownError());
		return false;
	}
	const ok = equalModel(a, b);
	printf("%s %s sections=%zu headings=%zu\n", ok ? "PASS".ptr : "FAIL".ptr,
			name, b.sectionCount, b.headingCount);
	return ok;
}

private struct Example {
	const(char)* name;
	const(char)[] input;
}

private immutable Example[] cases = [
	Example("empty", ""), Example("bom", "\xEF\xBB\xBF# Title\n"),
	Example("paragraph-breaks",
			"  alpha  \n  beta\nline\\\nbreak\n\n  next  \n"),
	Example("atx-setext",
			"# X #\n###  Y ##\n\nSetext\n======\n\nSub *heading*\n---\n\n---\n"),
	Example("quotes", "> one\n> next\n>\n> ## nested\n> > deep\n\nplain\n"),
	Example("list-tight",
			"- a\n- b\n  - c\n  - d\n- e\n\n3. x\n4. y\n"),
	Example("list-loose", "* first\n\n  paragraph two\n\n* second\n\nplain\n"),
	Example("list-blocks",
			"1. [x] one\n2. [ ] two\n   > quote\n   >\n   > text\n\n4. next\n"),
	Example("list-lazy", "- alpha\nlazy line\n  continuation\n\n    code?\n\n- beta\n"),
	Example("quote-lazy", "> line\nlazy continuation\n> later\n\nplain\n"),
	Example("fences", "  ~~~~mermaid info\n  graph TD\n    A --> B\n  ~~~~\n\n```D\n\tint x;\n\n```\n"),
	Example("code-indent",
			"    code\n    spaced\n\n    next\n\npara\n"),
	Example("code-spans", " `x < y` ``foo ` bar`` ` all ` `  ` `a\nb`\n"),
	Example("emphasis", "*em* **strong** ***both*** a_b_c _x_ __y__ **a *b* c** ~~deleted~~\n"),
	Example("emphasis-delims", "a***b***c *a **b** c* a_b_c _a_b_ intraword*star*yes ~~t~~ ~one~\n"),
	Example("escapes", "\\*plain\\* \\_x\\_ \\&amp; &copy; &NotEqualTilde; &#x1F600; &#0;\n"),
	Example("links", "[a](foo.md 'title') [b](<foo bar.md>) ![**alt**](img.png \"title\")\n"),
	Example("references", "[first][ref] [label][] [ref] ![alt][pic]\n\n[ref]: folder/a.md \"title\"\n[label]: #heading\n[pic]: image.png\n"),
	Example("reference-normalization",
			"[A B][a   b] [CASE] [missing]\n\n[A B]: <doc.md>\n[case]: nested/x.md\n"),
	Example("autolinks", "<https://example.invalid/path> <user@example.invalid> https://example.invalid/a. www.example.invalid, x@example.invalid\n"),
	Example("raw-html", "<div>literal</div>\n\n<script>x & y</script>\n"),
	Example("url-policy",
			"[p](../x) [q](%2e%2e/x) [r](file:///tmp/x) [s](javascript&#58;alert%281%29) ![u](https://example.invalid/u)\n"),
	Example("table", "| left | center | right |\n|:---|:---:|---:|\n| **a** | `b` | $x$ |\n| missing |\n"),
	Example("table-escaped", "a \\| b | c\n---|---\nx \\| y | z\n"),
	Example("math", "Inline $x < y$ and $$z > 0$$.\n\n$$\n\\frac{a}{b} < x\n$$\n\n**$$a+b$$**\n"),
	Example("line-endings", "## A\r\nparagraph\r\nnext\r\n\r\n```\r\ncode\r\n```\r\n"),
	Example("null-char", "A\0B\n[link](file\0.md)\n"),
	Example("fence-no-final-newline", "```text\ncontent"),
	Example("nested-fence", "> - item\n>   ```sh\n>   echo ok\n>   ```\n"),
];

private bool checkFile(const(char)* path)
{
	auto f = fopen(path, "rb");
	if (f is null) {
		printf("FAIL cannot open %s\n", path);
		return false;
	}
	scope (exit)
		fclose(f);
	if (fseek(f, 0, SEEK_END))
		return false;
	auto n = ftell(f);
	if (n < 0 || cast(ulong) n > maxMarkdownBytes || fseek(f, 0, SEEK_SET))
		return false;
	auto data = cast(char*) malloc(cast(size_t) n + 1);
	if (data is null)
		return false;
	scope (exit)
		free(data);
	if (fread(data, 1, cast(size_t) n, f) != cast(size_t) n)
		return false;
	return check(data[0 .. cast(size_t) n], path);
}

private int applicationMain(int argc, char** argv)
{
	size_t pass, failed;
	foreach (ref const c; cases) {
		if (check(c.input, c.name))
			++pass;
		else
			++failed;
	}
	foreach (i; 1 .. argc) {
		if (checkFile(argv[i]))
			++pass;
		else
			++failed;
	}
	printf("DIFFERENTIAL_RESULT passed=%zu failed=%zu\n", pass, failed);
	return failed ? 1 : 0;
}
