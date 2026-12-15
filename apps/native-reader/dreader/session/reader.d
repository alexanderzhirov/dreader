// Reusable headless native Markdown reading session. No UI, JS VM or
// reference renderer in this foreground: media work stays in child jobs.
module dreader.session.reader;

public import dreader.session.types : NativeSessionOptions, NativeSessionError,
	NativeSessionTick, defaultReaderStylesheet;
public import dreader.session.search : SearchResults, SearchHit, SearchError, maxSearchHits;
import dreader.session.search : searchDocument;
import dreader.session.text : parseSection, fragmentTextAnchor, validAnchorByte, decodeFragment;
import dreader.session.details : DetailsState;
import dreader.session.paths : SessionPaths, sessionPathLimit;
import dreader.session.headings : HeadingLookup;
import dreader.diagrams.plan : DiagramPlan, DiagramPlanEntry;
import md = reader.markdown;
import reader.navigation : Position, PositionLoadResult, clampPosition,
	pageStep, stepSection, maxPositionOffset, loadPosition, savePosition;
import pbengine.dom : Document, NodeId, byteEqual;
import pbengine.html : HtmlDiagnostic;
import pbengine.css : StyleSheet, CssDiagnostic, parseStylesheet;
import pbengine.font : Font;
import pbengine.surface : GraySurface, maxSurfaceDimension;
import pbengine.layout : LayoutOptions, LayoutResult, LayoutAnchor;
import dreader.media.provider : MediaBlocks;
public import dreader.media.view.objects : ViewObject, ViewObjectKind;
public import dreader.media.view.links : ViewLink;
import dreader.media.view.links : hitLink;
import dreader.media.view.preview : previewObject;
public import dreader.media.view.vector : VectorPreview;
import dreader.media.types : MediaMetrics;
import dreader.diagrams.provider : DiagramMetrics;
import dreader.images.local : ImageMetrics;
import dreader.media.controller : NativeRenderQueue, QueueMetrics, QueueEvent;
import dreader.media.layout : layoutMediaAnchored;
import dreader.media.continuous : ContinuousViewport, ContinuousFrame;
import core.stdc.string : memcpy;
import std.algorithm.comparison : min, max;

private bool absolute(const(char)* path) pure nothrow @nogc
{
	return path !is null && path[0] == '/';
}

final class NativeReaderSession {
	private md.Document book;
	private HeadingLookup headingLookup;
	private Document tree;
	private StyleSheet style;
	private Font regular, mono;
	private GraySurface frame, staging;
	private MediaBlocks media;
	private NativeRenderQueue jobs;
	private SessionPaths paths;
	private string previewCache;
	private LayoutOptions viewport;
	private LayoutResult lastLayout;
	private Position current;
	private PositionLoadResult bookmarkStatus = PositionLoadResult.missing;
	private size_t warnings;
	private bool opened, background, mediaFrameValid, continuousMode,
		backgroundPrepared, backgroundPaused;
	private ContinuousViewport continuousView;
	private DetailsState details; // reader-chosen open state of details blocks
	private NativeSessionError failure;
	private DiagramPlan plan;
	private const(char)* detail;

	this()
	{
		headingLookup = new HeadingLookup;
		continuousView = new ContinuousViewport;
		details = new DetailsState;
		continuousView.details = details;
		media = new MediaBlocks;
		jobs = new NativeRenderQueue;
		paths = new SessionPaths;
	}

	/// Explicit close is mandatory before disposing filesystem paths or
	/// fonts. A GC finalizer must never block on a background worker.
	bool open(const(char)* absoluteMarkdownPath, const ref NativeSessionOptions options)
	{
		if (!openCore(absoluteMarkdownPath, options))
			return false;
		// On OOM the heading index deliberately stays in linear mode.
		headingLookup.rebuild(book);
		return true;
	}

	/// The UI validates a linked document and optional fragment in an
	/// isolated candidate session. Start its prepared queue only once the
	/// former document's workers have been closed.
	void startPreparedBackground()
	{
		if (!opened || !backgroundPrepared || background)
			return;
		background = true;
		schedule();
	}

	/// Suspension pauses admission, not ownership of running jobs. The
	/// platform also disarms its polling timer while hidden.
	void setBackgroundPaused(bool paused)
	{
		if (backgroundPaused == paused)
			return;
		backgroundPaused = paused;
		if (!paused && opened && background)
			schedule();
	}

