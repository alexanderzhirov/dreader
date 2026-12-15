/// Commits a packed line: vertical metrics, target anchor lookup, glyph and
/// inline painting clipped to the block box, link runs and fallback
/// observation. Measuring passes only advance the flow.
module pbengine.layout.line_paint;

package(pbengine.layout):

mixin template LinePainting() {
	import pbengine.font : GlyphView;
	import pbengine.surface : maxSurfaceDimension;
	import pbengine.dom : NodeId;
	import pbengine.layout.types : LayoutError, LayoutAnchor, LayoutObjectBox,
		LayoutInlineBox, LayoutInlineMetrics;
	import pbengine.layout.style : Style, Alignment;
	import pbengine.layout.text : pixelRound, white;
	import pbengine.layout.tokens : GlyphToken, InlineFallback;
	import std.algorithm.comparison : min, max;

nothrow:
	/// Reports a painted fallback element once per layout pass.
	bool observeInline(InlineFallback info)
	{
		if (!info.node)
			return true;
		if (info.node >= observedFallbacks.length)
			return fail(LayoutError.objectProvider);
		if (observedFallbacks[info.node])
			return true;
		at = info.node;
		if (objects.inlineFallbacks !is null && !objects.inlineFallbacks.observeInlineFallback(doc,
				info.node, info.fontPx, info.availableWidth))
			return fail(LayoutError.objectProvider);
		observedFallbacks[info.node] = true;
		++result.visibleInlineFallbacks;
		return true;
	}

	bool paintInline(ref GlyphToken token, int pen, long baseline)
	{
		const long top = baseline - token.ascent, bottom = baseline + token.descent;
		const int width = token.advance64 / 64;
		const int clippedLeft = max(left, pen), clippedRight = min(right, pen + width);
		if (top >= surface.height || bottom <= 0 || clippedLeft >= clippedRight)
			return true;
		const auto visibleTop = cast(uint) max(0L, top),
			visibleBottom = cast(uint) min(cast(long) surface.height, bottom);
		const box = LayoutInlineBox(pen, cast(int) top, cast(int) baseline,
				LayoutInlineMetrics(cast(uint) width, cast(uint) token.ascent,
					cast(uint) token.descent), clippedLeft, clippedRight,
				visibleTop, visibleBottom - visibleTop);
		at = token.inlineNode;
		if (!objects.inlines.paintInline(doc, token.inlineNode, box, *surface))
			return fail(LayoutError.objectProvider);
		++result.visibleInlineObjects;
		return true;
	}

	/// Clipped geometry of one wrapped link run.
	bool linkBox(NodeId node, long x1, long x2, long top, long bottom)
	{
		if (!node || objects.links is null || measuring)
			return true;
		const x = max(cast(long) left, min(x1, x2)), end = min(cast(long) right, max(x1, x2));
		const y = max(0L, top), last = min(cast(long) surface.height, bottom);
		if (end <= x || last <= y)
			return true;
		const box = LayoutObjectBox(cast(int) x, cast(int) y,
				cast(uint)(end - x), cast(uint)(last - y), cast(uint) y, cast(uint)(last - y));
		return objects.links.observeLink(doc, node, box) || fail(LayoutError.objectProvider);
	}

	/// Records the requested anchor's baseline when it lies in this line.
	void findTargetAnchor(uint documentBaseline)
	{
		if (!options.targetAnchor.node || result.targetAnchorFound)
			return;
		foreach (const ref token; line[]) {
			if (!token.inlineNode && !token.fallback.node && token.textNode == options.targetAnchor.node
					&& options.targetAnchor.byteOffset >= token.byteOffset
					&& options.targetAnchor.byteOffset < token.byteEnd && !white(token.cp)) {
				result.targetAnchorFound = true;
				result.targetAnchorDocumentY = documentBaseline;
				break;
			}
		}
	}

	/// Blends one glyph's coverage clipped to columns `clipLeft .. clipRight`
	/// (the block box); `painted` reports ink.
	bool paintGlyph(ref GlyphToken token, long pen64, long baseline, int clipLeft,
			int clipRight, out bool painted)
	{
		if (!token.font.setSize(token.size))
			return fail(LayoutError.font);
		GlyphView g;
		if (!(token.indexed ? token.font.glyphByIndex(token.glyphIndex,
				g) : token.font.glyph(token.cp, g)))
			return fail(LayoutError.font);
		if (!g.width || !g.rows)
			return true;
		if (g.buffer is null || g.pixelMode != 2 || g.numGrays != 256 || g.pitch == 0
				|| g.pitch == int.min || g.width > maxSurfaceDimension
				|| g.rows > maxSurfaceDimension)
			return fail(LayoutError.font);
		const stride = cast(uint)(g.pitch < 0 ? -g.pitch : g.pitch);
		if (stride < g.width)
			return fail(LayoutError.font);
		const glyphPen = pixelRound(pen64 + token.offsetX64);
		const glyphBaseline = cast(long) pixelRound(baseline * 64 - token.offsetY64);
		// Synthetic bold: repeat the coverage shifted right by about 1/20 em.
		const passes = token.bold ? 1 + max(1u, token.size / 20) : 1;
		// Clip to the actual block box, not merely viewport.
		foreach (row; 0 .. g.rows) {
			long py = glyphBaseline - g.top + row;
			if (py < 0 || py >= surface.height)
				continue;
			auto mask = g.buffer + cast(size_t)(g.pitch < 0 ? g.rows - 1 - row : row) * stride;
			// Synthetic oblique: about 0.2 px right per px above the baseline.
			const slant = token.italic ? cast(long)((glyphBaseline - py) * 13 / 64) : 0;
			foreach (shift; 0 .. passes)
				foreach (col; 0 .. g.width) {
					long px = cast(long) glyphPen + g.left + col + shift + slant;
					if (mask[col] && px >= clipLeft && px < clipRight && px >= 0
							&& px < surface.width) {
						surface.blend(cast(int) px, cast(int) py, token.shade, mask[col]);
						painted = true;
					}
				}
		}
		return true;
	}

	/// Strikethrough segment of one token (gaps included, so the line is
	/// continuous across struck words), clipped to the block box.
	void strikeThrough(const ref GlyphToken token, long from, long to, long baseline)
	{
		const thickness = max(1u, token.size / 18);
		const long top = baseline - cast(long)(token.size * 3 / 10);
		const long x0 = max(from, cast(long) left), x1 = min(to, cast(long) right);
		if (x1 <= x0)
			return;
		foreach (row; top .. top + thickness) {
			if (row < 0 || row >= surface.height)
				continue;
			foreach (x; max(x0, 0L) .. min(x1, cast(long) surface.width))
				surface.blend(cast(int) x, cast(int) row, token.shade, 255);
		}
	}

	/// Underline segment of one link token (gaps between the link's words
	/// included, so the line is continuous), below the baseline and clipped
	/// to the block box.
	void underline(const ref GlyphToken token, long from, long to, long baseline)
	{
		const thickness = max(1u, token.size / 16);
		const long top = baseline + max(1L, cast(long)(token.size / 10));
		const long x0 = max(from, cast(long) left), x1 = min(to, cast(long) right);
		if (x1 <= x0)
			return;
		foreach (row; top .. top + thickness) {
			if (row < 0 || row >= surface.height)
				continue;
			foreach (x; max(x0, 0L) .. min(x1, cast(long) surface.width))
				surface.blend(cast(int) x, cast(int) row, token.shade, 255);
		}
	}

	bool paintLine(bool force, Style fallback)
	{
		if (line.empty && !force)
			return true;
		const oldAt = at;
		scope (exit)
			at = oldAt;
		int up = !line.empty ? ascent : cast(int) fallback.size,
			down = !line.empty ? descent : cast(int) fallback.size / 4 + 2;
		// The first line of a list item carries the item's marker.
		markerExtent(up, down);
		const uint height = max(cast(uint)(up + down),
				fallback.size * options.minLineHeightPercent / 100);
		const uint documentBaseline = y + cast(uint) up;
		const long baseline = cast(long) documentBaseline - options.scrollY;
		const long screenTop = cast(long) y - options.scrollY, screenBottom = screenTop + height;
		++result.lines;
		if (lineWidth64 > available64)
			++result.horizontalOverflowLines;
		if (screenTop < 0 || screenBottom > surface.height)
			++result.clippedLines;
		if (measuring) {
			resetLine();
			return settleMarkers(baseline) && growY(height);
		}
		findTargetAnchor(documentBaseline);
		if (screenBottom > 0 && screenTop < surface.height) {
			long pen64 = cast(long) left * 64;
			// Keep the established integer alignment for fixed-pitch text.
			const spare = (available64 - lineWidth64) / 64;
			if (spare > 0) {
				if (alignment == Alignment.center)
					pen64 += (spare / 2) * 64;
				else if (alignment == Alignment.right)
					pen64 += spare * 64;
			}
			NodeId link;
			long linkLeft, linkRight;
			foreach (ref token; line[]) {
				const pen = pixelRound(pen64);
				if (pen >= right && !token.indexed)
					break;
				// Link geometry follows actual wrapped runs, not a union
				// across lines (which would make unrelated text clickable).
				if (token.linkNode || link) {
					const next = pixelRound(pen64 + token.advance64);
					if (token.linkNode != link) {
						if (!linkBox(link, linkLeft, linkRight, screenTop, screenBottom))
							return false;
						link = token.linkNode;
						linkLeft = min(pen, next);
						linkRight = max(pen, next);
					} else {
						linkLeft = min(linkLeft, cast(long) min(pen, next));
						linkRight = max(linkRight, cast(long) max(pen, next));
					}
				}
				if (token.inlineNode) {
					if (!paintInline(token, pen, baseline))
						return false;
					pen64 += token.advance64;
					continue;
				}
				bool painted;
				if (!paintGlyph(token, pen64, baseline, left, right, painted))
					return false;
				if (token.strike)
					strikeThrough(token, pen, pixelRound(pen64 + token.advance64), baseline);
				if (token.underline)
					underline(token, pen, pixelRound(pen64 + token.advance64), baseline);
				if (painted) {
					++result.paintedGlyphs;
					if (token.fallback.node) {
						if (!observeInline(token.fallback))
							return false;
					} else if (!result.firstVisibleAnchor.node
							&& token.textNode && !white(token.cp))
						result.firstVisibleAnchor = LayoutAnchor(token.textNode,
								token.byteOffset, cast(int) baseline);
				}
				pen64 += token.advance64;
			}
			if (!linkBox(link, linkLeft, linkRight, screenTop, screenBottom))
				return false;
		}
		resetLine();
		return settleMarkers(baseline) && growY(height);
	}

	void resetLine()
	{
		line.clear();
		lineWidth64 = ascent = descent = 0;
	}
}
