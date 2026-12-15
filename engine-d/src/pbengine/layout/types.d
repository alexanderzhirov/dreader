/// Public value types of the native block/text layout: options, results,
/// diagnostics and the geometry handed to object providers. Compact numeric
/// records stay structs; they are copied, never shared.
module pbengine.layout.types;

import pbengine.css : CssDiagnostic;
import pbengine.dom : NodeId;
import pbengine.table : TableIssue;

enum LayoutError : ubyte {
	none,
	invalid,
	css,
	font,
	allocation,
	limit,
	narrowBox,
	objectProvider,
	table
}

/// Result of asking a provider whether it replaces a block element.
enum LayoutObjectStatus : ubyte {
	unhandled,
	handled,
	error
}

/// Placed block replacement in viewport coordinates.
struct LayoutObjectBox {
	int x, y; // full object rectangle in viewport coordinates; y may be negative
	uint width, height;
	uint visibleTop, visibleHeight; // clipped extent in viewport coordinates
}

/// Inline replacements enter the same word/line packing as glyphs, but
/// remain atomic and may have independent ascent and descent.
enum LayoutInlineStatus : ubyte {
	unhandled,
	handled,
	sourceFallback,
	error
}

struct LayoutInlineMetrics {
	uint width, ascent, descent;
}

struct LayoutInlineBox {
	int x, y, baseline; // full object rectangle (y = top) in viewport coordinates
	LayoutInlineMetrics metrics;
	int clipLeft, clipRight; // exclusive horizontal intersection
	uint visibleTop, visibleHeight;
}

/// A stable ordinary text scalar and its line baseline. The byte offset
/// refers to the original UTF-8 node, not a rendered/glyph index.
struct LayoutAnchor {
	NodeId node;
	size_t byteOffset;
	int screenY;
}

struct LayoutOptions {
	uint margin = 20;
	uint baseFontSize = 26;
	uint scrollY = 0;
	uint maxDepth = 128;
	uint maxLineGlyphs = 4096;
	size_t maxGlyphs = 500_000;
	uint maxHeight = 16_000_000;
	ubyte background = 255;
	LayoutAnchor targetAnchor; // match node+byteOffset anywhere in the document
	bool shapeText = true; // proportional LTR text; code retains fixed cell geometry
	uint minLineHeightPercent = 0; // 0 preserves native metrics; otherwise lower-bound leading
	bool cacheGlyphMetrics = true; // exact FT raster-derived metrics, bounded per font

	/// Bounds accepted by `layoutDocument`; the surface supplies the width.
	bool acceptable(uint surfaceWidth) const pure nothrow @safe @nogc
	{
		return baseFontSize && baseFontSize <= 512 && margin < surfaceWidth / 2 && margin <= maxHeight && maxHeight
			&& maxHeight <= 16_000_000 && maxDepth && maxDepth <= 1024 && maxLineGlyphs
			&& maxLineGlyphs <= 8192 && maxGlyphs && minLineHeightPercent <= 300;
	}
}

struct LayoutResult {
	LayoutError error;
	NodeId errorNode;
	CssDiagnostic css;
	uint contentHeight;
	size_t glyphs, paintedGlyphs, lines, blocks, clippedLines, horizontalOverflowLines;
	size_t forcedWordSplits, unsupportedElements, unsupportedProperties, unsupportedValues;
	/// Wrapped lines that end at a space or path/command punctuation
	/// instead of the character that no longer fit.
	size_t opportunityBreaks;
	size_t missingMonoFont, ignoredNonVisual, inertLinks;
	size_t objects, visibleObjects;
	size_t inlineObjects, visibleInlineObjects, inlineFallbacks, visibleInlineFallbacks;
	size_t tables, tableRows, tableCells, visibleTableRows;
	TableIssue tableIssue;
	LayoutAnchor firstVisibleAnchor;
	bool targetAnchorFound;
	uint targetAnchorDocumentY; // matching line baseline before scroll
	NodeId firstUnsupportedElement, firstUnsupportedPropertyNode;
	char[64] firstUnsupportedProperty = 0;
	size_t shapedRuns, shapedScalars, shapedGlyphs, shapingFallbackRuns, unsupportedBidiRuns;
	size_t unsafeClusterWraps; // forced break without full contextual reshaping
}
