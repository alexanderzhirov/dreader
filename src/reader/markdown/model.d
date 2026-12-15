/// GC-owned document graph; compact value records preserve contiguous layout
/// data. Immutable strings carry their own NUL backing at the C I/O edge.
module reader.markdown.model;

enum size_t maxMarkdownBytes = 8 * 1024 * 1024;
enum size_t maxSections = 4096, maxHeadings = 16384, maxAnchors = 16384;

struct Section {
	string htmlText;
	string titleText;
	size_t diagramCount;
	size_t firstHeading, headingCount;
	size_t chartCount, mathCount, highlightCount, inlineMathCount, drawioCount;
	// Original UTF-8 source range, including markup and blank lines.
	// The test-only reference parser does not supply byte offsets.
	size_t sourceOffset = size_t.max, sourceLength;

	@property const(char)* html() const pure nothrow @nogc
	{
		return htmlText.ptr;
	}

	@property size_t htmlLength() const pure nothrow @nogc
	{
		return htmlText.length;
	}

	@property const(char)* title() const pure nothrow @nogc
	{
		return titleText.ptr;
	}
}

struct Heading {
	string titleText;
	string idText;
	size_t sectionIndex;
	uint level;
	@property const(char)* title() const pure nothrow @nogc
	{
		return titleText.ptr;
	}

	@property const(char)* id() const pure nothrow @nogc
	{
		return idText.ptr;
	}
}

/// A parsed document is independently owned by its reference graph. Replacing
/// a model is atomic; other snapshots remain valid until their last reference.
final class Document {
	Section[] sections;
	Heading[] headings;
	size_t diagramCount;
	ulong contentHash;
	size_t sourceBytes;
	size_t chartCount, mathCount, highlightCount, inlineMathCount, drawioCount;

	/// Named raw HTML anchors (`<a id>`/`<a name>` from the reader
	/// allowlist) and the section that contains each; the first wins.
	size_t[string] anchorSections;

	@property size_t sectionCount() const pure nothrow @nogc
	{
		return sections.length;
	}

	@property size_t headingCount() const pure nothrow @nogc
	{
		return headings.length;
	}

	/// Section of a named anchor, without parsing any section HTML.
	bool anchorSection(const(char)[] name, out size_t section) const nothrow
	{
		if (auto found = name in anchorSections) {
			section = *found;
			return true;
		}
		return false;
	}
}

/// Preserve the public lifecycle spelling without invalidating other owners.
void destroyDocument(ref Document doc) nothrow @nogc
{
	doc = null;
}

/// The string excludes its terminator; its GC-owned backing still includes it.
/// Only these immutable snapshots cross the C formatting boundary as char*.
package(reader.markdown) string terminated(const(char)[] text) nothrow
{
	auto data = new char[text.length + 1];
	data[0 .. text.length] = text;
	data[text.length] = '\0';
	return cast(string) data[0 .. text.length];
}

package(reader.markdown) ulong hashBytes(const(char)[] bytes) pure nothrow @nogc
{
	ulong hash = 0xCBF29CE484222325;
	foreach (const c; bytes) {
		hash ^= cast(ubyte) c;
		hash *= 0x100000001B3;
	}
	return hash;
}
