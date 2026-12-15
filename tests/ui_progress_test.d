/// Progress weights original Markdown section lengths rather than counting
/// equally-sized sections. Parsing metadata must preserve real boundaries.
import reader.markdown : Document, parseMarkdown;
import reader.navigation : Position;
import ui.reading.progress : documentProgress;
import std.math : abs;
import std.stdio : writeln;

private bool near(double a, double b)
{
	return abs(a - b) < 1e-12;
}

void main()
{
	// Include the BOM, CRLF, preamble, nesting and fenced pseudo-headings:
	// only top-level ATX/setext H1/H2 begin another section.
	enum first = "\xEF\xBB\xBFПреамбула\r\n\r\n";
	enum second = "# Короткий\r\n\r\nsmall.\r\n\r\n";
	enum third = "Longer title\r\n------------\r\n\r\n> ## Nested\r\n\r\n"
		~ "~~~text\r\n# In a code fence\r\n~~~\r\n\r\n### Small heading\r\n"
		~ "The third section is much longer than the second.\r\n\r\n";
	enum fourth = "## End\n\nLast line.";
	enum source = first ~ second ~ third ~ fourth;
	Document doc;
	assert(parseMarkdown(source, doc) && doc.sectionCount == 4);
	size_t next;
	foreach (i, part; [first, second, third, fourth]) {
		const ref section = doc.sections[i];
		assert(section.sourceOffset == next && section.sourceLength == part.length);
		next += part.length;
	}
	assert(next == source.length && doc.sourceBytes == next);
	const total = cast(double) source.length;
	const atThird = (first.length + second.length) / total;
	const atFourth = (first.length + second.length + third.length) / total;

	// Long sections contribute more than small ones, independently of
	// generated HTML length or heading count. No measuring other sections.
	assert(documentProgress(doc, Position(0, 0), 0, false) == 0);
	assert(near(documentProgress(doc, Position(1, 0), 0, false), first.length / total));
	assert(near(documentProgress(doc, Position(2, 0), 500, false), atThird));
	assert(near(documentProgress(doc, Position(2, 250), 500, false),
			atThird + third.length / (2 * total)));
	assert(near(documentProgress(doc, Position(2, 500), 500, false), atFourth));
	assert(near(documentProgress(doc, Position(3, 0), 0, false), atFourth));
	assert(documentProgress(doc, Position(3, 0), 0, true) == 1);

	// Both reading modes use monotone interpolation in the local scroll
	// range. End is explicit: in continuous mode the last visible row can
	// belong to the final section while the anchor remains earlier.
	assert(documentProgress(doc, Position(2, 125), 500,
			false) < documentProgress(doc, Position(2, 450), 500, false));
	assert(documentProgress(doc, Position(2, 125), 500, true) == 1);
	assert(near(documentProgress(doc, Position(2, -1), 500, false), atThird));
	assert(near(documentProgress(doc, Position(2, double.nan), 500, false), atThird));
	assert(documentProgress(doc, Position(999, 20), 500, true) == 0);

	assert(parseMarkdown("", doc) && doc.sectionCount == 1 && doc.sections[0].sourceLength == 0);
	assert(documentProgress(doc, Position.init, 0, false) == 0);
	assert(documentProgress(doc, Position.init, 0, true) == 1);

	writeln("UI_PROGRESS_PASS source_spans=1 unequal_sections=1 short_sections=1 end=1");
}
