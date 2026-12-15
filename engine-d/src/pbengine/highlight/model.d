// Owning native code-block representation. All text and spans belong to its
// D DOM; no interpreter objects or borrowed VM strings survive a result.
module pbengine.highlight.model;
import pbengine.dom : Document, NodeId;

/// Languages tried when a code block names none (highlight.js
/// `highlightAuto` language subset). The full bundle has about 190
/// grammars: unrestricted detection cost about 1.7 s per block on host and
/// often chose unrelated languages (JSON as Prolog, Python as DNS zone).
/// CSS and TypeScript are left out: their grammars outscored Go and Java
/// snippets, and unlabeled CSS/TypeScript blocks are rare (TypeScript is
/// still recognised as JavaScript). Bump `automaticLanguageSet` whenever the
/// list or the floor changes: it versions the cached automatic results.
enum string[] automaticLanguages = [
	"bash", "shell", "c", "cpp", "python", "javascript", "json", "yaml", "ini",
	"xml", "markdown", "sql", "go", "rust", "java", "diff", "makefile",
	"dockerfile"
];
/// A detection below this highlight.js relevance stays plain text: plain
/// output and languages outside the set scored 2-5, real matches 7 or more.
enum uint automaticMinimumRelevance = 6;
enum string automaticLanguageSet = "common-v1";

enum size_t maxHighlightCodeBytes = 256 * 1024;
enum size_t maxHighlightMarkupBytes = 4 * 1024 * 1024;
enum size_t maxRawCodeBytes = 1024 * 1024;
enum HighlightDisposition : ubyte {
	none,
	highlighted,
	rawDisabled,
	rawUnknownLanguage,
	rawAutoUncertain,
	rawLibraryUnavailable,
	rawLibraryFailure,
	rawLimit,
	rawInvalidMarkup,
	rawUnsupportedInput
}

struct HighlightReport {
	HighlightDisposition disposition;
	char[96] language = 0;
	size_t languageLength;
	double relevance = 0;
	size_t sourceBytes, spanCount;
	pure nothrow @nogc @safe @property const(char)[] detectedLanguage() const return
	{
		return language[0 .. languageLength];
	}

	pure nothrow @nogc @safe @property bool highlighted() const
	{
		return disposition == HighlightDisposition.highlighted;
	}
}

struct HighlightedCode {
	Document document;
	NodeId code;
	HighlightReport report;
	@disable this(this);
	~this() nothrow @nogc
	{
		dispose();
	}

nothrow @nogc:
	void dispose()
	{
		document = null;
		code = 0;
		report = HighlightReport.init;
	}

	package void takeFrom(ref HighlightedCode source)
	{
		if (&this is &source)
			return;
		document = source.document;
		source.document = null;
		code = source.code;
		report = source.report;
		source.code = 0;
		source.report = HighlightReport.init;
	}
}