	@property bool isOpen() const nothrow
	{
		return opened;
	}

	@property NativeSessionError errorCode() const nothrow
	{
		return failure;
	}

	const(char)* error() const nothrow
	{
		return detail is null ? "" : detail;
	}

	@property Position position() const nothrow
	{
		return current;
	}

	@property uint contentHeight() const nothrow
	{
		return opened ? lastLayout.contentHeight : 0;
	}

	@property uint maxScroll() const nothrow
	{
		if (!opened)
			return 0;
		if (continuousMode)
			return lastLayout.contentHeight ? lastLayout.contentHeight - 1 : 0;
		return lastLayout.contentHeight > frame.height ? lastLayout.contentHeight - frame.height : 0;
	}

	@property bool atDocumentEnd() const nothrow
	{
		return opened && (continuousMode ? continuousView.frame.atEnd
				: current.section + 1 == book.sectionCount && current.offset >= maxScroll);
	}

	@property const(md.Document) model() const nothrow
	{
		return opened ? book : null;
	}

	@property const(Document) currentTree() const nothrow
	{
		return opened ? tree : null;
	}

	@property const(GraySurface)* surface() const nothrow
	{
		return opened ? &frame : null;
	}

	@property const(LayoutResult) metrics() const nothrow
	{
		return lastLayout;
	}

	@property const(MediaMetrics) mediaStats() const nothrow
	{
		return continuousMode ? continuousView.frame.mediaMetrics : media.stats;
	}

	@property const(DiagramMetrics) mermaidStats() const nothrow
	{
		return continuousMode ? continuousView.frame.diagramMetrics : media.mermaidStats;
	}

	@property const(ImageMetrics) imageStats() const nothrow
	{
		return continuousMode ? continuousView.frame.imageMetrics : media.imageStats;
	}

	@property const(QueueMetrics) queueStats() const
	{
		return jobs.stats;
	}

	@property bool busy() const
	{
		return background && (jobs.busy || plan !is null && plan.pending);
	}

	@property bool visibleBusy() const
	{
		return background && jobs.visibleBusy;
	}

	@property const(DiagramPlanEntry)[] plannedDiagrams() const
	{
		return plan is null ? null : plan.discovered;
	}

	@property PositionLoadResult lastBookmarkLoad() const nothrow
	{
		return bookmarkStatus;
	}

	@property size_t htmlWarnings() const nothrow
	{
		return warnings;
	}

	@property const(char)* documentPath() const nothrow
	{
		return paths.document;
	}

	@property const(char)* bookmarkPath() const nothrow
	{
		return paths.bookmark;
	}

	private bool fail(NativeSessionError code, const(char)* message)
	{
		failure = code;
		detail = message;
		return false;
	}

	private void clearError()
	{
		failure = NativeSessionError.none;
		detail = null;
	}

	void close()
	{
		// Explicit shutdown cancels/drains workers; ordinary navigation never waits
		// for background rendering.
		jobs.close();
		media.close();
		continuousView.reset();
		details.clear();
		tree = null;
		style = null;
		headingLookup.clear();
		plan = null;
		book = null;
		regular.close();
		mono.close();
		frame.dispose();
		staging.dispose();
		paths.clear();
		previewCache = null;
		viewport = LayoutOptions.init;
		lastLayout = LayoutResult.init;
		current = Position.init;
		opened = background = mediaFrameValid = continuousMode = backgroundPrepared = backgroundPaused = false;
		warnings = 0;
		bookmarkStatus = PositionLoadResult.missing;
		clearError();
	}

