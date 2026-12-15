/// Section-local DOMs remain independent while their exact visible pixel
/// slices form one continuous viewport. Only visible sections (plus bounds
/// needed for a crossing) are parsed or laid out; no whole-book bitmap.
module dreader.media.continuous;

import md = reader.markdown;
import reader.navigation : Position;
import pbengine.dom : Document;
import pbengine.html : HtmlDiagnostic;
import pbengine.css : StyleSheet;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import pbengine.layout : LayoutOptions, LayoutResult, LayoutAnchor;
import dreader.media.layout : layoutMedia;
import dreader.media.provider : MediaBlocks;
import dreader.media.types : PendingMedia, MediaMetrics;
import dreader.diagrams.provider : PendingDiagram, DiagramMetrics;
import dreader.images.local : ImageMetrics;
import dreader.media.view.objects : ViewObject;
import dreader.media.view.links : ViewLink;
import dreader.media.controller : NativeRenderQueue, QueueEvent;
import dreader.session.text : parseSection;
import dreader.session.details : DetailsState;
import std.algorithm.comparison : min, max;
import std.math : isFinite;

struct ContinuousPart {
	size_t section;
	Document tree;
	size_t warnings;
	PendingDiagram[] mermaid;
	PendingMedia[] pending;
}

struct ContinuousFrame {
	Position top;
	LayoutOptions firstOptions;
	LayoutResult firstLayout;
	uint drawnRows;
	bool atEnd;
	size_t warnings;
	ContinuousPart[] parts;
	ViewObject[] objects;
	ViewLink[] links;
	MediaMetrics mediaMetrics;
	DiagramMetrics diagramMetrics;
	ImageMetrics imageMetrics;
}

private void accumulate(T)(ref T sum, T item)
{
	static foreach (i; 0 .. T.tupleof.length)
		sum.tupleof[i] += item.tupleof[i];
}

final class ContinuousViewport {
	/// Reader-chosen details state, applied to every section parsed here.
	DetailsState details;
	private uint[] heights;
	private GraySurface scratch;
	private ContinuousFrame published;
	// A measurement may parse one extra section. Retain only that DOM
	// between the measurement and the immediately following paint.
	private Document measuredTree;
	private size_t measuredSection = size_t.max;
	private size_t measuredWarnings;

	void reset(size_t sections = 0)
	{
		heights = sections ? new uint[sections] : null;
		published = ContinuousFrame.init;
		measuredTree = null;
		measuredSection = size_t.max;
		measuredWarnings = 0;
		scratch.dispose();
	}

	void invalidateHeights()
	{
		heights[] = 0;
	}

	@property const(ContinuousFrame) frame() const nothrow
	{
		return published;
	}

	bool document(const md.Document model, size_t section, out Document tree, out size_t warnings)
	{
		if (section >= model.sectionCount)
			return false;
		foreach (ref part; published.parts) {
			if (part.section == section) {
				// Parsed DOMs remain immutable after publication.
				tree = part.tree;
				warnings = part.warnings;
				return true;
			}
		}
		if (measuredSection == section && measuredTree !is null) {
			tree = measuredTree;
			warnings = measuredWarnings;
			return true;
		}
		HtmlDiagnostic diagnostic;
		if (!parseSection(model, section, tree, diagnostic))
			return false;
		if (details !is null)
			details.apply(section, tree);
		warnings = diagnostic.warnings;
		return true;
	}

	private bool resizeScratch(uint w, uint h)
	{
		return scratch.valid && scratch.width == w && scratch.height == h || scratch.create(w, h);
	}

	private uint measuredHeight(const md.Document model, size_t section, const StyleSheet style,
			ref Font regular, ref Font mono, MediaBlocks media, LayoutOptions base, uint width)
	{
		if (section >= heights.length)
			return 0;
		if (heights[section])
			return heights[section];
		Document tree;
		size_t warns;
		if (!document(model, section, tree, warns) || !resizeScratch(width, 1))
			return 0;
		base.scrollY = 0;
		base.targetAnchor = LayoutAnchor.init;
		LayoutResult measured;
		if (!layoutMedia(tree, style, scratch, regular, mono, media, base, measured))
			return 0;
		measuredTree = tree;
		measuredSection = section;
		measuredWarnings = warns;
		return heights[section] = max(1u, measured.contentHeight);
	}

