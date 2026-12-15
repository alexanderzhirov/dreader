/// Inline formula cache measurements are snapshotted per foreground frame.
/// Offscreen nodes may read cached geometry but only actual visible misses
/// are enqueued by the line painter. No JavaScript is linked here.
module dreader.math.inline_frame;
import pbengine.dom : Document, DocumentView, NodeId;
import pbengine.layout : LayoutInlineStatus, LayoutInlineMetrics, LayoutInlineBox;
import pbengine.surface : GraySurface;
import pbengine.font : Font, drawText, TextMetrics;
import reader.native_media : MediaCache, MediaData, MediaSpec, MediaKind,
	CacheStatus, InlineMathMetrics, validMediaSource, maxMediaDimension;
import dreader.media.source : MediaSource, extractMediaSource, mediaKind;
import dreader.media.types : MediaMetrics, PendingMedia;
import core.exception : OutOfMemoryError;
import core.stdc.stdio : printf;
import std.algorithm.comparison : min, max;

private enum Decision : ubyte {
	unvisited,
	ready,
	miss,
	invalid,
	ioError,
	raw,
	sourceError,
	limit
}

private struct Entry {
	Decision decision;
	bool displayMath;
	uint width, fontPx;
	LayoutInlineMetrics metrics;
	bool observed;
	MediaSpec spec() const nothrow @nogc
	{
		return MediaSpec(MediaKind.inlineMath, width, 0, null, fontPx, displayMath);
	}
}
/// The geometry map is indexed by stable node id, checked on both passes.
/// Max DOM size is 65,536; entries hold metrics only, never rasters.
final class InlineMathFrame {
	private DocumentView document;
	private Entry[] entries;
	private size_t length;

nothrow:
	void clear()
	{
		document = cast(const Document) null;
		length = 0;
	}

	void release()
	{
		clear();
		entries = null;
	}

	void resetObservations()
	{
		foreach (ref e; entries[0 .. length])
			e.observed = false;
	}

	private Entry* entry(const Document doc, NodeId id)
	{
		if (document.get is null) {
			if (doc.nodeCount > 65_536)
				return null;
			const required = doc.nodeCount + 1;
			try {
				if (entries.length < required)
					entries.length = required;
			} catch (OutOfMemoryError) {
				return null;
			}
			entries[0 .. required] = Entry.init;
			length = required;
			document = doc;
		}
		return document.get is doc && id && id < length ? &entries[id] : null;
	}

	private void resolve(const Document doc, NodeId id, uint fontPx, uint width,
			ref Entry e, MediaCache cache, ref MediaMetrics stats)
	{
		e.fontPx = min(fontPx, 256u);
		e.width = min(width, maxMediaDimension);
		if (!e.width || e.fontPx < 8) {
			e.decision = Decision.limit;
			return;
		}
		MediaSource source;
		if (!extractMediaSource(doc, id, source) || !source.text.length) {
			e.decision = Decision.sourceError;
			return;
		}
		e.displayMath = source.displayMath;
		if (!validMediaSource(e.spec, source.text)) {
			e.decision = Decision.limit;
			return;
		}
		MediaData data;
		++stats.inlineMetricsReads;
		final switch (cache.load(e.spec, source.text, data, false)) {
		case CacheStatus.miss:
			e.decision = Decision.miss;
			break;
		case CacheStatus.invalid:
			e.decision = Decision.invalid;
			break;
		case CacheStatus.ioError:
			e.decision = Decision.ioError;
			break;
		case CacheStatus.hit:
			if (data.rawFallback) {
				e.decision = Decision.raw;
				break;
			}
			const m = data.inlineMetrics;
			if (!m.width || m.width > e.width || cast(ulong) m.ascent + m.descent
					> maxMediaDimension) {
				e.decision = Decision.invalid;
				break;
			}
			e.metrics = LayoutInlineMetrics(m.width, m.ascent, m.descent);
			e.decision = Decision.ready;
			break;
		}
	}