	private bool openCore(const(char)* absoluteMarkdownPath, const ref NativeSessionOptions options)
	{
		close();
		bool success = false;
		scope (exit)
			if (!success) {
				const code = failure, message = detail;
				close();
				failure = code;
				detail = message;
			}
		if (!absolute(absoluteMarkdownPath) || !absolute(options.regularFontPath)
				|| !absolute(options.monoFontPath) || !absolute(options.cacheDirectory)
				|| (options.stateDirectory !is null && !absolute(options.stateDirectory))
				|| !options.width || !options.height
				|| options.width > maxSurfaceDimension
				|| options.height > maxSurfaceDimension || options.margin >= options.width / 2
				|| options.margin >= options.height / 2 || !options.fontSize
				|| options.fontSize > 512)
			return fail(NativeSessionError.invalidOptions, "Invalid local Markdown/session options");
		if (!paths.canonicalDocument(absoluteMarkdownPath))
			return fail(NativeSessionError.path, "Cannot resolve local Markdown path");
		if (!md.loadMarkdown(paths.document, book))
			return fail(NativeSessionError.markdown, md.markdownError());
		if (!book.sectionCount)
			return fail(NativeSessionError.markdown, "Markdown document has no sections");
		if (!paths.configureBookmark(options.stateDirectory, book.contentHash))
			return fail(NativeSessionError.bookmark, "Cannot construct reading-position path");
		if (!regular.open(options.regularFontPath, options.fontSize)
				|| !mono.open(options.monoFontPath, options.fontSize))
			return fail(NativeSessionError.font, "Cannot open local reading fonts");
		CssDiagnostic issue;
		if (!parseStylesheet(options.stylesheet, style, issue))
			return fail(NativeSessionError.css, issue.message is null
					? "Invalid reader stylesheet" : issue.message);
		if (!frame.create(options.width, options.height)
				|| !staging.create(options.width, options.height))
			return fail(NativeSessionError.allocation, "Cannot allocate reader viewport buffers");
		if (!media.configure(options.cacheDirectory, regular, &mono,
				options.localImages ? paths.bookRoot : null, options.queue.cacheLimits))
			return fail(NativeSessionError.cache, "Cannot configure local media cache/book root");
		import std.string : fromStringz;

		previewCache = options.cacheDirectory.fromStringz.idup ~ "\0";
		media.setHighlightEnabled(options.codeContrast);
		continuousMode = options.continuous;
		if (continuousMode)
			continuousView.reset(book.sectionCount);
		background = options.background && !options.deferBackground;
		if (options.background) {
			if (!jobs.configure(options.cacheDirectory, options.queue))
				return fail(NativeSessionError.queue,
						"Cannot configure background worker paths/cache");
			backgroundPrepared = true;
			if (jobs.prerenderEnabled && book.diagramCount) {
				plan = new DiagramPlan(book);
				jobs.observeDiagrams(&plan.note);
			}
		}
		viewport.margin = options.margin;
		viewport.baseFontSize = options.fontSize;
		viewport.minLineHeightPercent = options.minLineHeightPercent;
		Position initial;
		if (options.restoreBookmark && paths.bookmark !is null)
			bookmarkStatus = loadPosition(paths.bookmark, book.contentHash,
					book.sectionCount, initial);
		if (bookmarkStatus != PositionLoadResult.ok)
			initial = Position.init;
		opened = true;
		// Do not leave an unusable session just because a valid saved
		// position refers to a section whose layout now fails. Keep the
		// failure explicit and try the document start once.
		if (!navigate(initial.section, initial.offset)) {
			if (bookmarkStatus != PositionLoadResult.ok || initial.section == 0
					&& initial.offset == 0)
				return false;
			bookmarkStatus = PositionLoadResult.invalid;
			if (!navigate(0, 0))
				return false;
		}
		success = true;
		clearError();
		return true;
	}

	private uint requestedScroll(size_t section, double offset) const
	{
		const p = clampPosition(Position(section, offset), book.sectionCount, maxPositionOffset);
		return cast(uint) p.offset;
	}

	private int anchorScreenY() const
	{
		return cast(int) min(frame.height - 1, viewport.margin + viewport.baseFontSize);
	}

	private bool targetAnchor(Document doc, size_t section,
			const(char)[] headingId, ref LayoutAnchor anchor)
	{
		if (headingId.length) {
			const id = doc.findById(headingId);
			if (!id || !fragmentTextAnchor(doc, id, anchor))
				return fail(NativeSessionError.navigation,
						"Heading/fragment has no ordinary text anchor");
			anchor.screenY = anchorScreenY();
		} else if (anchor.node && !validAnchorByte(doc, anchor.node, anchor.byteOffset))
			return fail(NativeSessionError.navigation,
					"Search/text anchor is invalid in this section");
		// Text inside a closed details block is not laid out: open it.
		if (anchor.node && details.reveal(doc, section, anchor.node) && continuousMode)
			continuousView.invalidateHeights();
		return true;
	}