	/// Advance by distance in document pixels; section boundaries are not
	/// navigational stops. Height probes use a one-row viewport, so they
	/// cannot start background jobs for the intervening offscreen sections.
	bool seek(const md.Document model, Position start, double delta, const StyleSheet style,
			ref Font regular, ref Font mono, MediaBlocks media, LayoutOptions base,
			uint width, uint viewHeight, out Position result)
	{
		if (start.section >= model.sectionCount || !delta.isFinite)
			return false;
		// Physical gestures and keyboard steps are viewport-sized. Bound
		// accidental huge inputs without scanning an entire large book.
		double local = start.offset + max(-4.0 * viewHeight, min(4.0 * viewHeight, delta));
		size_t section = start.section;
		while (local < 0 && section) {
			--section;
			const h = measuredHeight(model, section, style, regular, mono, media, base, width);
			if (!h)
				return false;
			local += h;
		}
		if (local < 0)
			local = 0;
		for (;;) {
			const h = measuredHeight(model, section, style, regular, mono, media, base, width);
			if (!h)
				return false;
			if (local < h || section + 1 == model.sectionCount) {
				result = Position(section, min(local, cast(double)(h - 1)));
				return true;
			}
			local -= h;
			++section;
		}
	}

	private bool compose(const md.Document model, Position requested, Document candidate, size_t candidateWarnings,
			LayoutAnchor anchor, const StyleSheet style, ref Font regular, ref Font mono, MediaBlocks media,
			LayoutOptions base, ref GraySurface output, out ContinuousFrame draft)
	{
		output.clear(base.background);
		uint y;
		foreach (section; requested.section .. model.sectionCount) {
			if (y == output.height)
				break;
			const first = section == requested.section;
			Document tree;
			size_t warns;
			if (first && candidate !is null) {
				tree = candidate;
				warns = candidateWarnings;
			} else if (!document(model, section, tree, warns))
				return false;

			const rows = output.height - y;
			if (!resizeScratch(output.width, rows))
				return false;
			auto next = base;
			next.scrollY = first ? cast(uint) requested.offset : 0;
			next.targetAnchor = first ? anchor : LayoutAnchor.init;
			LayoutResult layout;
			if (!layoutMedia(tree, style, scratch, regular, mono, media, next, layout))
				return false;
			if (first) {
				// An inline-image/formula cache may publish concurrently.
				// Revalidate the target after an adjusted paint; never
				// subtract an old offset from newly shrunken section rows.
				bool stable;
				foreach (_; 0 .. 3) {
					const sectionHeight = max(1u, layout.contentHeight);
					if (anchor.node && !layout.targetAnchorFound)
						return false;
					const desired = anchor.node ? cast(long) layout.targetAnchorDocumentY - anchor.screenY
						: cast(long) requested.offset;
					const adjusted = cast(uint) max(0L, min(cast(long) sectionHeight - 1, desired));
					if (adjusted == next.scrollY) {
						stable = true;
						break;
					}
					next.scrollY = adjusted;
					if (!layoutMedia(tree, style, scratch, regular, mono, media, next, layout))
						return false;
				}
				if (!stable)
					return false;
				draft.top = Position(section, next.scrollY);
				draft.firstOptions = next;
				draft.firstLayout = layout;
			}
			heights[section] = max(1u, layout.contentHeight);
			if (next.scrollY >= heights[section])
				return false;
			const available = heights[section] - next.scrollY;
			const count = min(rows, available);
			const bytes = cast(size_t) count * output.width;
			const destination = cast(size_t) y * output.width;
			output.pixels[destination .. destination + bytes] = scratch.pixels[0 .. bytes];

			// Each pending record belongs to this specific immutable DOM.
			draft.parts ~= ContinuousPart(section, tree, warns,
					media.mermaidPending.dup, media.pending.dup);
			draft.warnings += warns;
			accumulate(draft.mediaMetrics, media.stats);
			accumulate(draft.diagramMetrics, media.mermaidStats);
			accumulate(draft.imageMetrics, media.imageStats);
			if (!first) {
				// Keep top-section anchors and contentHeight local; sum
				// view metrics for all independently laid-out slices.
				static foreach (name; [
					"glyphs", "paintedGlyphs", "lines", "blocks",
					"clippedLines", "horizontalOverflowLines", "forcedWordSplits",
					"opportunityBreaks", "unsupportedElements",
					"unsupportedProperties", "unsupportedValues",
					"missingMonoFont", "ignoredNonVisual", "inertLinks",
					"objects", "visibleObjects", "inlineObjects",
					"visibleInlineObjects", "inlineFallbacks",
					"visibleInlineFallbacks", "tables", "tableRows", "tableCells",
					"visibleTableRows", "shapedRuns", "shapedScalars",
					"shapedGlyphs", "shapingFallbackRuns",
					"unsupportedBidiRuns", "unsafeClusterWraps"
				])
					__traits(getMember, draft.firstLayout, name) += __traits(getMember,
							layout, name);
			}
			foreach (original; media.visibleObjects) {
				ViewObject item = original;
				item.section = section;
				item.box.y += cast(int) y;
				item.box.visibleTop += y;
				draft.objects ~= item;
			}
			foreach (original; media.visibleLinks) {
				ViewLink item = original;
				item.section = section;
				item.box.y += cast(int) y;
				item.box.visibleTop += y;
				draft.links ~= item;
			}
			y += count;
			if (section + 1 == model.sectionCount && count == available)
				draft.atEnd = true;
		}
		draft.drawnRows = y;
		return draft.parts.length != 0;
	}

