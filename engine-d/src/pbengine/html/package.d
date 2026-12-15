/// Local HTML tokenizer/tree construction for the reader's initial subset.
/// Independent implementation: no network, scripting or external loading.
module pbengine.html;

public import pbengine.html.diagnostics : HtmlError, HtmlLimits, HtmlDiagnostic, htmlErrorMessage;

import pbengine.dom : Document;
import pbengine.html.chars : validUtf8;
import pbengine.html.diagnostics : setError;
import pbengine.html.parser : HtmlParser;

/// A successful parse replaces `output` atomically. A failed parse preserves
/// the previous tree, including all owned strings and IDs.
bool parseHtml(const(char)[] html, ref Document output,
		out HtmlDiagnostic diagnostic, HtmlLimits limits = HtmlLimits.init) nothrow
{
	if (limits.maxDepth > 1024 || limits.maxNameBytes == 0 || limits.dom.maxNodes == 0) {
		setError(diagnostic, HtmlError.invalidLimits, 0, html);
		return false;
	}
	if (html.length > limits.maxInputBytes) {
		setError(diagnostic, HtmlError.inputLimit, 0, html);
		return false;
	}
	if (!validUtf8(html, diagnostic))
		return false;
	auto parsed = new Document;
	auto parser = new HtmlParser(html, parsed, &diagnostic, limits);
	if (!parsed.initialize(limits.dom))
		return parser.treeFailure();
	if (!parser.run())
		return false;
	output = parsed;
	return true;
}