	private bool prepareFrame(const Document candidate, size_t section, double offset,
			LayoutAnchor anchor, out LayoutOptions next, out LayoutResult rendered)
	{
		next = viewport;
		next.scrollY = requestedScroll(section, offset);
		next.targetAnchor = anchor;
		mediaFrameValid = false; // pending node ids belong to only this pass
		if (!layoutMediaAnchored(candidate, style, staging, regular, mono,
				media, next, anchor, rendered))
			return fail(NativeSessionError.layout, "Cannot lay out local Markdown section");
		if (anchor.node && !rendered.targetAnchorFound)
			return fail(NativeSessionError.navigation,
					"Text anchor is not represented in the current layout");
		return true;
	}

	private NativeSessionTick schedule(bool discover = false)
	{
		if (!background || backgroundPaused || !mediaFrameValid)
			return NativeSessionTick.idle;
		const before = jobs.stats.failed;
		jobs.beginVisible();
		const event = continuousMode ? continuousView.schedule(jobs) : jobs.update(tree, media);
		jobs.finishVisible();
		advanceDiagramPlan(discover);
		if (event == QueueEvent.failed || jobs.stats.failed > before)
			return NativeSessionTick.jobFailed;
		return busy ? NativeSessionTick.running : NativeSessionTick.idle;
	}

	/// Pending discovery keeps the polling timer alive; each tick scans
	/// at most one new section without retaining its offscreen DOM.
	private void advanceDiagramPlan(bool discover)
	{
		if (plan is null || !plan.pending) {
			jobs.endPrerenderSeries();
			return;
		}
		plan.position(current, maxScroll);
		if (discover)
			plan.discover(current.section, tree, &jobs.probeMermaid);
		DiagramPlanEntry candidate;
		while (jobs.canPrerender && plan.next(candidate)) {
			if (!jobs.prerenderMermaid(candidate))
				break;
		}
		if (jobs.prerenderStopped)
			plan.stop();
		if (!plan.pending)
			jobs.endPrerenderSeries();
	}

	private void publish(size_t section, LayoutOptions next, LayoutResult rendered)
	{
		memcpy(frame.pixels.ptr, staging.pixels.ptr, frame.pixels.length);
		viewport = next;
		lastLayout = rendered;
		current = Position(section, cast(double) next.scrollY);
		mediaFrameValid = true;
		schedule();
	}

	private bool navigateContinuousPrepared(Document candidate, size_t section,
			double offset, size_t parseWarnings, const(char)[] headingId, LayoutAnchor anchor)
	{
		if (!targetAnchor(candidate, section, headingId, anchor))
			return false;
		ContinuousFrame rendered;
		const requested = Position(section, requestedScroll(section, offset));
		if (!continuousView.prepare(book, requested, candidate, parseWarnings,
				anchor, style, regular, mono, media, viewport, staging, rendered))
			return fail(NativeSessionError.layout, "Cannot prepare continuous Markdown viewport");
		// All pixels, object geometry and pending records come from the
		// same successfully prepared pass.
		memcpy(frame.pixels.ptr, staging.pixels.ptr, frame.pixels.length);
		current = rendered.top;
		viewport = rendered.firstOptions;
		lastLayout = rendered.firstLayout;
		warnings = rendered.warnings;
		tree = rendered.parts[0].tree;
		continuousView.publish(rendered);
		mediaFrameValid = true;
		schedule();
		return true;
	}

	private bool navigatePrepared(Document candidate, size_t section, double offset,
			size_t parseWarnings, const(char)[] headingId, LayoutAnchor anchor)
	{
		if (continuousMode)
			return navigateContinuousPrepared(candidate, section, offset,
					parseWarnings, headingId, anchor);
		LayoutOptions next;
		LayoutResult rendered;
		if (!targetAnchor(candidate, section, headingId, anchor)
				|| !prepareFrame(candidate, section, offset, anchor, next, rendered))
			return false;
		tree = candidate;
		warnings = parseWarnings;
		publish(section, next, rendered);
		return true;
	}

