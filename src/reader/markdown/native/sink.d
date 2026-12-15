/// Native parser emission into the existing transactional document model.
/// Both backends use exactly the same HTML escaping, resource and media rules.
module reader.markdown.native.sink;

import reader.markdown.events;
import reader.markdown.context : Context;
import reader.markdown.blocks : enterBlock, leaveBlock;
import reader.markdown.spans : enterSpan, leaveSpan, receiveText;
import reader.markdown.buffer : TextBuffer;
import reader.markdown.text : decodeEntity, entityLength;
import fm = reader.markdown.footnote_markup;

package(reader.markdown):
nothrow:

bool asciiPunctuation(char c) pure @safe @nogc
{
	return (c >= '!' && c <= '/') || (c >= ':' && c <= '@') || (c >= '['
			&& c <= '`') || (c >= '{' && c <= '~');
}

bool asciiSpace(char c) pure @safe @nogc
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\v' || c == '\f';
}

/// Attributes use escapes/entities, not emphasis. The common case borrows
/// the source slice unchanged; allocate only when actual decoding is needed.
private bool attributeValue(const(char)[] raw, bool title, ref TextBuffer storage,
		out const(char)[] decoded)
{
	bool transform;
	foreach (c; raw) {
		if (c == '\\' || c == '&' || c == '\0' || (title && c == '\n')) {
			transform = true;
			break;
		}
	}
	if (!transform) {
		decoded = raw;
		return true;
	}
	for (size_t i = 0; i < raw.length;) {
		if (raw[i] == '\\' && i + 1 < raw.length && asciiPunctuation(raw[i + 1])) {
			storage.put(raw[i + 1]);
			i += 2;
			continue;
		}
		const n = entityLength(raw[i .. $]);
		if (n) {
			decodeEntity(raw[i .. i + n], storage);
			i += n;
			continue;
		}
		if (raw[i] == '\0') {
			storage.put("\uFFFD");
			++i;
			continue;
		}
		if (title && (raw[i] == ' ' || raw[i] == '\t')) {
			const begin = i;
			while (i < raw.length && (raw[i] == ' ' || raw[i] == '\t'))
				++i;
			if ((i < raw.length && raw[i] == '\n') || (begin && raw[begin - 1] == '\n'))
				continue;
			storage.put(raw[begin .. i]);
			continue;
		}
		storage.put(raw[i++]);
	}
	decoded = storage.bytes;
	return !storage.failed;
}

final class Sink {
nothrow:
	Context context;
	bool silent; // collection pass: discover reference definitions only
	bool failed;

	this(Context context, bool silent)
	{
		this.context = context;
		this.silent = silent;
	}

	bool openBlock(Block kind, BlockData detail = BlockData.init)
	{
		return silent || (!failed && accepted(enterBlock(kind, context, detail)));
	}

	bool closeBlock(Block kind)
	{
		return silent || (!failed && accepted(leaveBlock(kind, context)));
	}

	bool openCode(const(char)[] language, char fence)
	{
		if (silent)
			return true;
		TextBuffer storage;
		scope (exit)
			storage.dispose();
		BlockData detail;
		if (!attributeValue(language, false, storage, detail.language))
			return fail();
		detail.fenced = fence != 0;
		return openBlock(Block.code, detail);
	}

	bool openSpan(Span kind, const(char)[] destination = null,
			const(char)[] title = null, bool autolink = false)
	{
		if (silent)
			return true;
		if (failed)
			return false;
		TextBuffer dst, caption;
		scope (exit) {
			dst.dispose();
			caption.dispose();
		}
		const(char)[] url, decodedTitle;
		if (!context.imageDepth) {
			if ((kind == Span.link || kind == Span.image)
					&& !attributeValue(destination, false, dst, url))
				return fail();
			if (kind == Span.link && !attributeValue(title, true, caption, decodedTitle))
				return fail();
		}
		return accepted(enterSpan(kind, context, url, decodedTitle));
	}

	bool closeSpan(Span kind, const(char)[] destination = null,
			const(char)[] title = null, bool autolink = false)
	{
		if (silent)
			return true;
		if (failed)
			return false;
		TextBuffer caption;
		scope (exit)
			caption.dispose();
		const(char)[] decodedTitle;
		if (kind == Span.image && context.imageDepth == 1 && context.imageAllowed
				&& !attributeValue(title, true, caption, decodedTitle))
			return fail();
		return accepted(leaveSpan(kind, context, decodedTitle));
	}
	/// GitHub footnote markup (reader dialect only).
	bool footnoteReference(uint number, bool first)
	{
		return silent || (!failed && accepted(fm.footnoteReference(number, first, context)));
	}

	bool openFootnotes()
	{
		return silent || (!failed && accepted(fm.openFootnotes(context)));
	}

	bool openFootnote(uint number)
	{
		return silent || (!failed && accepted(fm.openFootnote(number, context)));
	}

	bool closeFootnote(uint number)
	{
		return silent || (!failed && accepted(fm.closeFootnote(number, context)));
	}

	bool closeFootnotes()
	{
		return silent || (!failed && accepted(fm.closeFootnotes(context)));
	}

	bool text(Text type, const(char)[] bytes = null)
	{
		return silent || (!failed && accepted(receiveText(type, bytes, context)));
	}

	private bool accepted(int rc)
	{
		if (rc) {
			failed = true;
			return false;
		}
		return true;
	}

	private bool fail()
	{
		failed = true;
		return false;
	}
}
