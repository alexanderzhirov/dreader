/// Native block and inline replacements: provider decisions (replayed from
/// the table query memo when painting a measured cell), reserved geometry,
/// viewport painting and block observation.
module pbengine.layout.object_placement;

package(pbengine.layout):

mixin template ObjectPlacement() {
	import pbengine.dom : NodeId;
	import pbengine.table : TableQueryAnswer, TableQueryKind;
	import pbengine.layout.types : LayoutError, LayoutObjectBox,
		LayoutObjectStatus, LayoutInlineStatus, LayoutInlineMetrics;
	import pbengine.layout.style : Style, Spaces;
	import pbengine.layout.tokens : GlyphToken;
	import pbengine.surface : maxSurfaceDimension;
	import std.algorithm.comparison : min, max;

nothrow:
	/// A replacement is a block, independent of the source element's
	/// inline/block display default. It inherits the resolved box margins.
	bool paintObject(NodeId id, Style parent, Style s, uint width, uint height)
	{
		at = id;
		if (!width || !height)
			return fail(LayoutError.objectProvider);
		if (!flush(parent) || !growY(s.marginTop) || !markersAtTop())
			return false;
		if (cast(ulong) height + s.marginBottom > options.maxHeight - y)
			return fail(LayoutError.limit);
		++result.blocks;
		++result.objects;
		const long top = cast(long) y - options.scrollY;
		const long bottom = top + height;
		if (!measuring && top < surface.height && bottom > 0) {
			const visibleTop = cast(uint) max(0L, top);
			const visibleBottom = cast(uint) min(cast(long) surface.height, bottom);
			const box = LayoutObjectBox(left + cast(int) s.marginLeft,
					cast(int) top, width, height, visibleTop, visibleBottom - visibleTop);
			if (!objects.blocks.paintBlock(doc, id, box, *surface))
				return fail(LayoutError.objectProvider);
			if (!linkBox(activeLink, box.x, cast(long) box.x + box.width, top, bottom))
				return false;
			++result.visibleObjects;
		}
		return growY(height) && growY(s.marginBottom);
	}

	bool appendInline(NodeId id, Style style, LayoutInlineMetrics metrics)
	{
		const width = cast(uint)(right - left);
		if (!metrics.width || metrics.width > width || metrics.ascent > maxSurfaceDimension
				|| metrics.descent > maxSurfaceDimension || !cast(ulong)(metrics.ascent + metrics.descent)
				|| cast(ulong) metrics.ascent + metrics.descent > maxSurfaceDimension)
			return fail(LayoutError.objectProvider);
		GlyphToken token;
		token.inlineNode = id;
		token.linkNode = activeLink;
		token.advance64 = cast(int) metrics.width * 64;
		token.ascent = cast(int) metrics.ascent;
		token.descent = cast(int) metrics.descent;
		if (style.spaces == Spaces.normal)
			return storeWord(token);
		// Even a preformatted inline replacement is atomic; it never
		// gets split/clipped horizontally simply to fit a partial line.
		if (!commitWord(style))
			return false;
		pending = false;
		return appendToken(token, true, style);
	}

	bool inlineDecision(NodeId id, uint fontPx, uint width,
			out LayoutInlineStatus status, out LayoutInlineMetrics metrics)
	{
		if (queryMemo !is null && !measuring) {
			TableQueryAnswer answer;
			if (!queryMemo.replay(id, TableQueryKind.inlineFlow, fontPx, width, answer))
				return fail(LayoutError.table);
			status = cast(LayoutInlineStatus) answer.status;
			metrics = LayoutInlineMetrics(answer.first, answer.second, answer.third);
		} else {
			status = objects.inlines.queryInline(doc, id, fontPx, width, metrics);
			if (queryMemo !is null && !queryMemo.append(TableQueryAnswer(id,
					TableQueryKind.inlineFlow, fontPx, width, cast(ubyte) status,
					metrics.width, metrics.ascent, metrics.descent)))
				return fail(LayoutError.limit);
		}
		return true;
	}

	bool blockDecision(NodeId id, uint width, out LayoutObjectStatus status, out uint height)
	{
		if (queryMemo !is null && !measuring) {
			TableQueryAnswer answer;
			if (!queryMemo.replay(id, TableQueryKind.block, 0, width, answer))
				return fail(LayoutError.table);
			status = cast(LayoutObjectStatus) answer.status;
			height = answer.first;
		} else {
			status = objects.blocks.queryBlock(doc, id, width, height);
			if (queryMemo !is null && !queryMemo.append(TableQueryAnswer(id,
					TableQueryKind.block, 0, width, cast(ubyte) status, height, 0, 0)))
				return fail(LayoutError.limit);
		}
		return true;
	}

	/// Reports the visible part of a laid-out block spanning `documentTop`
	/// to the current flow position.
	bool observeBlock(NodeId id, int x, uint width, uint documentTop)
	{
		if (objects.blockObserver is null || y <= documentTop)
			return true;
		const uint height = y - documentTop;
		const long top = cast(long) documentTop - options.scrollY, bottom = top + height;
		if (top >= surface.height || bottom <= 0)
			return true;
		const visibleTop = cast(uint) max(0L, top);
		const visibleBottom = cast(uint) min(cast(long) surface.height, bottom);
		const box = LayoutObjectBox(x, cast(int) top, width, height, visibleTop,
				visibleBottom - visibleTop);
		return objects.blockObserver.observeBlock(doc, id, box) || fail(LayoutError.objectProvider);
	}
}
