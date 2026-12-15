/// Transactional independent D Markdown parser entry point.
module reader.markdown.native.parser;

import reader.markdown.model : Document, destroyDocument, maxMarkdownBytes, hashBytes;
import reader.markdown.diagnostics : resetMarkdownError, markdownErrorIfUnset, error;
import reader.markdown.context : Context;
import reader.markdown.events : Block;
import reader.markdown.native.sink : Sink;
import reader.markdown.native.references : ReferenceStore;
import reader.markdown.native.blocks : parseBlocks;
import reader.markdown.native.inline : parseInline;
import reader.markdown.native.footnotes : FootnoteStore;
import reader.markdown.html_allowlist : HtmlPolicy;
import unicode = reader.markdown.unicode;
import std.algorithm.searching : canFind;
import core.exception : OutOfMemoryError;

nothrow:

/// No pointers to input survive the call. The old document remains valid
/// on any parse, allocation or model limit failure. Raw HTML is escaped
/// unless `policy` admits the reader allowlist (see `html_allowlist`).
bool parseMarkdownNative(const(char)[] input, ref Document doc, HtmlPolicy policy = HtmlPolicy
		.escape)
{
	resetMarkdownError();
	try
		return parseCore(input, doc, policy);
	catch (OutOfMemoryError) {
		return error("Out of memory parsing Markdown");
	}
}

private bool parseCore(const(char)[] input, ref Document doc, HtmlPolicy policy)
{
	if (input.length > maxMarkdownBytes)
		return error("Markdown exceeds 8 MiB limit");
	if (!unicode.validUtf8(input))
		return error("Markdown is not valid UTF-8");
	auto context = new Context;
	scope (exit)
		context.dispose();
	context.hasSourceSpans = true;
	context.htmlAllowlist = policy == HtmlPolicy.readerAllowlist;
	context.doc.sourceBytes = input.length;
	context.doc.contentHash = hashBytes(input);
	if (input.length >= 3 && input[0 .. 3] == "\xEF\xBB\xBF")
		input = input[3 .. $];

	auto refs = new ReferenceStore;
	scope (exit)
		refs.dispose();
	// The reader dialect also supports GitHub footnotes.
	if (policy == HtmlPolicy.readerAllowlist)
		refs.footnotes = new FootnoteStore;
	// The first structural pass learns forward references, but emits no HTML.
	auto collect = new Sink(context, true);
	// A reference definition always contains a closing bracket followed by a colon.
	// Documents without that token need only the emission pass.
	if ((cast(const(ubyte)[]) input).canFind(cast(const(ubyte)[]) "]:")
			&& (!parseBlocks(input, collect, refs, true) || collect.failed || refs.failed)) {
		markdownErrorIfUnset("Native Markdown reference collection failed or exceeded limits");
		return false;
	}

	auto sink = new Sink(context, false);
	if (!sink.openBlock(Block.doc) || !parseBlocks(input, sink, refs, false)
			|| !footnoteList(sink, refs) || !sink.closeBlock(Block.doc) || sink.failed
			|| refs.failed) {
		markdownErrorIfUnset("Native Markdown parsing failed or exceeded limits");
		return false;
	}
	if (context.blockDepth || context.imageDepth || context.headingActive
			|| context.paragraphActive || !context.finishSection() || !context.healthy)
		return error("Markdown output/model exceeds limits or allocation failed");
	destroyDocument(doc);
	doc = context.doc;
	context.doc = null;
	return true;
}

/// Referenced footnotes after the document, in number order. A footnote
/// body may reference further footnotes, which are appended and listed too.
private bool footnoteList(Sink sink, ReferenceStore refs)
{
	auto notes = refs.footnotes;
	if (notes is null || !notes.referenced)
		return true;
	if (!sink.openFootnotes())
		return false;
	for (size_t i = 0; i < notes.referenced; ++i) {
		const number = cast(uint)(i + 1);
		if (!sink.openFootnote(number) || !parseInline(notes.body(i), sink,
				refs) || !sink.closeFootnote(number))
			return false;
	}
	return sink.closeFootnotes();
}
