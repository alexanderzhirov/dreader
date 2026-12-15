/// Typed Markdown block emission: sections, headings, lists, tables and fenced code.
module reader.markdown.blocks;

import reader.markdown.context : Context, result;
import reader.markdown.diagnostics : abort;
import reader.markdown.text : escaped;
import reader.markdown.media : CodeKind, classifyCode, rawCodeBlock;
import reader.markdown.events : Block, Align, BlockData, AlertKind;

package(reader.markdown) int enterBlock(Block block, Context c, const ref BlockData detail) nothrow
{
	// Only top-level H1/H2 delimit a section; quote/list headings stay nested.
	if (block == Block.heading) {
		const level = detail.level;
		if (level < 1 || level > 6 || c.headingActive)
			return abort("Invalid Markdown heading");
		if (level <= 2 && c.blockDepth == 1 && !c.body.empty
				&& !c.finishSection(detail.sourceOffset))
			return abort("Too many sections or out of memory");
		c.headingActive = true;
		c.headingLevel = level;
		c.headingHtml.reset();
		c.headingText.reset();
	}
	if (block == Block.paragraph) {
		if (c.paragraphActive || c.headingActive)
			return abort("Nested Markdown paragraph");
		c.paragraphActive = true;
		c.paragraphHtml.reset();
	}
	++c.blockDepth;
	auto out_ = &c.output();
	final switch (block) {
	case Block.doc, Block.heading, Block.html:
		break;
	case Block.quote:
		if (detail.alert && detail.alert <= AlertKind.max) {
			static immutable string[AlertKind.max] kinds = [
				"note", "tip", "important", "warning", "caution"
			];
			static immutable string[AlertKind.max] titles = [
				"Примечание", "Совет", "Важно",
				"Предупреждение", "Осторожно"
			];
			out_.put("<blockquote data-pb740-alert=\"");
			out_.put(kinds[detail.alert - 1]);
			out_.put("\">\n<p><strong>");
			out_.put(titles[detail.alert - 1]);
			out_.put("</strong></p>\n");
		} else
			out_.put("<blockquote>\n");
		break;
	case Block.ul:
		out_.put("<ul>\n");
		break;
	case Block.ol:
		out_.put("<ol");
		const start = detail.start;
		if (start != 1) {
			out_.put(" start=\"");
			out_.number(start);
			out_.put('"');
		}
		out_.put(">\n");
		break;
	case Block.li:
		out_.put("<li>");
		if (detail.isTask) {
			// □ / ■: the reader's monospace face has these squares.
			out_.put(detail.taskMark == ' '
					? "<span class=\"task-check\">\u25A1</span> "
					: "<span class=\"task-check\">\u25A0</span> ");
		}
		break;
	case Block.hr:
		out_.put("<hr>\n");
		break;
	case Block.code:
		const language = detail.language;
		c.codeKind = classifyCode(detail.fenced, language);
		c.countMedia(c.codeKind);
		final switch (c.codeKind) {
		case CodeKind.mermaid:
			out_.put("<pre data-pb740-mermaid data-pb740-reserve-height=\"320\">");
			break;
		case CodeKind.chart:
			out_.put("<pre data-pb740-chart>");
			break;
		case CodeKind.math:
			out_.put("<pre data-pb740-math>");
			break;
		case CodeKind.drawio:
			out_.put("<pre data-pb740-drawio>");
			break;
		case CodeKind.plain, CodeKind.highlight:
			out_.put(c.codeKind == CodeKind.highlight
					? "<pre data-pb740-highlight><code" : "<pre><code");
			if (language.length != 0 && language.length <= 128) {
				out_.put(" class=\"language-");
				escaped(*out_, language);
				out_.put('"');
			}
			out_.put('>');
			break;
		}
		break;
	case Block.paragraph:
		break; // defer until standalone display math can be identified
	case Block.table:
		out_.put("<table>\n");
		break;
	case Block.thead:
		out_.put("<thead>\n");
		break;
	case Block.tbody:
		out_.put("<tbody>\n");
		break;
	case Block.tr:
		out_.put("<tr>");
		break;
	case Block.th, Block.td:
		out_.put(block == Block.th ? "<th" : "<td");
		final switch (detail.alignment) {
		case Align.unspecified:
			break;
		case Align.left:
			out_.put(" style=\"text-align:left\"");
			break;
		case Align.center:
			out_.put(" style=\"text-align:center\"");
			break;
		case Align.right:
			out_.put(" style=\"text-align:right\"");
			break;
		}
		out_.put('>');
		break;
	}
	return result(c);
}

package(reader.markdown) int leaveBlock(Block block, Context c) nothrow
{
	if (!c.blockDepth)
		return abort("Unbalanced Markdown block");
	--c.blockDepth;
	auto out_ = &c.output();
	final switch (block) {
	case Block.doc, Block.hr, Block.html:
		break;
	case Block.heading:
		if (!c.finishHeading)
			return abort("Heading limit or allocation failed");
		break;
	case Block.quote:
		out_.put("</blockquote>\n");
		break;
	case Block.ul:
		out_.put("</ul>\n");
		break;
	case Block.ol:
		out_.put("</ol>\n");
		break;
	case Block.li:
		out_.put("</li>\n");
		break;
	case Block.code:
		out_.put(rawCodeBlock(c.codeKind) ? "</pre>\n" : "</code></pre>\n");
		c.codeKind = CodeKind.plain;
		break;
	case Block.paragraph:
		if (!c.finishParagraph())
			return abort("Markdown paragraph output exceeds limits");
		break;
	case Block.table:
		out_.put("</table>\n");
		break;
	case Block.thead:
		out_.put("</thead>\n");
		break;
	case Block.tbody:
		out_.put("</tbody>\n");
		break;
	case Block.tr:
		out_.put("</tr>\n");
		break;
	case Block.th:
		out_.put("</th>");
		break;
	case Block.td:
		out_.put("</td>");
		break;
	}
	return result(c);
}
