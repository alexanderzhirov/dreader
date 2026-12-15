/// The document flow: walks the DOM, decides each element's box (text,
/// replacement, table or ordinary block) and composes every layout concern.
/// One instance per pass; table cells use nested copies sharing buffers.
module pbengine.layout.document_flow;

import pbengine.layout.flow_state : FlowState;
import pbengine.layout.glyph_measure : GlyphMeasuring;
import pbengine.layout.line_packing : LinePacking;
import pbengine.layout.line_paint : LinePainting;
import pbengine.layout.text_emission : TextEmission;
import pbengine.layout.list_markers : ListMarkers;
import pbengine.layout.object_placement : ObjectPlacement;
import pbengine.layout.table_painting : TablePainting;
import pbengine.layout.disclosure : Disclosure, detailsSummary, summaryDetails,
	detailsOpen, closedMarker, openMarker;

package(pbengine.layout):

final class DocumentFlow {
	mixin FlowState;
	mixin GlyphMeasuring;
	mixin LinePacking;
	mixin LinePainting;
	mixin TextEmission;
	mixin ListMarkers;
	mixin ObjectPlacement;
	mixin TablePainting;
	mixin Disclosure;

	import pbengine.dom : Document, NodeId, NodeKind, invalidNode, asciiEqual;
	import pbengine.css : StyleSheet;
	import pbengine.font : Font;
	import pbengine.surface : GraySurface;
	import pbengine.table : TableIssue;
	import pbengine.typography : TextShaper;
	import pbengine.layout.types : LayoutError, LayoutOptions, LayoutResult,
		LayoutInlineStatus, LayoutInlineMetrics, LayoutObjectStatus;
	import pbengine.layout.providers : LayoutObjectProvider;
	import pbengine.layout.style : Style, Display;
	import pbengine.layout.text : oneOf;
	import pbengine.layout.tokens : InlineFallback, TokenBuffer;
	import std.bitmanip : BitArray;
	import std.algorithm.comparison : min, max;

	/// Starts a pass at the top margin of an already cleared surface.
	this(const Document document, const StyleSheet styles, GraySurface* target, Font* regularFont, Font* monoFont,
			LayoutResult* output, LayoutOptions layoutOptions,
			LayoutObjectProvider providers, TextShaper* textShaper, BitArray observed) nothrow
	{
		doc = document;
		sheet = styles;
		surface = target;
		regular = regularFont;
		fixed = monoFont;
		result = output;
		options = layoutOptions;
		objects = providers;
		shaper = textShaper;
		observedFallbacks = observed;
		line = new TokenBuffer(options.maxLineGlyphs);
		word = new TokenBuffer(options.maxLineGlyphs);
		left = cast(int) options.margin;
		right = cast(int)(surface.width - options.margin);
		y = options.margin;
	}

	/// Continues in a nested context with this flow's complete state.
	private this(DocumentFlow parent) nothrow
	{
		this.tupleof = parent.tupleof;
		markers = null; // the item's marker stays with the outer flow
	}

	DocumentFlow nested() nothrow
	{
		return new DocumentFlow(this);
	}

nothrow:
	/// Lays out `root` and closes the final line and bottom margin.
	bool run(NodeId root, Style initial)
	{
		return visit(root, initial, 0) && flush(initial) && growY(options.margin);
	}

	bool children(NodeId id, Style style, uint depth)
	{
		const ordered = asciiEqual(doc.name(id), "ol");
		uint index = ordered ? listStart(id) - 1 : 0;
		// The last number is the widest: every item's text starts after it.
		uint last = index;
		if (ordered)
			for (NodeId child = doc.node(id).firstChild; child != invalidNode; child = doc.node(child)
					.nextSibling)
				if (asciiEqual(doc.name(child), "li"))
					++last;
		for (NodeId child = doc.node(id).firstChild; child != invalidNode; child = doc.node(child)
				.nextSibling) {
			uint marker = 0;
			if (asciiEqual(doc.name(child), "li"))
				marker = ++index;
			if (!visit(child, style, depth + 1, marker, ordered, last))
				return false;
		}
		return true;
	}