	private bool navigate(size_t section, double offset, const(char)[] headingId = null,
			LayoutAnchor anchor = LayoutAnchor.init, bool force = false)
	{
		clearError();
		if (!opened || section >= book.sectionCount)
			return fail(NativeSessionError.navigation, "Invalid section index or closed reader");
		if (continuousMode) {
			if (!force && mediaFrameValid && !headingId.length && !anchor.node
					&& section == current.section
					&& cast(double) requestedScroll(section, offset) == current.offset) {
				schedule();
				return true;
			}
			Document candidate;
			size_t parseWarnings;
			if (!continuousView.document(book, section, candidate, parseWarnings))
				return fail(NativeSessionError.sectionParse, "Cannot parse Markdown section HTML");
			return navigateContinuousPrepared(candidate, section, offset,
					parseWarnings, headingId, anchor);
		}
		LayoutOptions next;
		LayoutResult rendered;
		if (tree !is null && tree.root && section == current.section) {
			// Input devices can report the same offset repeatedly (or
			// attempt to scroll beyond a known end). Keep the published
			// frame and immutable DOM instead of redoing a full section
			// layout. Worker completions and explicit refresh bypass it.
			if (!force && mediaFrameValid && !headingId.length && !anchor.node
					&& cast(double) min(requestedScroll(section, offset), maxScroll) == current
						.offset) {
				schedule();
				return true;
			}
			if (!targetAnchor(tree, section, headingId, anchor)
					|| !prepareFrame(tree, section, offset, anchor, next, rendered))
				return false;
			publish(section, next, rendered);
			return true;
		}
		// Build candidate DOM and pixels first. A failed parse/layout leaves
		// the last good section, its scroll position and pixels untouched.
		Document candidate;
		HtmlDiagnostic diagnostic;
		if (!parseSection(book, section, candidate, diagnostic))
			return fail(NativeSessionError.sectionParse, "Cannot parse Markdown section HTML");
		details.apply(section, candidate);
		return navigatePrepared(candidate, section, offset,
				diagnostic.warnings, headingId, anchor);
	}

	bool gotoSection(size_t section, double offset = 0)
	{
		return navigate(section, offset);
	}

	bool scrollTo(double offset)
	{
		return navigate(current.section, offset);
	}

	bool scrollBy(double delta)
	{
		if (!continuousMode)
			return scrollTo(current.offset + delta);
		if (!opened)
			return fail(NativeSessionError.navigation, "Reader is closed");
		Position target;
		if (!continuousView.seek(book, current, delta, style, regular, mono,
				media, viewport, frame.width, frame.height, target))
			return fail(NativeSessionError.navigation, "Cannot resolve continuous scroll position");
		return navigate(target.section, target.offset);
	}

	bool nextSection(int direction)
	{
		if (!opened)
			return fail(NativeSessionError.navigation, "Reader is closed");
		auto next = stepSection(current, book.sectionCount, direction);
		if (next.section == current.section) {
			clearError();
			return true;
		}
		return navigate(next.section, next.offset);
	}

	bool page(int direction)
	{
		if (!opened)
			return fail(NativeSessionError.navigation, "Reader is closed");
		if (continuousMode)
			return direction == 0 ? true : scrollBy((direction > 0 ? 1 : -1) * frame.height * 0.9);
		const plan = pageStep(current, book.sectionCount, maxScroll, frame.height, direction);
		if (!plan.changed) {
			clearError();
			return true;
		}
		return navigate(plan.target.section, plan.toEnd ? maxPositionOffset : plan.target.offset);
	}

	bool gotoHeading(size_t index)
	{
		if (!opened || index >= book.headingCount)
			return fail(NativeSessionError.navigation, "Invalid Markdown heading index");
		const ref heading = book.headings[index];
		return navigate(heading.sectionIndex, 0, heading.idText);
	}

