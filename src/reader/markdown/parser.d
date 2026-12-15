/// Production entry point: the native D parser. MD4C is test-only.
module reader.markdown.parser;
import reader.markdown.model : Document;
public import reader.markdown.native.parser : parseMarkdownNative;
public import reader.markdown.html_allowlist : HtmlPolicy;

/// Reading uses the raw HTML allowlist (`details`/`summary`, `kbd`, `br`,
/// named `a` anchors). `parseMarkdownNative` without a policy keeps every
/// raw tag escaped, matching the MD4C `NOHTML` differential reference.
nothrow bool parseMarkdown(const(char)[] input, ref Document doc)
{
	return parseMarkdownNative(input, doc, HtmlPolicy.readerAllowlist);
}

version (MarkdownReference) public import reader.markdown.reference : parseMarkdownReference;
