/// Tokenizer and tree construction for the reader's local HTML subset.
/// Independent implementation: no network, scripting or external loading.
module pbengine.html.parser;

import pbengine.dom : Document, NodeId, NodeKind, DomNamespace, DomFailure, asciiEqual, byteEqual;
import pbengine.html.chars : space, letter, nameChar, anyTag, isVoid;
import pbengine.html.diagnostics : HtmlError, HtmlLimits, HtmlDiagnostic, setError;
import pbengine.html.open_elements : OpenElements;
import pbengine.html.text_decoder : TextDecoder;

package(pbengine.html):

/// One parse of `source` into a fresh document.
final class HtmlParser {
	private const(char)[] source;
	private Document doc;
	private HtmlDiagnostic* diag;
	private HtmlLimits limits;
	private size_t cursor;
	private OpenElements open;
	private TextDecoder decoder;

	this(const(char)[] source, Document doc, HtmlDiagnostic* diag, HtmlLimits limits) nothrow
	{
		this.source = source;
		this.doc = doc;
		this.diag = diag;
		this.limits = limits;
		decoder = TextDecoder(limits.maxInputBytes);
	}

	bool fail(HtmlError code, size_t at) nothrow
	{
		setError(*diag, code, at, source);
		return false;
	}

	bool treeFailure() nothrow
	{
		final switch (doc.lastFailure) {
		case DomFailure.none:
		case DomFailure.invalid:
			return fail(HtmlError.invalidTree, cursor);
		case DomFailure.allocation:
			return fail(HtmlError.allocation, cursor);
		case DomFailure.nodeLimit:
			return fail(HtmlError.nodeLimit, cursor);
		case DomFailure.attributeLimit:
			return fail(HtmlError.attributeLimit, cursor);
		case DomFailure.stringLimit:
			return fail(HtmlError.stringLimit, cursor);
		}
	}

	bool starts(size_t at, const(char)[] value, bool insensitive = false) const nothrow
	{
		if (at > source.length || value.length > source.length - at)
			return false;
		const part = source[at .. at + value.length];
		return insensitive ? asciiEqual(part, value) : byteEqual(part, value);
	}

	void skipSpace() nothrow
	{
		while (cursor < source.length && space(source[cursor]))
			++cursor;
	}

	bool addData(NodeKind kind, const(char)[] data, bool decode) nothrow
	{
		if (kind == NodeKind.text && data.length == 0)
			return true;
		const(char)[] value;
		value = decoder.normalize(data, decode, *diag);
		NodeId added;
		if (!doc.appendNode(kind, open.current, "", value, added))
			return treeFailure();
		return true;
	}

	bool parseEndTag() nothrow
	{
		const start = cursor;
		cursor += 2; // </
		if (cursor >= source.length)
			return fail(HtmlError.unterminatedTag, start);
		if (!letter(source[cursor]))
			return fail(HtmlError.malformedTag, cursor);
		const nameStart = cursor;
		while (cursor < source.length && nameChar(source[cursor]))
			++cursor;
		auto tag = source[nameStart .. cursor];
		if (tag.length > limits.maxNameBytes)
			return fail(HtmlError.invalidName, nameStart);
		skipSpace();
		if (cursor >= source.length)
			return fail(HtmlError.unterminatedTag, start);
		if (source[cursor] != '>')
			return fail(HtmlError.malformedTag, cursor);
		++cursor;
		open.close(tag, doc, *diag);
		return true;
	}

	bool parseComment() nothrow
	{
		const start = cursor;
		cursor += 4;
		const dataStart = cursor;
		while (cursor < source.length && !starts(cursor, "-->"))
			++cursor;
		if (cursor == source.length)
			return fail(HtmlError.unterminatedComment, start);
		auto data = source[dataStart .. cursor];
		cursor += 3;
		return addData(NodeKind.comment, data, false);
	}

	bool parseDoctype() nothrow
	{
		const start = cursor;
		cursor += 9; // <!DOCTYPE
		if (cursor >= source.length)
			return fail(HtmlError.unterminatedDoctype, start);
		if (!space(source[cursor]) && source[cursor] != '>')
			return fail(HtmlError.unsupportedDeclaration, start);
		skipSpace();
		const dataStart = cursor;
		char quote = '\0';
		while (cursor < source.length) {
			const c = source[cursor];
			if (quote != '\0') {
				if (c == quote)
					quote = '\0';
			} else if (c == '"' || c == '\'') {
				quote = c;
			} else if (c == '>') {
				break;
			}
			++cursor;
		}
		if (cursor == source.length)
			return fail(HtmlError.unterminatedDoctype, start);
		size_t end = cursor;
		while (end > dataStart && space(source[end - 1]))
			--end;
		if (end == dataStart)
			return fail(HtmlError.malformedDoctype, dataStart);
		auto data = source[dataStart .. end];
		++cursor;
		return addData(NodeKind.doctype, data, false);
	}

