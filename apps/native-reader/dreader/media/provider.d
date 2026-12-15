// Native foreground Markdown media provider: stable raster replacements and
// optional color-only code overlays. JS and process scheduling stay outside
// the layout executable and are not called from these provider hooks.
module dreader.media.provider;

import reader.native_diagrams : CacheLimits;

import dreader.diagrams.provider : MermaidBlocks, DiagramMetrics, PendingDiagram;
import dreader.diagrams.source : isMermaidBlock;
import dreader.media.view.links : VisibleLinks, ViewLink;
import dreader.media.view.objects : VisibleObjects, ViewObject;

import dreader.media.paint : placeholder, composite, compositePixelsChunk;
import dreader.media.types : maxPendingMedia;
import dreader.highlight.observer : HighlightObservations, HighlightOutcome;
import dreader.math.inline_frame : InlineMathFrame;
import dreader.drawio.block : drawioHeight;
import dreader.images.local : LocalImages, ImageMetrics;
import reader.native_media : MediaCache, MediaKind, MediaSpec, CacheStatus;
import pbengine.dom : Document, NodeId, asciiEqual;
import pbengine.font : Font;
import pbengine.surface : GraySurface, maxSurfaceDimension;
import pbengine.layout : LayoutObjectProvider, LayoutObjectStatus,
	LayoutObjectBox, LayoutInlineStatus, LayoutInlineMetrics, LayoutInlineBox,
	BlockObjectProvider, BlockObserver, TextColorProvider,
	InlineObjectProvider, InlineFallbackObserver, LinkObserver;
import core.stdc.stdio : printf;

public import dreader.media.types : MediaMetrics, PendingMedia,
	nativeChartHeight, nativeMathHeight;
public import dreader.media.source : MediaSource, extractMediaSource, mediaKind, countMediaBlocks;