	LayoutInlineStatus query(const Document doc, NodeId id, uint fontPx, uint availableWidth,
			MediaCache cache, ref MediaMetrics stats, out LayoutInlineMetrics metrics)
	{
		MediaKind kind;
		if (!mediaKind(doc, id, kind) || kind != MediaKind.inlineMath)
			return LayoutInlineStatus.unhandled;
		++stats.inlineReserved;
		auto e = entry(doc, id);
		// Allocation failure retains source text rather than failing reading.
		if (e is null) {
			++stats.inlineErrors;
			return LayoutInlineStatus.sourceFallback;
		}
		if (e.decision == Decision.unvisited)
			resolve(doc, id, fontPx, availableWidth, *e, cache, stats);
		if (e.decision != Decision.ready)
			return LayoutInlineStatus.sourceFallback;
		metrics = e.metrics;
		return LayoutInlineStatus.handled;
	}
	/// One visible observation for each fallback node per layout pass.
	/// Returns a pending job only for cache miss/invalid/io error.
	bool observe(const Document doc, NodeId id, ref MediaMetrics stats, out PendingMedia pending)
	{
		auto e = entry(doc, id);
		if (e is null) {
			++stats.inlineErrors;
			return false;
		}
		if (e.observed)
			return false;
		e.observed = true;
		++stats.inlineVisible;
		CacheStatus status;
		final switch (e.decision) {
		case Decision.miss:
			++stats.inlineMisses;
			status = CacheStatus.miss;
			break;
		case Decision.invalid:
			++stats.inlineInvalid;
			status = CacheStatus.invalid;
			break;
		case Decision.ioError:
			++stats.inlineIoErrors;
			status = CacheStatus.ioError;
			break;
		case Decision.raw:
			++stats.inlineRaw;
			return false;
		case Decision.sourceError:
			++stats.inlineSourceErrors;
			return false;
		case Decision.limit:
			++stats.inlineRaw;
			return false;
		case Decision.unvisited:
		case Decision.ready:
			++stats.inlineErrors;
			return false;
		}
		pending = PendingMedia(id, MediaKind.inlineMath, e.width, 0, status, e.fontPx);
		printf("INLINE_MATH node=%u status=%u width_limit=%u font_px=%u display=%u\n",
				id, cast(uint) status, e.width, e.fontPx, cast(uint) e.displayMath);
		return true;
	}

	bool paint(const Document doc, NodeId id, const ref LayoutInlineBox box, MediaCache cache,
			ref MediaMetrics stats, Font* fallbackFont, ref GraySurface surface)
	{
		auto e = entry(doc, id);
		if (e is null || e.decision != Decision.ready)
			return false;
		if (!e.observed) {
			e.observed = true;
			++stats.inlineVisible;
		}
		MediaSource source;
		MediaData data;
		if (extractMediaSource(doc, id, source) && cache.load(e.spec,
				source.text, data) == CacheStatus.hit && !data.rawFallback) {
			const m = data.inlineMetrics;
			if (m.width == box.metrics.width && m.ascent == box.metrics.ascent
					&& m.descent == box.metrics.descent
					&& compositeInline(data.pixels, box, surface)) {
				++stats.inlineHits;
				printf("INLINE_MATH node=%u status=hit width=%u ascent=%u descent=%u baseline=%d font_px=%u\n",
						id, m.width, m.ascent, m.descent, box.baseline, e.fontPx);
				return true;
			}
		}
		// A concurrent cache eviction between measurement/paint must not
		// abort the page or change geometry mid-frame. Keep an honest source
		// fragment in the reserved box, next layout re-evaluates the key.
		++stats.inlineErrors;
		printf("INLINE_MATH node=%u status=paint-cache-lost\n", id);
		if (fallbackFont is null)
			return true;
		GraySurface raw;
		const height = box.metrics.ascent + box.metrics.descent;
		if (!raw.create(box.metrics.width, height))
			return true;
		const old = fallbackFont.pixelSize;
		scope (exit)
			fallbackFont.setSize(old);
		const size = max(1u, min(e.fontPx, height));
		TextMetrics report;
		const full = source.text.length ? source.text : "…";
		auto limit = min(full.length, cast(size_t) 160);
		while (limit < full.length && limit && (cast(ubyte) full[limit] & 0xc0) == 0x80)
			--limit;
		auto text = full[0 .. limit];
		if (!fallbackFont.setSize(size) || !drawText(raw, *fallbackFont,
				text, 0, cast(int) box.metrics.ascent, cast(int) raw.width, 0, report))
			return true;
		return compositeInline(raw.pixels, box, surface);
	}
}

/// White pixels in the grayscaled math raster are transparent on the page.
/// Use the measured baseline, exactly the object width, and both block and
/// viewport clipping. No white rectangular patch overwrites adjacent text.
private bool compositeInline(const(ubyte)[] pixels, const ref LayoutInlineBox box,
		ref GraySurface target) nothrow @nogc
{
	const width = box.metrics.width, height = box.metrics.ascent + box.metrics.descent;
	if (!width || !height || pixels.length != cast(size_t) width * height
			|| box.clipLeft < 0 || box.clipRight < box.clipLeft || box.clipRight > target.width
			|| box.visibleTop > target.height || box.visibleHeight > target.height - box.visibleTop)
		return false;
	const long sx0 = max(0L, cast(long) box.clipLeft - box.x);
	const long sx1 = min(cast(long) width, cast(long) box.clipRight - box.x);
	const long sy0 = cast(long) box.visibleTop - box.y;
	if (sy0 < 0 || sy0 > height || box.visibleHeight > height - sy0)
		return false;
	if (sx1 <= sx0)
		return true;
	foreach (row; 0 .. box.visibleHeight) {
		auto source = pixels[(cast(size_t) sy0 + row) * width .. (cast(size_t) sy0 + row + 1)
			* width];
		foreach (col; cast(size_t) sx0 .. cast(size_t) sx1) {
			const ink = cast(ubyte)(255 - source[col]);
			if (ink)
				target.blend(cast(int)(box.x + cast(long) col),
						cast(int)(box.visibleTop + row), 0, ink);
		}
	}
	return true;
}
