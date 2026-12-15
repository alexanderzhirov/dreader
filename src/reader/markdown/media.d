/// Reader-local marker contracts for deferred rendering; Markdown parsing
/// never executes code, TeX, chart data or a diagram library.
module reader.markdown.media;

import reader.markdown.text : asciiEqualsNoCase;

package:
@nogc nothrow:

enum CodeKind : ubyte {
	plain,
	highlight,
	mermaid,
	chart,
	math,
	drawio
}

enum inlineMathTag = "<code data-pb740-math-inline>";
enum inlineDisplayMathTag = "<code data-pb740-math-inline data-pb740-math-display>";

private bool explicitLanguage(const(char)[] language)
{
	// Match the bounded name/alias syntax accepted by HighlightSession.
	if (language.length == 0 || language.length >= 96)
		return false;
	foreach (c; language) {
		if (!(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9'
				|| c == '_' || c == '-' || c == '.' || c == '+' || c == '#'))
			return false;
	}
	return true;
}

CodeKind classifyCode(bool fenced, const(char)[] language)
{
	if (!fenced)
		return CodeKind.plain;
	if (asciiEqualsNoCase(language, "mermaid"))
		return CodeKind.mermaid;
	if (asciiEqualsNoCase(language, "drawio") || asciiEqualsNoCase(language, "mxgraph"))
		return CodeKind.drawio;
	if (asciiEqualsNoCase(language, "chart") || asciiEqualsNoCase(language, "chartjs"))
		return CodeKind.chart;
	if (asciiEqualsNoCase(language, "math") || asciiEqualsNoCase(language,
			"latex") || asciiEqualsNoCase(language, "katex"))
		return CodeKind.math;
	if (!explicitLanguage(language))
		return CodeKind.plain;
	static immutable string[6] plainLanguages = [
		"text", "plaintext", "plain", "nohighlight", "no-highlight", "none"
	];
	foreach (plain; plainLanguages)
		if (asciiEqualsNoCase(language, plain))
			return CodeKind.plain;
	return CodeKind.highlight;
}

bool rawCodeBlock(CodeKind kind)
{
	return kind == CodeKind.mermaid || kind == CodeKind.chart
		|| kind == CodeKind.math || kind == CodeKind.drawio;
}

private bool whitespace(char c)
{
	return c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\f';
}

/// The HTML paragraph buffer is made only of trusted serializer tokens.
/// Standalone display math can become a block iff the entire non-whitespace
/// paragraph is exactly one math-display marker. Escaped TeX contains no
/// literal '<', so embedded markup or another span cannot pass this check.
bool standaloneDisplayMath(const(char)[] paragraph, out const(char)[] tex)
{
	while (paragraph.length && whitespace(paragraph[0]))
		paragraph = paragraph[1 .. $];
	while (paragraph.length && whitespace(paragraph[$ - 1]))
		paragraph = paragraph[0 .. $ - 1];
	enum end = "</code>";
	if (paragraph.length < inlineDisplayMathTag.length + end.length
			|| paragraph[0 .. inlineDisplayMathTag.length] != inlineDisplayMathTag
			|| paragraph[$ - end.length .. $] != end)
		return false;
	auto raw = paragraph[inlineDisplayMathTag.length .. $ - end.length];
	foreach (c; raw)
		if (c == '<')
			return false;
	tex = raw;
	return true;
}