	bool visit(NodeId id, Style parent, uint depth, uint listIndex = 0,
			bool ordered = false, uint listLast = 0)
	{
		at = id;
		if (depth > options.maxDepth)
			return fail(LayoutError.limit);
		auto n = doc.node(id);
		if (n is null)
			return fail(LayoutError.invalid);
		if (n.kind == NodeKind.text)
			return visitText(id, parent);
		if (n.kind == NodeKind.comment || n.kind == NodeKind.doctype)
			return true;
		if (n.kind == NodeKind.document)
			return children(id, parent, depth);
		const tag = doc.name(id);
		if (oneOf!("script", "style", "title", "head", "meta", "link", "base", "template")(tag)) {
			++result.ignoredNonVisual;
			return true; // no loading or script execution
		}
		Style s;
		if (!resolveStyle(tag, parent, s))
			return false;
		if (s.display == Display.none)
			return true;
		const previousLink = activeLink;
		scope (exit)
			activeLink = previousLink;
		if (asciiEqual(tag, "a")) {
			// A plain layout remains inert. The optional observer exposes
			// native hit geometry; only the document reader decides what
			// local targets it is allowed to open.
			++result.inertLinks; // layout itself never navigates
			if (objects.links !is null)
				activeLink = id;
			// Links with a destination are underlined; named anchors are not.
			if (doc.attribute(id, "href").length)
				s.underline = true;
		}
		// A summary (marker and label) is the tap target of its details.
		if (asciiEqual(tag, "summary") && objects.links !is null)
			activeLink = id;
		// Task checkbox glyphs (□/■) exist in the monospace face only.
		if (asciiEqual(tag, "span") && taskCheck(id))
			s.mono = true;
		final switch (offerToProviders(id, parent, s, depth)) {
		case Offer.accepted:
			return true;
		case Offer.failed:
			return false;
		case Offer.declined:
			return visitElement(id, tag, parent, s, depth,
					listIndex, ordered, listLast);
		}
	}

private:
	/// First number of an ordered list (`start`, default 1, bounded).
	uint listStart(NodeId id)
	{
		const(char)[] raw;
		if (!doc.getAttribute(id, "start", raw) || !raw.length || raw.length > 9)
			return 1;
		uint value;
		foreach (c; raw) {
			if (c < '0' || c > '9')
				return 1;
			value = value * 10 + (c - '0');
		}
		return value ? value : 1;
	}

	bool taskCheck(NodeId span)
	{
		const(char)[] cls;
		return doc.getAttribute(span, "class", cls) && asciiEqual(cls, "task-check");
	}

	/// The Markdown model marks task items with a leading checkbox span.
	bool taskItem(NodeId li)
	{
		for (NodeId child = doc.node(li).firstChild; child != invalidNode; child = doc.node(child)
				.nextSibling) {
			auto n = doc.node(child);
			if (n.kind == NodeKind.text && !doc.text(child).length)
				continue;
			if (n.kind != NodeKind.element)
				return false;
			return asciiEqual(doc.name(child), "span") && taskCheck(child);
		}
		return false;
	}

	/// Vertical rule at the left of a quotation; a GitHub alert
	/// (`data-pb740-alert`) gets a heavier black rule.
	void quoteBar(NodeId id, int blockLeft, Style s, uint blockTop)
	{
		if (measuring || y <= blockTop)
			return;
		const(char)[] kind;
		const alert = doc.getAttribute(id, "data-pb740-alert", kind);
		const width = alert ? max(4u, s.size / 7) : max(2u, s.size / 12);
		const ubyte shade = alert ? 0 : 0x8c;
		const long x = cast(long) blockLeft + s.marginLeft / 4;
		long top = cast(long) blockTop - options.scrollY, bottom = cast(long) y - options.scrollY;
		top = max(top, 0L);
		bottom = min(bottom, cast(long) surface.height);
		if (bottom <= top || x < 0 || x + width > surface.width)
			return;
		surface.fillRect(cast(int) x, cast(int) top, cast(int) width,
				cast(int)(bottom - top), shade);
	}

	/// Light frame around a code block so the code area reads as one box.
	/// `top`/`bottom` are document rows of the block including its padding;
	/// a block split across pages shows the parts of the frame in view.
	void codeFrame(int frameLeft, int frameRight, uint top, uint bottom, Style s)
	{
		if (measuring || bottom <= top || frameRight - frameLeft < 2)
			return;
		enum ubyte shade = 0xb4;
		const int line = cast(int) max(1u, s.size / 24);
		const long y0 = cast(long) top - options.scrollY, y1 = cast(long) bottom - options.scrollY;
		const long from = max(y0, 0L), to = min(y1, cast(long) surface.height);
		if (to <= from)
			return;
		const int height = cast(int)(to - from), width = frameRight - frameLeft;
		surface.fillRect(frameLeft, cast(int) from, line, height, shade);
		surface.fillRect(frameRight - line, cast(int) from, line, height, shade);
		if (y0 >= 0)
			surface.fillRect(frameLeft, cast(int) y0, width, line, shade);
		if (y1 <= surface.height)
			surface.fillRect(frameLeft, cast(int)(y1 - line), width, line, shade);
	}

	/// Outcome of offering an element to the inline and block providers.
	enum Offer : ubyte {
		declined,
		accepted,
		failed
	}

	bool visitText(NodeId id, Style parent)
	{
		auto bytes = doc.text(id);
		const(ubyte)[] colors;
		if (objects.textColors !is null) {
			colors = objects.textColors.textColors(doc, id);
			if (colors.length && colors.length != bytes.length)
				return fail(LayoutError.objectProvider);
		}
		return emit(bytes, parent, colors, id);
	}

