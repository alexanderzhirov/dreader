/// Mutable state of one layout pass and the operations every other flow
/// concern relies on: failure reporting, vertical growth, diagnostics and
/// style resolution through the CSS cascade.
module pbengine.layout.flow_state;

package(pbengine.layout):

mixin template FlowState() {
	import pbengine.css : StyleSheetView, CascadedStyle, CssDiagnostic, cascade;
	import pbengine.dom : DocumentView, NodeId;
	import pbengine.font : Font;
	import pbengine.surface : GraySurface;
	import pbengine.table : TableQueryMemo;
	import pbengine.typography : TextShaper;
	import pbengine.layout.types : LayoutError, LayoutOptions, LayoutResult;
	import pbengine.layout.providers : LayoutObjectProvider;
	import pbengine.layout.style : Style, Alignment, Declaration;
	import pbengine.layout.text : trimmed;
	import pbengine.layout.tokens : InlineFallback, TokenBuffer;
	import std.algorithm.comparison : min;
	import std.bitmanip : BitArray;

	DocumentView doc;
	StyleSheetView sheet;
	GraySurface* surface;
	Font* regular;
	Font* fixed;
	LayoutResult* result;
	LayoutOptions options;
	LayoutObjectProvider objects;
	TokenBuffer line, word; // shared with nested table-cell flows
	TextShaper* shaper;
	size_t tokenCount;
	InlineFallback activeFallback;
	BitArray observedFallbacks; // one bit per node; shared storage
	TableQueryMemo* queryMemo;
	bool measuring;
	uint tableDepth;
	Alignment alignment;
	int left, right, lineWidth64, wordWidth64, ascent, descent;
	uint y;
	bool pending;
	Style spaceStyle;
	NodeId activeLink, spaceLink;
	NodeId at;

nothrow:
	bool fail(LayoutError error)
	{
		result.error = error;
		result.errorNode = at;
		return false;
	}

	bool growY(uint increment)
	{
		if (increment > options.maxHeight - y)
			return fail(LayoutError.limit);
		y += increment;
		return true;
	}

	void unsupportedElement()
	{
		++result.unsupportedElements;
		if (!result.firstUnsupportedElement)
			result.firstUnsupportedElement = at;
	}

	void unsupportedProperty(const(char)[] property, bool badValue)
	{
		if (badValue)
			++result.unsupportedValues;
		else
			++result.unsupportedProperties;
		if (!result.firstUnsupportedPropertyNode) {
			result.firstUnsupportedPropertyNode = at;
			foreach (i, c; property[0 .. min(property.length,
						result.firstUnsupportedProperty.length - 1)])
				result.firstUnsupportedProperty[i] = c;
		}
	}

	/// User-agent defaults, then supported author declarations for `at`.
	bool resolveStyle(const(char)[] tag, Style parent, out Style s)
	{
		s = Style.forElement(tag, parent, options.baseFontSize);
		CascadedStyle declarations;
		scope (exit)
			declarations.dispose();
		CssDiagnostic diagnostic;
		if (!cascade(doc, at, sheet, declarations, diagnostic)) {
			result.css = diagnostic;
			return fail(LayoutError.css);
		}
		foreach (const ref entry; declarations.entries) {
			const property = declarations.text(entry.property);
			final switch (s.apply(property, declarations.text(entry.value), parent)) {
			case Declaration.applied:
				break;
			case Declaration.badValue:
				unsupportedProperty(property, true);
				break;
			case Declaration.unknownProperty:
				unsupportedProperty(property, false);
				break;
			}
		}
		if (s.mono && fixed is null) {
			++result.missingMonoFont;
			s.mono = false;
		}
		return true;
	}

	Font* choose(Style style)
	{
		return style.mono && fixed !is null ? fixed : regular;
	}

	long available64() const
	{
		return cast(long)(right - left) * 64;
	}
}
