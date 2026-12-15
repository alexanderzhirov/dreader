// Offline upstream highlight.js + native verified DOM code spans and CSS.
module pbengine.highlight;
public import pbengine.highlight.model : HighlightedCode, HighlightReport, HighlightDisposition,
	maxHighlightCodeBytes, maxHighlightMarkupBytes, automaticLanguages, automaticLanguageSet;
public import pbengine.highlight.session : HighlightSession, HighlightMode, HighlightStage;
public import pbengine.highlight.apply : applyHighlight;
public import pbengine.highlight.palette : highlightPaletteCss, parseHighlightPalette;
public import pbengine.highlight.cached : HighlightMarkup,
	encodeHighlightMarkup, decodeHighlightMarkup;
