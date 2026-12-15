/// Optional collaborators of the layout. Each role is a small D interface;
/// a provider class implements only the roles it supports and is bundled
/// with `LayoutObjectProvider.of`. Queries must be cheap, memory-only and
/// independent of JavaScript or background work; painting happens only for
/// viewport-intersecting objects.
module pbengine.layout.providers;

import pbengine.dom : Document, NodeId;
import pbengine.surface : GraySurface;
import pbengine.layout.types : LayoutObjectStatus, LayoutObjectBox,
	LayoutInlineStatus, LayoutInlineMetrics, LayoutInlineBox;

/// Native block replacement: a handled element reserves stable height and
/// its DOM children are skipped.
interface BlockObjectProvider {
	LayoutObjectStatus queryBlock(const Document doc, NodeId node,
			uint availableWidth, out uint height) nothrow;
	/// Receives the entire placed rectangle and the exact visible extent;
	/// the provider clips its own paint.
	bool paintBlock(const Document doc, NodeId node, const ref LayoutObjectBox box,
			ref GraySurface surface) nothrow;
}

/// Observes a normally flowed block once its viewport intersection is known.
/// It never replaces the block or changes its geometry.
interface BlockObserver {
	bool observeBlock(const Document doc, NodeId node, const ref LayoutObjectBox box) nothrow;
}

/// Byte-indexed glyph shades for existing text nodes: an empty slice keeps
/// normal styling, otherwise one shade per UTF-8 byte. Memory-only.
interface TextColorProvider {
	const(ubyte)[] textColors(const Document doc, NodeId node) nothrow;
}

/// Atomic inline replacement packed with glyphs into lines.
interface InlineObjectProvider {
	LayoutInlineStatus queryInline(const Document doc, NodeId node, uint fontPx,
			uint availableWidth, out LayoutInlineMetrics metrics) nothrow;
	bool paintInline(const Document doc, NodeId node, const ref LayoutInlineBox box,
			ref GraySurface surface) nothrow;
}

/// A source-fallback inline element stays ordinary wrapped text; it is
/// observed once per layout pass when one of its real glyphs is painted.
interface InlineFallbackObserver {
	bool observeInlineFallback(const Document doc, NodeId node, uint fontPx, uint availableWidth) nothrow;
}

/// Clipped geometry of visible inline link runs. Layout never navigates or
/// loads resources; the reader decides which local targets are allowed.
interface LinkObserver {
	bool observeLink(const Document doc, NodeId node, const ref LayoutObjectBox box) nothrow;
}

/// The set of roles a layout pass may consult. Absent roles are null.
struct LayoutObjectProvider {
	BlockObjectProvider blocks;
	BlockObserver blockObserver;
	TextColorProvider textColors;
	InlineObjectProvider inlines;
	InlineFallbackObserver inlineFallbacks;
	LinkObserver links;

	/// Bundles every role that `source` implements, decided at compile time.
	static LayoutObjectProvider of(T)(T source)
			if (is(T == class) || is(T == interface))
	{
		LayoutObjectProvider bundle;
		if (source is null)
			return bundle;
		static foreach (field; LayoutObjectProvider.tupleof) {
			static if (is(T : typeof(field)))
				__traits(getMember, bundle, __traits(identifier, field)) = source;
		}
		return bundle;
	}

	/// An inline fallback observer is meaningful only with inline queries.
	@property bool consistent() const pure nothrow @safe @nogc
	{
		return inlineFallbacks is null || inlines !is null;
	}
}

unittest {
	static final class Blocks : BlockObjectProvider, LinkObserver {
		LayoutObjectStatus queryBlock(const Document, NodeId, uint, out uint height) nothrow
		{
			height = 1;
			return LayoutObjectStatus.handled;
		}

		bool paintBlock(const Document, NodeId, const ref LayoutObjectBox, ref GraySurface) nothrow
		{
			return true;
		}

		bool observeLink(const Document, NodeId, const ref LayoutObjectBox) nothrow
		{
			return true;
		}
	}

	auto blocks = new Blocks;
	const bundle = LayoutObjectProvider.of(blocks);
	assert(bundle.blocks is blocks && bundle.links is blocks);
	assert(bundle.inlines is null && bundle.textColors is null && bundle.consistent);
	assert(LayoutObjectProvider.of(cast(Blocks) null) == LayoutObjectProvider.init);
}
