/// The stack of open elements and the parser's explicit recovery rules for
/// commonly omitted end tags. Exact HTML5 insertion modes are not claimed.
module pbengine.html.open_elements;

import pbengine.dom : Document, NodeId, asciiEqual;
import pbengine.html.chars : anyTag, closesParagraph;
import pbengine.html.diagnostics : HtmlDiagnostic;

package(pbengine.html):

struct OpenElements {
	private NodeId[1025] stack; // root and at most 1024 open elements
	private size_t depth;

nothrow:
	/// Starts with only the document root open.
	void reset(NodeId root) @safe @nogc
	{
		stack[0] = root;
		depth = 1;
	}

	@property size_t length() const @safe @nogc
	{
		return depth;
	}

	@property NodeId current() const @safe @nogc
	{
		return stack[depth - 1];
	}

	void push(NodeId element) @safe @nogc
	{
		stack[depth++] = element;
	}

	/// Implicitly closes every element above `newDepth`.
	void implicitPop(size_t newDepth, ref HtmlDiagnostic diag) @safe @nogc
	{
		assert(newDepth >= 1 && newDepth <= depth);
		diag.implicitClosures += depth - newDepth;
		depth = newDepth;
	}

	/// Closes the innermost open `tag`; counts an unmatched end tag.
	void close(const(char)[] tag, const Document doc, ref HtmlDiagnostic diag)
	{
		for (size_t i = depth; i > 1; --i)
			if (asciiEqual(doc.name(stack[i - 1]), tag)) {
				diag.implicitClosures += depth - i; // intervening elements
				depth = i - 1; // target closed explicitly
				return;
			}
		++diag.unmatchedCloseTags;
	}

	/// Elements still open at EOF are closed and reported.
	void closeAll(ref HtmlDiagnostic diag) @safe @nogc
	{
		diag.unclosedElements += depth - 1;
		depth = 1;
	}

	// Common omitted closing tags in local documents. Exact HTML5 tree
	// building (adoption agency, foster parenting, insertion modes) is not
	// claimed. Recovery is counted and can be shown by the caller.
	void autoCloseBefore(const(char)[] tag, const Document doc, ref HtmlDiagnostic diag) nothrow
	{
		if (closesParagraph(tag)) {
			// Inline content within p is implicitly closed together with it.
			for (size_t i = depth; i > 1; --i) {
				auto openTag = doc.name(stack[i - 1]);
				if (asciiEqual(openTag, "p")) {
					implicitPop(i - 1, diag);
					break;
				}
				if (anyTag!("button", "table", "td", "th", "html")(openTag))
					break;
			}
		}
		if (anyTag!("li", "dt", "dd", "tr", "td", "th", "thead", "tbody", "tfoot", "option")(tag)) {
			for (size_t i = depth; i > 1; --i) {
				auto openTag = doc.name(stack[i - 1]);
				bool closeHere = false, stop = false;
				if (asciiEqual(tag, "li")) {
					closeHere = asciiEqual(openTag, "li");
					stop = anyTag!("ul", "ol")(openTag);
				} else if (anyTag!("dt", "dd")(tag)) {
					closeHere = anyTag!("dt", "dd")(openTag);
					stop = asciiEqual(openTag, "dl");
				} else if (asciiEqual(tag, "tr")) {
					closeHere = asciiEqual(openTag, "tr");
					stop = anyTag!("table", "thead", "tbody", "tfoot")(openTag);
				} else if (anyTag!("td", "th")(tag)) {
					closeHere = anyTag!("td", "th")(openTag);
					stop = anyTag!("tr", "table")(openTag);
				} else if (anyTag!("thead", "tbody", "tfoot")(tag)) {
					closeHere = anyTag!("thead", "tbody", "tfoot")(openTag);
					stop = asciiEqual(openTag, "table");
				} else if (asciiEqual(tag, "option")) {
					closeHere = asciiEqual(openTag, "option");
					stop = asciiEqual(openTag, "select");
				}
				if (closeHere) {
					implicitPop(i - 1, diag);
					break;
				}
				if (stop)
					break;
			}
		}
		if (depth > 1 && anyTag!("h1", "h2", "h3", "h4", "h5", "h6")(tag)
				&& anyTag!("h1", "h2", "h3", "h4", "h5", "h6")(doc.name(current)))
			implicitPop(depth - 1, diag);
	}
}