	bool gotoFragment(const(char)[] fragment)
	{
		clearError();
		if (!opened)
			return fail(NativeSessionError.navigation, "Reader is closed");
		if (byteEqual(fragment, "#"))
			return gotoSection(0);
		char[sessionPathLimit] storage;
		const(char)[] decoded;
		if (!decodeFragment(fragment, storage[], decoded))
			return fail(NativeSessionError.navigation, "Invalid local UTF-8 fragment");
		size_t headingIndex;
		if (headingLookup.find(book, decoded, headingIndex))
			return gotoHeading(headingIndex);
		// A named raw HTML anchor (`<a id>`) is indexed by the model: only
		// its own section is parsed. Other ids use a bounded DOM scan.
		size_t anchored;
		const indexed = book.anchorSection(decoded, anchored) && anchored < book.sectionCount;
		const first = indexed ? anchored : 0, last = indexed ? anchored + 1 : book.sectionCount;
		foreach (section; first .. last) {
			Document candidate = section == current.section ? tree : null;
			HtmlDiagnostic diagnostic;
			if (candidate is null) {
				if (!parseSection(book, section, candidate, diagnostic))
					return fail(NativeSessionError.sectionParse,
							"Cannot inspect section for fragment");
				details.apply(section, candidate);
			}
			const id = candidate.findById(decoded);
			if (!id)
				continue;
			// An empty anchor that closes its section (`<a id="l01"></a>`
			// directly before the next `## Урок 1`) points at that heading:
			// the start of the following section.
			LayoutAnchor probe;
			if (!fragmentTextAnchor(candidate, id, probe) && section + 1 < book.sectionCount)
				return gotoSection(section + 1);
			if (candidate is tree)
				return navigate(section, 0, decoded);
			return navigatePrepared(candidate, section, 0, diagnostic.warnings,
					decoded, LayoutAnchor.init);
		}
		return fail(NativeSessionError.navigation, "Local fragment not found");
	}

	bool saveBookmark()
	{
		clearError();
		if (!opened || paths.bookmark is null)
			return fail(NativeSessionError.bookmark, "No open document/bookmark directory");
		if (!savePosition(paths.bookmark, book.contentHash, book.sectionCount, current))
			return fail(NativeSessionError.bookmark, "Cannot atomically save reading position");
		return true;
	}

	PositionLoadResult loadBookmark()
	{
		clearError();
		if (!opened || paths.bookmark is null) {
			bookmarkStatus = PositionLoadResult.missing;
			return bookmarkStatus;
		}
		Position stored;
		bookmarkStatus = loadPosition(paths.bookmark, book.contentHash, book.sectionCount, stored);
		if (bookmarkStatus == PositionLoadResult.ok && !navigate(stored.section, stored.offset))
			bookmarkStatus = PositionLoadResult.ioError;
		return bookmarkStatus;
	}

	bool search(const(char)[] query, SearchResults output, size_t limit = 256)
	{
		clearError();
		if (!opened || output is null) {
			if (output !is null)
				output.clear();
			return fail(NativeSessionError.search, "Reader is closed or search result missing");
		}
		if (!searchDocument(book, query, output, limit, tree, current.section))
			return fail(NativeSessionError.search, "Invalid search query or section text");
		return true;
	}

	bool jump(SearchHit hit)
	{
		if (!opened || hit.contentHash != book.contentHash
				|| hit.section >= book.sectionCount || !hit.node)
			return fail(NativeSessionError.navigation, "Search result belongs to another document");
		return navigate(hit.section, 0, null, LayoutAnchor(hit.node,
				hit.byteOffset, anchorScreenY()));
	}

	/// Opens or closes the details block whose summary `link` hit. The
	/// published scroll offset is kept: content above the label does not
	/// change, so the label stays where it was tapped.
	bool toggleDetails(ViewLink link)
	{
		clearError();
		if (!opened || !mediaFrameValid || !link.toggle)
			return fail(NativeSessionError.navigation, "No details label at this position");
		const section = link.section != size_t.max ? link.section : current.section;
		Document doc = tree;
		if (continuousMode) {
			size_t ignored;
			if (!continuousView.document(book, section, doc, ignored))
				return fail(NativeSessionError.sectionParse, "Cannot parse Markdown section HTML");
		} else if (section != current.section)
			return fail(NativeSessionError.navigation, "Details label belongs to another section");
		if (!details.toggle(doc, section, link.node))
			return fail(NativeSessionError.navigation, "Tapped label is not a details summary");
		if (continuousMode)
			continuousView.invalidateHeights();
		return navigate(current.section, current.offset, null, LayoutAnchor.init, true);
	}

	bool refresh()
	{
		if (!opened)
			return fail(NativeSessionError.navigation, "Reader is closed");
		if (continuousMode)
			continuousView.invalidateHeights();
		return navigate(current.section, current.offset, null,
				lastLayout.firstVisibleAnchor, true);
	}

