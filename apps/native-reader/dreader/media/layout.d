/// Shared foreground layout pipeline. A second, color-only pass is needed
/// when cached syntax spans for a visible code block have just been loaded.
module dreader.media.layout;
import pbengine.dom : Document;
import pbengine.css : StyleSheet;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import pbengine.layout : LayoutOptions, LayoutResult, LayoutAnchor, layoutDocument;
import std.algorithm.comparison : min, max;
import dreader.media.provider : MediaBlocks;

bool layoutMedia(const Document tree, const StyleSheet style, ref GraySurface surface, ref Font regular,
		ref Font mono, MediaBlocks media, const ref LayoutOptions options, out LayoutResult result) nothrow
{
	if (tree is null || media is null)
		return false;
	media.startPass();
	if (!layoutDocument(tree, style, surface, regular, result, options, &mono, media.provider))
		return false;
	if (!media.needsHighlightRepaint)
		return true;
	const original = result;
	media.startHighlightPass();
	if (!layoutDocument(tree, style, surface, regular, result, options, &mono, media.provider))
		return false;
	// Highlighting has no authority to change font metrics, text, or scroll.
	return result.contentHeight == original.contentHeight && result.lines == original.lines
		&& result.blocks == original.blocks && result.glyphs == original.glyphs
		&& result.objects == original.objects && result.visibleObjects == original.visibleObjects
		&& result.inlineObjects == original.inlineObjects
		&& result.visibleInlineObjects == original.visibleInlineObjects
		&& result.inlineFallbacks == original.inlineFallbacks
		&& result.visibleInlineFallbacks == original.visibleInlineFallbacks;
}

/// Exact inline metrics may change wrapping when a background result arrives.
/// Reflow at the same logical text byte and baseline; clamp only at the
/// document ends. Caller must use an anchor from THIS document/section.
bool layoutMediaAnchored(const Document tree, const StyleSheet style, ref GraySurface surface, ref Font regular,
		ref Font mono, MediaBlocks media, ref LayoutOptions options,
		LayoutAnchor anchor, out LayoutResult result) nothrow
{
	options.targetAnchor = anchor;
	if (!layoutMedia(tree, style, surface, regular, mono, media, options, result))
		return false;
	const uint maxScroll = result.contentHeight > surface.height
		? result.contentHeight - surface.height : 0;
	const desired = anchor.node && result.targetAnchorFound
		? cast(long) result.targetAnchorDocumentY - anchor.screenY : cast(long) options.scrollY;
	const adjusted = cast(uint) max(0L, min(cast(long) maxScroll, desired));
	if (adjusted == options.scrollY)
		return true;
	options.scrollY = adjusted;
	return layoutMedia(tree, style, surface, regular, mono, media, options, result);
}
