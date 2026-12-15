/// Typed Markdown inline/text emission and safe HTML serialization.
module reader.markdown.spans;

import reader.markdown.html_allowlist : writeAllowedHtml;
import reader.markdown.context : Context, result;
import reader.markdown.diagnostics : abort;
import reader.markdown.buffer : TextBuffer;
import reader.markdown.text : escaped, literalAttribute, decodeEntity;
import reader.markdown.resource_policy : safeLocalUrl;
import reader.markdown.media : inlineMathTag, inlineDisplayMathTag;
import reader.markdown.events : Span, Text;

package(reader.markdown) int enterSpan(Span span, Context c,
		const(char)[] url = null, const(char)[] title = null) nothrow
{
	if (c.imageDepth != 0) {
		if (span == Span.image)
			++c.imageDepth;
		return 0;
	}
	auto out_ = &c.output();
	final switch (span) {
	case Span.em:
		out_.put("<em>");
		break;
	case Span.strong:
		out_.put("<strong>");
		break;
	case Span.code:
		out_.put("<code>");
		break;
	case Span.del:
		out_.put("<del>");
		break;
	case Span.underline:
		out_.put("<u>");
		break;
	case Span.math, Span.mathDisplay:
		c.countInlineMath();
		out_.put(span == Span.math ? inlineMathTag : inlineDisplayMathTag);
		break;
	case Span.wikiLink:
		out_.put("<span>");
		break;
	case Span.link:
		if (safeLocalUrl(url, true)) {
			out_.put("<a href=\"");
			escaped(*out_, url);
			out_.put('"');
		} else
			out_.put("<a class=\"blocked-link\"");
		if (!literalAttribute(*out_, "title", title))
			return abort("Link title exceeds limits");
		out_.put('>');
		break;
	case Span.image:
		c.imageDepth = 1;
		c.imageAllowed = safeLocalUrl(url, false);
		if (c.imageAllowed) {
			out_.put("<img src=\"");
			escaped(*out_, url);
			out_.put("\" alt=\"");
		} else
			out_.put("<span class=\"blocked-image\">");
		break;
	}
	return result(c);
}

package(reader.markdown) int leaveSpan(Span span, Context c, const(char)[] title = null) nothrow
{
	auto out_ = &c.output();
	if (c.imageDepth != 0) {
		if (span == Span.image && --c.imageDepth == 0) {
			if (c.imageAllowed) {
				out_.put('"');
				if (!literalAttribute(*out_, "title", title))
					return abort("Image title exceeds limits");
				out_.put('>');
			} else
				out_.put("</span>");
		}
		return result(c);
	}
	final switch (span) {
	case Span.em:
		out_.put("</em>");
		break;
	case Span.strong:
		out_.put("</strong>");
		break;
	case Span.code, Span.math, Span.mathDisplay:
		out_.put("</code>");
		break;
	case Span.del:
		out_.put("</del>");
		break;
	case Span.underline:
		out_.put("</u>");
		break;
	case Span.wikiLink:
		out_.put("</span>");
		break;
	case Span.link:
		out_.put("</a>");
		break;
	case Span.image:
		return abort("Unbalanced image span");
	}
	return result(c);
}

package(reader.markdown) int receiveText(Text type, const(char)[] text, Context c) nothrow
{
	auto out_ = &c.output();
	if (type == Text.lineBreak || type == Text.softBreak) {
		if (c.headingActive)
			c.headingText.put(' ');
		if (c.imageDepth != 0)
			out_.put(' ');
		else
			out_.put(type == Text.lineBreak ? "<br>\n" : "\n");
		return result(c);
	}
	TextBuffer entity;
	scope (exit)
		entity.dispose;
	if (type == Text.entity) {
		decodeEntity(text, entity);
		if (entity.failed)
			return abort("Entity decoding exceeds limits");
		text = entity.bytes;
	} else if (type == Text.nullChar)
		text = "\uFFFD";
	if (type == Text.html && c.htmlAllowlist) {
		// Tags are markup, not heading title text; any literal HTML text
		// between them is decoded and escaped by the allowlist writer.
		writeAllowedHtml(*out_, text, (const(char)[] name) nothrow{
			c.recordAnchor(name);
		});
		return result(c);
	}
	if (c.headingActive)
		c.headingText.put(text);
	escaped(*out_, text);
	return result(c);
}