	bool parseAttribute(NodeId element) nothrow
	{
		const start = cursor;
		while (cursor < source.length && nameChar(source[cursor]))
			++cursor;
		auto name = source[start .. cursor];
		if (name.length == 0 || name.length > limits.maxNameBytes)
			return fail(HtmlError.invalidName, start);
		// Keep the cursor at the end of the name unless '=' follows optional
		// whitespace; the start-tag loop owns attribute separation.
		const nameEnd = cursor;
		skipSpace();
		const(char)[] input;
		if (cursor < source.length && source[cursor] == '=') {
			++cursor;
			skipSpace();
			if (cursor >= source.length)
				return fail(HtmlError.unterminatedTag, start);
			const c = source[cursor];
			if (c == '"' || c == '\'') {
				const quote = c;
				++cursor;
				const valueStart = cursor;
				while (cursor < source.length && source[cursor] != quote)
					++cursor;
				if (cursor == source.length)
					return fail(HtmlError.unterminatedAttribute, valueStart);
				input = source[valueStart .. cursor];
				++cursor;
			} else {
				const valueStart = cursor;
				while (cursor < source.length && !space(source[cursor]) && source[cursor] != '>') {
					const ch = source[cursor];
					if (ch == '"' || ch == '\'' || ch == '<' || ch == '=' || ch == '`')
						return fail(HtmlError.malformedAttribute, cursor);
					++cursor;
				}
				if (cursor == valueStart)
					return fail(HtmlError.malformedAttribute, cursor);
				input = source[valueStart .. cursor];
			}
		} else {
			cursor = nameEnd;
		}
		name = doc.parsedAttributeName(element, name);
		const(char)[] oldValue;
		if (doc.getAttribute(element, name, oldValue)) {
			++diag.duplicateAttributes;
			return true;
		}
		const value = decoder.normalize(input, true, *diag);
		if (!doc.appendAttribute(element, name, value))
			return treeFailure();
		return true;
	}

	bool consumeRawText(const(char)[] tag, bool decode) nothrow
	{
		const start = cursor;
		// Cursor stays on the real end tag, which is handled normally. End
		// tags must have a delimiter; '</scripture>' is not '</script>'.
		while (cursor < source.length) {
			if (starts(cursor, "</") && starts(cursor + 2, tag, true)) {
				const after = cursor + 2 + tag.length;
				if (after < source.length && (space(source[after])
						|| source[after] == '>' || source[after] == '/'))
					break;
			}
			++cursor;
		}
		return addData(NodeKind.text, source[start .. cursor], decode);
	}

	bool parseStartTag() nothrow
	{
		const start = cursor++;
		const nameStart = cursor;
		while (cursor < source.length && nameChar(source[cursor]))
			++cursor;
		auto tag = source[nameStart .. cursor];
		if (tag.length == 0 || tag.length > limits.maxNameBytes)
			return fail(HtmlError.invalidName, nameStart);
		// A name must end before whitespace, slash or '>'.
		if (cursor < source.length && !(space(source[cursor])
				|| source[cursor] == '/' || source[cursor] == '>'))
			return fail(HtmlError.invalidName, cursor);

		auto parent = doc.node(open.current);
		if (parent.namespaceId == DomNamespace.html || parent.kind == NodeKind.document
				|| (parent.namespaceId == DomNamespace.svg
					&& asciiEqual(doc.name(open.current), "foreignObject")))
			open.autoCloseBefore(tag, doc, *diag);
		NodeId element;
		if (!doc.appendNode(NodeKind.element, open.current, tag, "", element))
			return treeFailure();

		bool selfClosing = false;
		while (true) {
			const boundary = cursor;
			skipSpace();
			if (cursor >= source.length)
				return fail(HtmlError.unterminatedTag, start);
			if (source[cursor] == '>') {
				++cursor;
				break;
			}
			if (starts(cursor, "/>")) {
				cursor += 2;
				selfClosing = true;
				break;
			}
			if (cursor == boundary)
				++diag.missingAttributeSpaces;
			if (!parseAttribute(element))
				return false;
		}
		const htmlNamespace = doc.node(element).namespaceId == DomNamespace.html;
		if (htmlNamespace && isVoid(tag))
			return true;
		if (selfClosing) {
			// Deliberately honor explicit non-void '/>' in this local subset.
			// HTML5 usually ignores it; report so callers don't mistake it
			// for fully conforming tree construction.
			if (htmlNamespace)
				++diag.nonVoidSelfClosing;
			return true;
		}
		if (open.length - 1 >= limits.maxDepth)
			return fail(HtmlError.depthLimit, start);
		open.push(element);
		if (htmlNamespace && anyTag!("style", "script")(tag))
			return consumeRawText(tag, false);
		if (htmlNamespace && anyTag!("title", "textarea")(tag))
			return consumeRawText(tag, true);
		return true;
	}

	bool beginsMarkup(size_t at) const nothrow
	{
		if (at + 1 >= source.length || source[at] != '<')
			return false;
		const next = source[at + 1];
		return letter(next) || next == '/' || next == '!' || next == '?';
	}

	bool run() nothrow
	{
		open.reset(doc.root);
		// UTF-8 BOM only at the beginning of an input document.
		if (starts(0, "\xEF\xBB\xBF"))
			cursor = 3;
		while (cursor < source.length) {
			const start = cursor;
			while (cursor < source.length && !beginsMarkup(cursor))
				++cursor;
			if (!addData(NodeKind.text, source[start .. cursor], true))
				return false;
			if (cursor == source.length)
				break;
			if (starts(cursor, "<!--")) {
				if (!parseComment())
					return false;
			} else if (starts(cursor, "<!doctype", true)) {
				if (!parseDoctype())
					return false;
			} else if (starts(cursor, "<!") || starts(cursor, "<?")) {
				return fail(HtmlError.unsupportedDeclaration, cursor);
			} else if (starts(cursor, "</")) {
				if (!parseEndTag())
					return false;
			} else {
				if (!parseStartTag())
					return false;
			}
		}
		// HTML permits EOF closure; expose it for this initial parser.
		open.closeAll(*diag);
		return true;
	}
}
