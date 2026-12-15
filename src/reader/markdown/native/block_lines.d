/// Borrowed physical lines and tab-stop-aware container views.
/// A line view never copies document text. The only synthetic characters
/// are spaces left from a partially consumed indentation tab.
module reader.markdown.native.block_lines;

import reader.markdown.native.pod_storage : PodStorage;

package(reader.markdown.native):
nothrow:

// Includes simultaneously retained child-container views; this is independent
// of the input/output byte limits enforced by the document model.
enum size_t maxLineWorkspace = 32 * 1024 * 1024;
enum uint maxBlockDepth = 64;

struct LineWorkspace {
nothrow:
	size_t allocated;
	size_t remainingWork;

	bool visit(size_t amount)
	{
		if (amount > remainingWork)
			return false;
		remainingWork -= amount;
		return true;
	}
}

bool indentChar(char c) pure @safe @nogc
{
	return c == ' ' || c == '\t';
}

uint tabWidth(uint column) pure @safe @nogc
{
	return 4 - (column & 3);
}

struct Line {
nothrow:
	const(char)[] bytes;
	uint column; // absolute visual column, including removed markers
	uint prefix; // unconsumed portion of a tab already removed from bytes
	bool paragraphOnly; // lazy continuation or the first text line of a task
	bool forceText; // an empty task line still starts a paragraph
	/// Reader dialect: content of a list item's open fence although the
	/// line lost the item's indentation (see `Parser.fenceResumes`).
	bool keptInFence;

	@property uint indentation() const pure @safe @nogc
	{
		uint width = prefix;
		foreach (c; bytes) {
			if (c == ' ')
				++width;
			else if (c == '\t')
				width += tabWidth(column + width);
			else
				break;
		}
		return width;
	}

	@property bool blank() const pure @safe @nogc
	{
		if (forceText)
			return false;
		foreach (c; bytes)
			if (!indentChar(c))
				return false;
		return true;
	}

	/// Remove at most n indentation columns. When a tab overshoots the
	/// requested width, keep its remaining spaces as a virtual prefix.
	Line strip(uint n) const pure @safe @nogc
	{
		Line result = this;
		const fromPrefix = n < result.prefix ? n : result.prefix;
		result.prefix -= fromPrefix;
		result.column += fromPrefix;
		n -= fromPrefix;
		while (n && result.bytes.length && indentChar(result.bytes[0])) {
			uint width = result.bytes[0] == ' ' ? 1 : tabWidth(result.column);
			result.bytes = result.bytes[1 .. $];
			if (width > n) {
				result.prefix = width - n;
				result.column += n;
				break;
			}
			result.column += width;
			n -= width;
		}
		return result;
	}

	Line flushIndent() const pure @safe @nogc
	{
		return strip(indentation);
	}

	/// Consume an ASCII syntax marker. Call only once all indentation
	/// preceding the marker was removed.
	Line afterMarker(uint width) const pure @safe @nogc
	{
		Line result = this;
		assert(!prefix && width <= bytes.length);
		result.bytes = result.bytes[width .. $];
		result.column += width;
		return result;
	}
}

const(char)[] trimRight(const(char)[] s) pure @safe @nogc
{
	while (s.length && indentChar(s[$ - 1]))
		s = s[0 .. $ - 1];
	return s;
}

const(char)[] trimLine(const(char)[] s) pure @safe @nogc
{
	while (s.length && indentChar(s[0]))
		s = s[1 .. $];
	return trimRight(s);
}

/// Shared bounded storage for line views, item descriptors and alignments.
/// It is noncopyable and returns its allocation to the same workspace.
struct WorkspaceArray(T) {
nothrow:
	private PodStorage!T storage;
	private size_t count;
	private LineWorkspace* workspace;

	@disable this(this);
	~this()
	{
		dispose();
	}

	void init(ref LineWorkspace w)
	{
		assert(workspace is null);
		workspace = &w;
	}

	void dispose()
	{
		if (storage.capacity)
			workspace.allocated -= storage.capacity * T.sizeof;
		storage.clear();
		count = 0;
		workspace = null;
	}

	@property size_t length() const
	{
		return count;
	}

	@property inout(T)[] items() inout
	{
		return storage.elements[0 .. count];
	}

	bool reserve(size_t wanted)
	{
		const capacity = storage.capacity;
		if (wanted <= capacity)
			return true;
		if (wanted > maxLineWorkspace / T.sizeof)
			return false;
		size_t next = capacity ? capacity : 16;
		while (next < wanted) {
			if (next > maxLineWorkspace / T.sizeof / 2) {
				next = wanted;
				break;
			}
			next *= 2;
		}
		const extra = (next - capacity) * T.sizeof;
		if (extra > maxLineWorkspace - workspace.allocated)
			return false;
		if (!storage.grow(next))
			return false;
		workspace.allocated += extra;
		return true;
	}

	bool push(T value)
	{
		if (!reserve(count + 1))
			return false;
		storage.elements[count++] = value;
		return true;
	}

}

alias LineBuffer = WorkspaceArray!Line;

/// CRLF, LF and bare CR are equivalent; a final newline does not add
/// an extra physical line. Code emission supplies its own normalized LF.
bool splitLines(const(char)[] source, ref LineBuffer out_)
{
	size_t pos;
	while (pos < source.length) {
		size_t end = pos;
		while (end < source.length && source[end] != '\n' && source[end] != '\r')
			++end;
		if (!out_.push(Line(source[pos .. end])))
			return false;
		pos = end;
		if (pos < source.length && source[pos++] == '\r' && pos < source.length
				&& source[pos] == '\n')
			++pos;
	}
	return true;
}
