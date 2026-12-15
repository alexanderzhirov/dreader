/// Parser-neutral block/span events shared by the model and both parsers.
/// The native parser emits typed D values and borrowed slices.
module reader.markdown.events;

package(reader.markdown):

enum Block : int {
	doc,
	quote,
	ul,
	ol,
	li,
	hr,
	heading,
	code,
	html,
	paragraph,
	table,
	thead,
	tbody,
	tr,
	th,
	td
}

enum Span : int {
	em,
	strong,
	link,
	image,
	code,
	del,
	math,
	mathDisplay,
	wikiLink,
	underline
}

enum Text : int {
	normal,
	nullChar,
	lineBreak,
	softBreak,
	entity,
	code,
	html,
	math
}

enum Align : int {
	unspecified,
	left,
	center,
	right
}

/// Optional block metadata; irrelevant fields keep their defaults.
/// Language is already decoded UTF-8, borrowed during synchronous emission.
struct BlockData {
	uint level;
	uint start = 1;
	bool isTask;
	char taskMark = ' ';
	Align alignment;
	const(char)[] language;
	bool fenced;
	// Top-level section heading boundary in the original Markdown bytes.
	// Unknown for parser backends without source position metadata.
	size_t sourceOffset = size_t.max;
	// GitHub alert kind of a quote (`> [!NOTE]`); see `AlertKind`.
	ubyte alert;
}

/// GitHub alert blockquotes recognized by the reader dialect.
enum AlertKind : ubyte {
	none,
	note,
	tip,
	important,
	warning,
	caution
}