	/// Inline replacement, inline source fallback, then block replacement.
	Offer offerToProviders(NodeId id, Style parent, Style s, uint depth)
	{
		if (s.display == Display.inlineFlow && objects.inlines !is null) {
			const width = cast(uint)(right - left);
			LayoutInlineMetrics metrics;
			LayoutInlineStatus status;
			if (!inlineDecision(id, s.size, width, status, metrics))
				return Offer.failed;
			switch (status) {
			case LayoutInlineStatus.unhandled:
				break;
			case LayoutInlineStatus.handled:
				return appendInline(id, s,
						metrics) ? Offer.accepted : Offer.failed;
			case LayoutInlineStatus.sourceFallback: {
					++result.inlineFallbacks;
					const previous = activeFallback;
					activeFallback = InlineFallback(id, s.size, width);
					scope (exit)
						activeFallback = previous;
					return children(id, s, depth) ? Offer.accepted : Offer.failed;
				}
			default:
				fail(LayoutError.objectProvider);
				return Offer.failed;
			}
		}
		if (objects.blocks !is null) {
			const available = cast(long) right - left - s.marginLeft - s.marginRight;
			const width = available > 0 ? cast(uint) available : 0;
			uint height;
			LayoutObjectStatus status;
			if (!blockDecision(id, width, status, height))
				return Offer.failed;
			switch (status) {
			case LayoutObjectStatus.unhandled:
				break;
			case LayoutObjectStatus.handled:
				return paintObject(id, parent, s,
						width, height) ? Offer.accepted : Offer.failed;
			default:
				fail(LayoutError.objectProvider);
				return Offer.failed;
			}
		}
		return Offer.declined;
	}

	bool visitElement(NodeId id, const(char)[] tag, Style parent, Style s,
			uint depth, uint listIndex, bool ordered, uint listLast)
	{
		if (asciiEqual(tag, "table"))
			return paintTable(id, parent, s, depth);
		if (oneOf!("thead", "tbody", "tfoot", "tr", "th", "td", "caption")(tag)) {
			result.tableIssue = TableIssue.structure;
			return fail(LayoutError.table);
		}
		if (s.display == Display.inlineFlow && s.hasMargins) {
			unsupportedProperty("inline margins", true);
			s.clearMargins();
		}
		if (asciiEqual(tag, "br"))
			return flush(s, true);
		const bool known = oneOf!("html", "body", "main", "article", "section", "div",
				"header", "footer", "aside", "p", "pre", "blockquote", "ul",
				"ol", "li", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "span",
				"code", "kbd", "samp", "small", "a", "strong", "b", "details",
				"summary", "em", "i", "cite", "var", "del", "s", "strike", "sup", "sub")(tag);
		if (!known)
			unsupportedElement();
		if (oneOf!("img", "svg", "video", "audio", "iframe", "object", "embed", "input")(tag)) {
			// Image alt is honest text fallback, not an image placeholder.
			if (asciiEqual(tag, "img"))
				return emit(doc.attribute(id, "alt"), s);
			return true;
		}
		const bool block = s.display == Display.blockFlow;
		const oldLeft = left, oldRight = right;
		const oldAlignment = alignment;
		uint blockTop;
		if (block) {
			if (!flush(parent) || !growY(s.marginTop))
				return false;
			++result.blocks;
			if (cast(long) oldLeft + s.marginLeft >= cast(long) oldRight - s.marginRight)
				return fail(LayoutError.narrowBox);
			left = oldLeft + cast(int) s.marginLeft;
			right = oldRight - cast(int) s.marginRight;
			alignment = s.alignment;
			blockTop = y;
		}
		// A code block keeps its text inside a framed box with inner padding.
		uint codePad;
		if (block && asciiEqual(tag, "pre")) {
			codePad = max(4u, s.size / 3);
			if (cast(long) left + 2 * codePad < cast(long) right) {
				if (!growY(codePad))
					return false;
				left += codePad;
				right -= codePad;
			} else
				codePad = 0;
		}
		if (asciiEqual(tag, "hr")) {
			const long row = cast(long) y - options.scrollY;
			if (row >= 0 && row < surface.height)
				surface.fillRect(left, cast(int) row, right - left, 1, s.shade);
			if (!growY(1))
				return false;
		} else if (asciiEqual(tag, "details")) {
			if (!visitDetails(id, s, depth))
				return false;
		} else if (asciiEqual(tag, "summary")) {
			if (!visitSummary(id, s, depth))
				return false;
		} else {
			// A task item shows its checkbox instead of a bullet or number.
			const outer = markers.length;
			if (asciiEqual(tag, "li") && !taskItem(id)
					&& !beginItemMarker(listIndex ? listIndex : 1, listLast, ordered, s))
				return false;
			if (!children(id, s, depth))
				return false;
			// An item that has no line of its own still shows its marker.
			if (itemMarkerPending(outer) && !flush(s, true))
				return false;
		}
		if (block) {
			at = id;
			if (!flush(s))
				return false;
			if (asciiEqual(tag, "blockquote"))
				quoteBar(id, oldLeft, s, blockTop);
			if (codePad) {
				if (!growY(codePad))
					return false;
				codeFrame(oldLeft + cast(int) s.marginLeft,
						oldRight - cast(int) s.marginRight, blockTop, y, s);
			}
			if (!measuring && !observeBlock(id, left, cast(uint)(right - left), blockTop))
				return false;
			if (!growY(s.marginBottom))
				return false;
			left = oldLeft;
			right = oldRight;
			alignment = oldAlignment;
		}
		return true;
	}
}