	bool prepare(const md.Document model, Position requested, Document candidate, size_t candidateWarnings,
			LayoutAnchor anchor, const StyleSheet style, ref Font regular, ref Font mono, MediaBlocks media,
			LayoutOptions base, ref GraySurface output, out ContinuousFrame draft)
	{
		if (!compose(model, requested, candidate, candidateWarnings, anchor,
				style, regular, mono, media, base, output, draft))
			return false;
		if (draft.atEnd && draft.drawnRows < output.height && (draft.top.section || draft
				.top.offset)) {
			Position adjusted;
			if (!seek(model, draft.top, -cast(double)(output.height - draft.drawnRows),
					style, regular, mono, media, base, output.width, output.height, adjusted))
				return false;
			if (adjusted != draft.top) {
				ContinuousFrame shifted;
				if (!compose(model, adjusted, null, 0, LayoutAnchor.init,
						style, regular, mono, media, base, output, shifted))
					return false;
				draft = shifted;
			}
		}
		return true;
	}

	void publish(ContinuousFrame draft)
	{
		published = draft;
	}

	QueueEvent schedule(NativeRenderQueue jobs)
	{
		foreach (ref part; published.parts) {
			if (jobs.update(part.tree, part.mermaid, part.pending) == QueueEvent.failed)
				return QueueEvent.failed;
		}
		return jobs.busy ? QueueEvent.running : QueueEvent.idle;
	}

	ViewObject hit(int x, int y) const nothrow
	{
		ViewObject best;
		ulong area = ulong.max;
		foreach (ref const item; published.objects) {
			const ref b = item.box;
			if (x < b.x || cast(long) x >= cast(long) b.x + b.width || y < 0
					|| cast(uint) y < b.visibleTop
					|| cast(ulong) y >= cast(ulong) b.visibleTop + b.visibleHeight)
				continue;
			const a = cast(ulong) b.width * b.visibleHeight;
			if (a < area) {
				best = item;
				area = a;
			}
		}
		return best;
	}
}
