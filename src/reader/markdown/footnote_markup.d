/// Model markup for GitHub footnotes (reader dialect): superscript
/// references and the list after the document. Every target id (`fn-N`,
/// `fnref-N`) is recorded in the section anchor index, so links in both
/// directions resolve without scanning other sections.
module reader.markdown.footnote_markup;

import reader.markdown.context : Context, result;
import core.stdc.stdio : snprintf;

package(reader.markdown):
nothrow:

private void record(Context c, string prefix, uint number)
{
	char[32] id;
	const n = snprintf(id.ptr, id.length, "%.*s-%u", cast(int) prefix.length, prefix.ptr, number);
	if (n > 0 && n < id.length)
		c.recordAnchor(id[0 .. n]);
}

/// `<sup><a href="#fn-N" id="fnref-N">N</a></sup>` (the id on the first
/// reference only). A heading title gets no footnote number.
int footnoteReference(uint number, bool first, Context c)
{
	auto out_ = &c.output();
	out_.put("<sup><a href=\"#fn-");
	out_.number(number);
	out_.put('"');
	if (first) {
		out_.put(" id=\"fnref-");
		out_.number(number);
		out_.put('"');
		record(c, "fnref", number);
	}
	out_.put('>');
	out_.number(number);
	out_.put("</a></sup>");
	return result(c);
}

int openFootnotes(Context c)
{
	c.output().put("<hr>\n<ol class=\"footnotes\">\n");
	return result(c);
}

int openFootnote(uint number, Context c)
{
	auto out_ = &c.output();
	out_.put("<li id=\"fn-");
	out_.number(number);
	out_.put("\">");
	record(c, "fn", number);
	return result(c);
}
/// Back link to the first reference (↩ in the monospace face).
int closeFootnote(uint number, Context c)
{
	auto out_ = &c.output();
	out_.put(" <a href=\"#fnref-");
	out_.number(number);
	out_.put("\"><code>↩</code></a></li>\n");
	return result(c);
}

int closeFootnotes(Context c)
{
	c.output().put("</ol>\n");
	return result(c);
}
