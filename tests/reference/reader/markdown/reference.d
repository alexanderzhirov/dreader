/// Optional MD4C oracle adapter. This is excluded from every production
/// build and translates the legacy callback representation into D slices.
module reader.markdown.reference;

version (MarkdownReference) {
	import reader.markdown.model : Document, destroyDocument, maxMarkdownBytes, hashBytes;
	import reader.markdown.diagnostics : resetMarkdownError, markdownErrorIfUnset, error, abort;
	import reader.markdown.context : Context;
	import reader.markdown.blocks : enterBlock, leaveBlock;
	import reader.markdown.spans : enterSpan, leaveSpan, receiveText;
	import reader.markdown.events;
	import reader.markdown.md4c_c;
	import reader.markdown.buffer : TextBuffer;
	import reader.markdown.text : decodeEntity;
	import unicode = reader.markdown.unicode;

nothrow:

	private bool decodeAttribute(const ref Attribute attr, ref TextBuffer decoded)
	{
		if (!attr.size)
			return true;
		if (attr.text is null || attr.substrOffsets is null || attr.substrTypes is null)
			return false;
		size_t part;
		while (attr.substrOffsets[part] < attr.size) {
			const start = attr.substrOffsets[part], end = attr.substrOffsets[part + 1];
			if (end <= start || end > attr.size)
				return false;
			const text = attr.text[start .. end];
			switch (attr.substrTypes[part]) {
			case Text.entity:
				decodeEntity(text, decoded);
				break;
			case Text.nullChar:
				decoded.put("\uFFFD");
				break;
			default:
				decoded.put(text);
				break;
			}
			++part;
		}
		return !decoded.failed;
	}

	private extern (C) int referenceOpenBlock(Block block, void* raw, void* userdata)
	{
		ref c = *cast(Context*) userdata;
		BlockData details;
		TextBuffer language;
		scope (exit)
			language.dispose();
		final switch (block) {
		case Block.heading:
			details.level = (cast(const(HeadingDetail)*) raw).level;
			break;
		case Block.ol:
			details.start = (cast(const(OrderedListDetail)*) raw).start;
			break;
		case Block.li:
			const item = cast(const(ListItemDetail)*) raw;
			details.isTask = item.isTask != 0;
			details.taskMark = item.taskMark;
			break;
		case Block.code:
			const code = cast(const(CodeDetail)*) raw;
			if (!decodeAttribute(code.lang, language))
				return abort("Invalid reference code language");
			details.language = language.bytes;
			details.fenced = code.fenceChar != 0;
			break;
		case Block.th, Block.td:
			details.alignment = (cast(const(CellDetail)*) raw).alignment;
			break;
		case Block.doc, Block.quote, Block.ul, Block.hr, Block.html,
				Block.paragraph, Block.table, Block.thead, Block.tbody, Block.tr:
				break;
		}
		return enterBlock(block, c, details);
	}

	private extern (C) int referenceCloseBlock(Block block, void*, void* userdata)
	{
		return leaveBlock(block, *cast(Context*) userdata);
	}

	private extern (C) int referenceOpenSpan(Span span, void* raw, void* userdata)
	{
		ref c = *cast(Context*) userdata;
		TextBuffer url, title;
		scope (exit) {
			url.dispose();
			title.dispose();
		}
		if (c.imageDepth == 0) {
			if (span == Span.link) {
				const d = cast(const(LinkDetail)*) raw;
				if (!decodeAttribute(d.href, url) || !decodeAttribute(d.title, title))
					return abort("Invalid reference link");
			} else if (span == Span.image) {
				const d = cast(const(ImageDetail)*) raw;
				if (!decodeAttribute(d.src, url))
					return abort("Invalid reference image");
			}
		}
		return enterSpan(span, c, url.bytes, title.bytes);
	}

	private extern (C) int referenceCloseSpan(Span span, void* raw, void* userdata)
	{
		ref c = *cast(Context*) userdata;
		TextBuffer title;
		scope (exit)
			title.dispose();
		if (span == Span.image && c.imageDepth == 1 && c.imageAllowed
				&& !decodeAttribute((cast(const(ImageDetail)*) raw).title, title))
			return abort("Invalid reference title");
		return leaveSpan(span, c, title.bytes);
	}

	private extern (C) int referenceText(Text type, const(char)* ptr, uint length, void* userdata)
	{
		return receiveText(type, ptr[0 .. length], *cast(Context*) userdata);
	}
	/// Parsing from an owned or borrowed UTF-8 slice also supports unit tests.
	/// Input lifetime need not extend beyond this call.
	bool parseMarkdownReference(const(char)[] input, ref Document doc)
	{
		resetMarkdownError();
		if (input.length > maxMarkdownBytes)
			return error("Markdown exceeds 8 MiB limit");
		if (!unicode.validUtf8(input))
			return error("Markdown is not valid UTF-8");
		auto context = new Context;
		scope (exit)
			context.dispose;
		context.doc.contentHash = hashBytes(input);
		context.doc.sourceBytes = input.length;
		if (input.length >= 3 && input[0 .. 3] == "\xEF\xBB\xBF")
			input = input[3 .. $];
		// MD4C may perform pointer arithmetic even for empty input.
		if (input.ptr is null)
			input = ""[0 .. 0];

		Parser parser = Parser(0, flagNoHtml | flagGfm | flagLatexMath, &referenceOpenBlock, &referenceCloseBlock,
				&referenceOpenSpan, &referenceCloseSpan, &referenceText, null, null);
		if (md_parse(input.ptr, cast(uint) input.length, &parser, &context) != 0) {
			markdownErrorIfUnset("Markdown parser aborted or ran out of memory");
			return false;
		}
		if (!context.finishSection || !context.healthy)
			return error("Markdown output/model exceeds limits or allocation failed");
		destroyDocument(doc);
		doc = context.doc;
		context.doc = null;
		return true;
	}

}
