/// Native horizontal block/text flow. Proportional LTR runs use OpenType
/// shaping; full bidi/Unicode line breaking and browser layout are separate.
///
/// Public API: option/result value types, the provider role interfaces and
/// `layoutDocument`. The flow itself is composed from package-private
/// concerns (style, glyph measuring, line packing/painting, text emission,
/// object placement and tables).
module pbengine.layout;

public import pbengine.layout.types : LayoutError, LayoutObjectStatus, LayoutObjectBox, LayoutInlineStatus,
	LayoutInlineMetrics, LayoutInlineBox, LayoutAnchor, LayoutOptions, LayoutResult;
public import pbengine.layout.providers : LayoutObjectProvider, BlockObjectProvider, BlockObserver,
	TextColorProvider, InlineObjectProvider, InlineFallbackObserver, LinkObserver;
public import pbengine.layout.engine : layoutDocument;

/// `details`/`summary` disclosure state as the flow reads it (the reader
/// owns the `open` attribute and toggles it on a summary tap).
public import pbengine.layout.disclosure : detailsOpen, detailsSummary, summaryDetails;