/// Every layout role of the reader: raster media, Mermaid, local images,
/// highlight overlays, inline formulas and link geometry.
final class MediaBlocks : BlockObjectProvider, BlockObserver, TextColorProvider,
	InlineObjectProvider, InlineFallbackObserver, LinkObserver {
		private MermaidBlocks mermaid;
		private MediaCache cache;
		private Font* regular;
		private Font* mono;
		private HighlightObservations highlights;
		private InlineMathFrame inlineMath;
		private LocalImages images;
		private bool highlightPass;
		private bool highlightEnabled = true;
		private VisibleObjects viewed;
		private VisibleLinks links;
		private MediaMetrics counters;
		private PendingMedia[maxPendingMedia] candidates;
		private size_t count;

		this()
		{
			mermaid = new MermaidBlocks;
			cache = new MediaCache;
			highlights = new HighlightObservations;
			inlineMath = new InlineMathFrame;
			images = new LocalImages;
		}

	nothrow:
		void close()
		{
			mermaid.close();
			images.close();
			highlights.clear();
			inlineMath.release();
			regular = mono = null;
			resetMetrics();
		}

		bool configure(const(char)* absoluteDir, ref Font regularFont, Font* monoFont = null,
				const(char)* bookRoot = null, CacheLimits limits = CacheLimits.init)
		{
			close();
			regular = &regularFont;
			mono = monoFont;
			startPass();
			return regularFont.pixelSize != 0 && mermaid.configure(absoluteDir, regularFont, monoFont,
					limits) && cache.configure(absoluteDir, limits) && (bookRoot is null
					|| images.configure(bookRoot, regularFont, monoFont));
		}

		private void resetMetrics()
		{
			mermaid.startPass();
			counters = MediaMetrics.init;
			count = 0;
			viewed.clear();
			links.clear();
		}
		/// First pass observes actual visible raw pre blocks. No overlay yet.
		void startPass()
		{
			highlights.clear();
			inlineMath.clear();
			images.startPass();
			highlightPass = false;
			resetMetrics();
		}
		/// Repaint the SAME document/viewport using retained verified colors.
		/// Raster/Mermaid metrics and candidates are recomputed in the second
		/// pass; highlight cache states replay without another disk lookup.
		void startHighlightPass()
		{
			highlightPass = true;
			inlineMath.resetObservations();
			images.startReplay();
			resetMetrics();
		}

		void setHighlightEnabled(bool enabled)
		{
			highlightEnabled = enabled;
		}

		@property const(ViewObject)[] visibleObjects() const
		{
			return viewed.items;
		}

		ViewObject objectAt(int x, int y) const
		{
			return viewed.hit(x, y);
		}

		@property const(ViewLink)[] visibleLinks() const
		{
			return links.items;
		}

		bool needsHighlightRepaint() const
		{
			return !highlightPass && highlights.hasColors();
		}

		LayoutObjectProvider provider()
		{
			return LayoutObjectProvider.of(this);
		}

		@property const(MediaMetrics) stats() const
		{
			return counters;
		}

		@property const(ImageMetrics) imageStats() const
		{
			return images.stats;
		}

		@property const(PendingMedia)[] pending() const
		{
			return candidates[0 .. count];
		}

		@property const(DiagramMetrics) mermaidStats() const
		{
			return mermaid.stats;
		}

		@property const(PendingDiagram)[] mermaidPending() const
		{
			return mermaid.pending;
		}

		private void recordPending(NodeId id, MediaKind kind, uint width,
				uint height, CacheStatus status)
		{
			if (count == candidates.length) {
				++counters.pendingOverflow;
				return;
			}
			candidates[count++] = PendingMedia(id, kind, width, height, status);
		}

		private bool fallback(const ref LayoutObjectBox box, ref GraySurface target,
				const(char)[] label, const(char)[] source)
		{
			GraySurface block;
			return block.create(box.width, box.height) && placeholder(block,
					*regular, mono, label, source) && composite(block, box, target);
		}

		private bool paintRaster(const Document doc, NodeId id, MediaKind kind,
				const ref LayoutObjectBox box, ref GraySurface target)
		{
			++counters.visible;
			const chart = kind == MediaKind.chart, drawio = kind == MediaKind.drawio;
			if (chart)
				++counters.chartVisible;
			else if (drawio)
				++counters.drawioVisible;
			else
				++counters.mathVisible;
			MediaSource source;
			if (!extractMediaSource(doc, id, source) || !source.text.length) {
				++counters.sourceErrors;
				printf("MEDIA node=%u kind=%u status=source-error\n", id, cast(uint) kind);
				return fallback(box, target, chart ? "Chart.js: исходный код недоступен" : drawio
						? "Draw.io: XML недоступен" : "KaTeX: формула недоступна",
						null);
			}
			MediaSpec spec = MediaSpec(kind, box.width, box.height, null);
			bool painted;
			const status = cache.visitRasterChunks(spec, source.text,
					(size_t offset, scope const(ubyte)[] pixels) nothrow @nogc {
				return compositePixelsChunk(offset, pixels, box.width, box.height, box, target);
			}, painted);
			final switch (status) {
			case CacheStatus.hit:
				++counters.hits;
				if (chart)
					++counters.chartHits;
				else if (drawio)
					++counters.drawioHits;
				else
					++counters.mathHits;
				printf("MEDIA node=%u kind=%u status=hit source_bytes=%zu pixels=%zu width=%u height=%u\n",
						id, cast(uint) kind,
						source.text.length, cast(size_t) box.width * box.height,
						box.width, box.height);
				if (!painted)
					++counters.renderErrors;
				return painted;
			case CacheStatus.miss:
				++counters.misses;
				break;
			case CacheStatus.invalid:
				++counters.invalid;
				break;
			case CacheStatus.ioError:
				++counters.ioErrors;
				break;
			}
			// A checksum-valid but malformed zlib stream may have delivered
			// provisional chunks before final verification failed. The page
			// staging buffer is not published until layout succeeds; fallback
			// overwrites every visible pixel of this object box.
			recordPending(id, kind, box.width, box.height, status);
			printf("MEDIA node=%u kind=%u status=%u source_bytes=%zu width=%u height=%u\n", id,
					cast(uint) kind, cast(uint) status, source.text.length, box.width, box.height);
			const(char)[] label;
			final switch (status) {
			case CacheStatus.hit:
				return false;
			case CacheStatus.miss:
				label = chart
					? "Chart.js: ожидается фоновый рендер" : drawio
					? "Draw.io: ожидается фоновый рендер"
					: "KaTeX: ожидается фоновый рендер";
				break;
			case CacheStatus.invalid:
				label = chart ? "Chart.js: кеш недействителен" : drawio
					? "Draw.io: кеш недействителен"
					: "KaTeX: кеш недействителен";
				break;
			case CacheStatus.ioError:
				label = chart ? "Chart.js: ошибка чтения кеша" : drawio
					? "Draw.io: ошибка чтения кеша"
					: "KaTeX: ошибка чтения кеша";
				break;
			}
			return fallback(box, target, label, source.text);
		}

		private void observeHighlight(const Document doc, NodeId id)
		{
			++counters.highlightVisible;
			const outcome = highlightPass ? highlights.replay(id) : highlights.gather(doc,
					id, cache);
			final switch (outcome) {
			case HighlightOutcome.ready:
				++counters.highlightHits;
				break;
			case HighlightOutcome.raw:
				++counters.highlightRaw;
				break;
			case HighlightOutcome.miss:
				++counters.highlightMisses;
				recordPending(id, MediaKind.highlight, 0, 0, CacheStatus.miss);
				break;
			case HighlightOutcome.invalid:
				++counters.highlightInvalid;
				recordPending(id, MediaKind.highlight, 0, 0, CacheStatus.invalid);
				break;
			case HighlightOutcome.ioError:
				++counters.highlightIoErrors;
				recordPending(id, MediaKind.highlight, 0, 0, CacheStatus.ioError);
				break;
			case HighlightOutcome.sourceError:
				++counters.highlightSourceErrors;
				break;
			case HighlightOutcome.overlayError:
				++counters.highlightErrors;
				break;
			case HighlightOutcome.overflow:
				++counters.pendingOverflow;
				break;
			}
			printf("HIGHLIGHT node=%u outcome=%u repaint_pass=%u\n", id,
					cast(uint) outcome, cast(uint) highlightPass);
		}

		// Layout roles. Queries and paints only read caches; JS work is queued.

		LayoutObjectStatus queryBlock(const Document doc, NodeId id, uint width, out uint height)
		{
			if (asciiEqual(doc.name(id), "img") && images.configured())
				return images.queryBlock(doc, id, width, height);
			if (isMermaidBlock(doc, id))
				return mermaid.queryBlock(doc, id, width, height);
			MediaKind kind;
			if (!mediaKind(doc, id, kind) || kind == MediaKind.highlight
					|| kind == MediaKind.inlineMath)
				return LayoutObjectStatus.unhandled;
			if (regular is null || width < 48 || width > maxSurfaceDimension)
				return LayoutObjectStatus.error;
			++counters.reserved;
			if (kind == MediaKind.chart) {
				++counters.chartReserved;
				height = nativeChartHeight;
			} else if (kind == MediaKind.drawio) {
				++counters.drawioReserved;
				height = drawioHeight(doc, id, width);
			} else {
				++counters.mathReserved;
				height = nativeMathHeight;
			}
			return LayoutObjectStatus.handled;
		}

		bool paintBlock(const Document doc, NodeId id, const ref LayoutObjectBox box,
				ref GraySurface surface)
		{
			viewed.observe(doc, id, box);
			if (asciiEqual(doc.name(id), "img") && images.configured())
				return images.paintBlock(doc, id, box, surface);
			if (isMermaidBlock(doc, id))
				return mermaid.paintBlock(doc, id, box, surface);
			MediaKind kind;
			return mediaKind(doc, id, kind) && kind != MediaKind.highlight
				&& kind != MediaKind.inlineMath && paintRaster(doc, id, kind, box, surface);
		}

		bool observeBlock(const Document doc, NodeId id, const ref LayoutObjectBox box)
		{
			MediaKind kind;
			viewed.observe(doc, id, box);
			if (highlightEnabled && mediaKind(doc, id, kind) && kind == MediaKind.highlight)
				observeHighlight(doc, id);
			return true;
		}

		const(ubyte)[] textColors(const Document doc, NodeId id)
		{
			return highlightPass ? highlights.colorsFor(doc, id) : null;
		}

		LayoutInlineStatus queryInline(const Document doc, NodeId id, uint fontPx,
				uint availableWidth, out LayoutInlineMetrics metrics)
		{
			if (asciiEqual(doc.name(id), "img") && images.configured())
				return images.queryInline(doc, id, fontPx, availableWidth, metrics);
			return inlineMath.query(doc, id, fontPx, availableWidth, cache, counters, metrics);
		}

		bool paintInline(const Document doc, NodeId id,
				const ref LayoutInlineBox box, ref GraySurface surface)
		{
			const placed = LayoutObjectBox(box.x, box.y, box.metrics.width,
					box.metrics.ascent + box.metrics.descent, box.visibleTop, box.visibleHeight);
			viewed.observe(doc, id, placed);
			if (asciiEqual(doc.name(id), "img") && images.configured())
				return images.paintInline(doc, id, box, surface);
			return inlineMath.paint(doc, id, box, cache, counters, mono is null
					? regular : mono, surface);
		}

		bool observeInlineFallback(const Document doc, NodeId id, uint fontPx, uint availableWidth)
		{
			PendingMedia pending;
			if (inlineMath.observe(doc, id, counters, pending)) {
				if (count == candidates.length)
					++counters.pendingOverflow;
				else
					candidates[count++] = pending;
			}
			return true;
		}

		bool observeLink(const Document doc, NodeId id, const ref LayoutObjectBox box)
		{
			links.observe(doc, id, box);
			return true;
		}
	}
