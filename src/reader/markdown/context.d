/// Parser-owned section buffers, unique anchor index and model assembly.
module reader.markdown.context;

import reader.markdown.model : Document, Section, Heading, destroyDocument,
	maxSections, maxHeadings, maxAnchors, terminated;
import reader.markdown.buffer : TextBuffer, maxHtmlBytes;
import reader.markdown.text : escaped, makeSlug;
import reader.markdown.diagnostics : abort;
import reader.markdown.media : CodeKind, standaloneDisplayMath;
import std.conv : to;
import core.exception : OutOfMemoryError;

nothrow:

package(reader.markdown) final class Context {
nothrow:
	Document doc;
	this()
	{
		doc = new Document;
	}

	TextBuffer body, headingHtml, headingText, paragraphHtml;
	string sectionTitle;
	size_t totalHtml, sectionFirstHeading, sectionDiagrams;
	bool hasSourceSpans;
	/// Raw HTML may use the reader allowlist (`HtmlPolicy.readerAllowlist`).
	bool htmlAllowlist;
	private size_t sectionSourceStart;
	size_t sectionCharts, sectionMath, sectionHighlights, sectionInlineMath, sectionDrawio;
	uint blockDepth, headingLevel, imageDepth;
	bool headingActive, paragraphActive, imageAllowed;
	CodeKind codeKind;
	private size_t[string] nextSuffix;

	@property bool healthy() const
	{
		return !body.failed && !headingHtml.failed && !headingText.failed && !paragraphHtml.failed;
	}

	void dispose()
	{
		destroyDocument(doc);
		body.dispose;
		headingHtml.dispose;
		headingText.dispose;
		paragraphHtml.dispose;
		sectionTitle = null;
		nextSuffix = null;
	}

	/// Records a named anchor in the section being assembled.
	void recordAnchor(const(char)[] name)
	{
		if (!name.length || doc.anchorSections.length >= maxAnchors || name in doc.anchorSections)
			return;
		try
			doc.anchorSections[name.idup] = doc.sectionCount;
		catch (Exception) {
		}
	}

	@property ref TextBuffer output()
	{
		if (headingActive)
			return headingHtml;
		if (paragraphActive)
			return paragraphHtml;
		return
		body;
	}

	void countMedia(CodeKind kind)
	{
		final switch (kind) {
		case CodeKind.plain:
			break;
		case CodeKind.mermaid:
			++sectionDiagrams;
			++doc.diagramCount;
			break;
		case CodeKind.chart:
			++sectionCharts;
			++doc.chartCount;
			break;
		case CodeKind.math:
			++sectionMath;
			++doc.mathCount;
			break;
		case CodeKind.highlight:
			++sectionHighlights;
			++doc.highlightCount;
			break;
		case CodeKind.drawio:
			++sectionDrawio;
			++doc.drawioCount;
			break;
		}
	}

	void countInlineMath()
	{
		++sectionInlineMath;
		++doc.inlineMathCount;
	}

	bool finishParagraph()
	{
		if (!paragraphActive || paragraphHtml.failed || headingActive)
			return false;
		paragraphActive = false;
		const(char)[] tex;
		if (standaloneDisplayMath(paragraphHtml.bytes, tex)) {
			// This span was counted as inline at its opening callback.
			// It becomes a background block only when the complete
			// paragraph proves that no adjacent inline content exists.
			if (!sectionInlineMath || !doc.inlineMathCount)
				return false;
			--sectionInlineMath;
			--doc.inlineMathCount;
			countMedia(CodeKind.math);
			body.put("<pre data-pb740-math>");
			body.put(tex);
			body.put("</pre>\n");
		} else {
			body.put("<p>");
			body.put(paragraphHtml.bytes);
			body.put("</p>\n");
		}
		paragraphHtml.reset();
		return healthy;
	}

	bool finishSection(size_t sourceEnd = size_t.max)
	{
		try
			return finishSectionCore(sourceEnd);
		catch (OutOfMemoryError) {
			return false;
		}
	}

	private bool finishSectionCore(size_t sourceEnd)
	{
		if (hasSourceSpans) {
			if (sourceEnd == size_t.max)
				sourceEnd = doc.sourceBytes;
			if (sourceEnd < sectionSourceStart || sourceEnd > doc.sourceBytes)
				return false;
		}
		if (paragraphActive || body.failed
				|| body.length > maxHtmlBytes - totalHtml || doc.sectionCount >= maxSections)
			return false;
		if (sectionTitle is null)
			sectionTitle = terminated("Документ");
		auto html = body.release();
		if (body.failed)
			return false;
		doc.sections ~= Section(html, sectionTitle, sectionDiagrams,
				sectionFirstHeading, doc.headingCount - sectionFirstHeading, sectionCharts,
				sectionMath, sectionHighlights, sectionInlineMath, sectionDrawio, hasSourceSpans ? sectionSourceStart
				: size_t.max, hasSourceSpans ? sourceEnd - sectionSourceStart : 0);
		if (hasSourceSpans)
			sectionSourceStart = sourceEnd;
		totalHtml += html.length;
		sectionTitle = null;
		sectionDiagrams = sectionCharts = sectionMath = sectionHighlights = sectionInlineMath = sectionDrawio = 0;
		sectionFirstHeading = doc.headingCount;
		return true;
	}

	bool finishHeading()
	{
		try
			return finishHeadingCore();
		catch (OutOfMemoryError) {
			return false;
		}
	}

	private bool finishHeadingCore()
	{
		if (!healthy || doc.headingCount >= maxHeadings)
			return false;
		TextBuffer slug;
		scope (exit)
			slug.dispose();
		makeSlug(headingText.bytes, slug);
		if (slug.failed)
			return false;
		auto base = slug.bytes.idup;
		auto chosen = base;
		if (auto previous = base in nextSuffix) {
			auto suffix = *previous;
			do {
				chosen = base ~ "-" ~ suffix.to!string;
				++suffix;
			}
			while (chosen in nextSuffix);
			nextSuffix[base] = suffix;
		}
		auto title = terminated(headingText.bytes);
		auto id = terminated(chosen);
		doc.headings ~= Heading(title, id, doc.sectionCount, headingLevel);
		nextSuffix[id] = 1;
		if (sectionTitle is null)
			sectionTitle = terminated(headingText.empty ? "Документ" : headingText.bytes);
		headingActive = false;
		body.put("<h");
		body.number(headingLevel);
		body.put(" id=\"");
		escaped(body, id);
		body.put("\">");
		body.put(headingHtml.bytes);
		body.put("</h");
		body.number(headingLevel);
		body.put(">\n");
		headingHtml.reset();
		headingText.reset();
		return healthy;
	}
}

package(reader.markdown) int result(Context c)
{
	if (!c.healthy)
		return abort("Markdown output exceeds limits or allocation failed");
	return 0;
}