	NativeSessionTick tick()
	{
		clearError();
		if (!opened) {
			fail(NativeSessionError.navigation, "Reader is closed");
			return NativeSessionTick.error;
		}
		if (!background || backgroundPaused)
			return NativeSessionTick.idle;
		const activeBefore = jobs.activeCount;
		const event = jobs.poll(); // drain one completion without waiting for JS
		final switch (event) {
		case QueueEvent.running:
			// A speculative completion frees a slot without repainting
			// an unrelated frame. Give visible work the freed lane.
			if (activeBefore != jobs.activeCount)
				return schedule(true);
			advanceDiagramPlan(true);
			return NativeSessionTick.running;
		case QueueEvent.ready:
			// It may have been started in another section: the cache
			// is content-addressed. Reflow *current* immutable DOM with
			// its own text anchor; never use an old page's node ids.
			if (!refresh())
				return NativeSessionTick.error;
			advanceDiagramPlan(true);
			return NativeSessionTick.repainted;
		case QueueEvent.failed:
			schedule(true);
			return NativeSessionTick.jobFailed;
		case QueueEvent.idle:
			if (!mediaFrameValid) {
				if (!refresh())
					return NativeSessionTick.error;
				advanceDiagramPlan(true);
				return NativeSessionTick.repainted;
			}
			return schedule(true);
		}
	}
	// Borrow only the current successfully published pass.
	@property const(ViewObject)[] visibleObjects() const
	{
		return opened && mediaFrameValid ? (continuousMode
				? continuousView.frame.objects : media.visibleObjects) : null;
	}

	ViewObject objectAt(int x, int y) const
	{
		return opened && mediaFrameValid ? (continuousMode ? continuousView.hit(x,
				y) : media.objectAt(x, y)) : ViewObject.init;
	}

	@property const(ViewLink)[] visibleLinks() const
	{
		return opened && mediaFrameValid ? (continuousMode
				? continuousView.frame.links : media.visibleLinks) : null;
	}

	ViewLink linkAt(int x, int y) const
	{
		return hitLink(visibleLinks, x, y);
	}
	/// The document that holds `item`: the current tree, or its own
	/// section parsed again (an object seen in a stitched neighbour).
	private bool objectDocument(ViewObject item, out Document objectTree)
	{
		objectTree = tree;
		if (item.section != size_t.max && item.section != current.section) {
			if (item.section >= book.sectionCount)
				return false;
			if (continuousMode) {
				size_t ignored;
				if (!continuousView.document(book, item.section, objectTree, ignored))
					return false;
			} else {
				HtmlDiagnostic ignored;
				if (!parseSection(book, item.section, objectTree, ignored))
					return false;
				details.apply(item.section, objectTree);
			}
		}
		return objectTree.node(item.node) !is null;
	}
	/// Source text and, unless `raster` is false, a full preview raster.
	bool inspectObject(ViewObject item, ref GraySurface output, out string source,
			out string language, bool raster = true)
	{
		if (!opened)
			return false;
		Document objectTree;
		if (!objectDocument(item, objectTree))
			return false;
		return previewObject(objectTree, item, style, regular, mono, previewCache.ptr,
				paths.bookRoot, viewport, output, source, language, raster);
	}
	/// Vector view of a cached Mermaid diagram for zooming past the page
	/// raster; null for other objects or a diagram not rendered yet.
	VectorPreview inspectVector(ViewObject item)
	{
		if (!opened || item.kind != ViewObjectKind.diagram)
			return null;
		Document objectTree;
		if (!objectDocument(item, objectTree))
			return null;
		return VectorPreview.load(objectTree, item.node, previewCache.ptr);
	}
	/// Paints a window of `preview` with the session's diagram face.
	bool paintVector(VectorPreview preview, double scale, double left, double top,
			ref GraySurface output)
	{
		return opened && preview !is null && preview.paint(output, mono, scale, left, top);
	}
	/// Reading text size in pixels. A diagram shown at 100% renders its
	/// default 16 px text at this size.
	@property uint textPixelSize() const nothrow
	{
		return viewport.baseFontSize;
	}

	bool capture(const(char)* absolutePngPath)
	{
		clearError();
		if (!opened || !absolute(absolutePngPath) || !frame.writePng(absolutePngPath))
			return fail(NativeSessionError.path, "Cannot write local reader PNG");
		return true;
	}
}
