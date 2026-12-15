/// Errors, limits and recovery counters reported by the HTML parser.
module pbengine.html.diagnostics;

import pbengine.dom : DomLimits;
import std.algorithm.comparison : min;

enum HtmlError : ubyte {
	none,
	invalidLimits,
	inputLimit,
	invalidUtf8,
	nulByte,
	allocation,
	nodeLimit,
	attributeLimit,
	stringLimit,
	depthLimit,
	malformedTag,
	invalidName,
	malformedAttribute,
	unterminatedAttribute,
	unterminatedTag,
	unterminatedComment,
	unterminatedDoctype,
	malformedDoctype,
	unsupportedDeclaration,
	invalidTree
}

struct HtmlLimits {
	size_t maxInputBytes = 8 * 1024 * 1024;
	DomLimits dom = DomLimits.init;
	uint maxDepth = 256; // element nesting; hard ceiling 1024
	uint maxNameBytes = 256;
}

// Error offset, line and column are byte-based (original UTF-8 input).
// The counters expose the initial parser's defined recoveries/limitations.
struct HtmlDiagnostic {
	HtmlError error = HtmlError.none;
	size_t offset;
	size_t line = 1, column = 1;
	size_t implicitClosures, unmatchedCloseTags, unclosedElements;
	size_t duplicateAttributes, missingAttributeSpaces, nonVoidSelfClosing;
	size_t unknownEntities, invalidNumericEntities;

	@property size_t warnings() const pure nothrow @safe
	{
		return implicitClosures + unmatchedCloseTags + unclosedElements + duplicateAttributes
			+ missingAttributeSpaces + nonVoidSelfClosing + unknownEntities + invalidNumericEntities;
	}
}

const(char)[] htmlErrorMessage(HtmlError error) pure nothrow @safe
{
	final switch (error) {
	case HtmlError.none:
		return "ok";
	case HtmlError.invalidLimits:
		return "invalid configured HTML limits";
	case HtmlError.inputLimit:
		return "HTML input limit";
	case HtmlError.invalidUtf8:
		return "invalid UTF-8";
	case HtmlError.nulByte:
		return "NUL in HTML input";
	case HtmlError.allocation:
		return "allocation failed";
	case HtmlError.nodeLimit:
		return "DOM node limit";
	case HtmlError.attributeLimit:
		return "DOM attribute limit";
	case HtmlError.stringLimit:
		return "DOM string storage limit";
	case HtmlError.depthLimit:
		return "HTML nesting depth limit";
	case HtmlError.malformedTag:
		return "malformed tag";
	case HtmlError.invalidName:
		return "unsupported or too long name";
	case HtmlError.malformedAttribute:
		return "malformed attribute";
	case HtmlError.unterminatedAttribute:
		return "unterminated quoted attribute";
	case HtmlError.unterminatedTag:
		return "unterminated tag";
	case HtmlError.unterminatedComment:
		return "unterminated HTML comment";
	case HtmlError.unterminatedDoctype:
		return "unterminated doctype";
	case HtmlError.malformedDoctype:
		return "empty doctype";
	case HtmlError.unsupportedDeclaration:
		return "unsupported declaration";
	case HtmlError.invalidTree:
		return "invalid document tree";
	}
}

/// Records `code` at byte offset `at` with its 1-based line and column
/// (CR, LF and CRLF each end one line).
package(pbengine.html) pure nothrow @safe void setError(ref HtmlDiagnostic d,
		HtmlError code, size_t at, const(char)[] source)
{
	d.error = code;
	d.offset = min(at, source.length);
	d.line = d.column = 1;
	bool previousCR = false;
	foreach (c; source[0 .. d.offset]) {
		if (c == '\r') {
			++d.line;
			d.column = 1;
			previousCR = true;
		} else if (c == '\n') {
			if (!previousCR)
				++d.line;
			d.column = 1;
			previousCR = false;
		} else {
			++d.column;
			previousCR = false;
		}
	}
}

unittest {
	HtmlDiagnostic d;
	setError(d, HtmlError.malformedTag, 6, "a\r\nbc\nd");
	assert(d.line == 3 && d.column == 1 && htmlErrorMessage(d.error) == "malformed tag");
}
