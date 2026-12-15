// Visible-only highlight cache lookup and retained text-color observations.
// A second pass reuses these memory-only records; offscreen code never loads
// a cache record and never starts a worker in this provider.
module dreader.highlight.observer;

import pbengine.dom : Document, NodeId;
import reader.native_media : MediaCache, MediaData, MediaKind, MediaSpec, CacheStatus;
import core.exception : OutOfMemoryError;
import dreader.media.source : MediaSource, extractMediaSource;
import dreader.highlight.overlay : HighlightOverlay, OverlayStatus,
	maxOverlayBytes, maxOverlaySourceBytes;

private enum size_t maxObservations = 64;
enum HighlightOutcome : ubyte {
	ready,
	raw,
	miss,
	invalid,
	ioError,
	sourceError,
	overlayError,
	overflow
}

private struct Observation {
	NodeId node;
	HighlightOutcome outcome;
	HighlightOverlay overlay;
}

final class HighlightObservations {
	private Observation[maxObservations] entries;
	private size_t used, totalBytes;
nothrow:
	void clear()
	{
		entries[0 .. used] = Observation.init;
		used = totalBytes = 0;
	}

	bool hasColors() const
	{
		return totalBytes != 0;
	}

	private Observation* find(NodeId id)
	{
		foreach (ref entry; entries[0 .. used])
			if (entry.node == id)
				return &entry;
		return null;
	}

	HighlightOutcome replay(NodeId id)
	{
		auto prior = find(id);
		return prior is null ? HighlightOutcome.overflow : prior.outcome;
	}

	HighlightOutcome gather(const Document doc, NodeId id, MediaCache cache)
	{
		if (auto prior = find(id))
			return prior.outcome;
		if (used == entries.length)
			return HighlightOutcome.overflow;
		auto entry = &entries[used++];
		entry.node = id;
		MediaSource source;
		if (!extractMediaSource(doc, id, source))
			return entry.outcome = HighlightOutcome.sourceError;
		if (!source.text.length)
			return entry.outcome = HighlightOutcome.raw;
		if (source.text.length > maxOverlaySourceBytes
				|| source.text.length > maxOverlayBytes - totalBytes)
			return entry.outcome = HighlightOutcome.overlayError;
		MediaData data;
		const status = cache.load(MediaSpec(MediaKind.highlight, 0, 0,
				source.language), source.text, data);
		final switch (status) {
		case CacheStatus.miss:
			return entry.outcome = HighlightOutcome.miss;
		case CacheStatus.invalid:
			return entry.outcome = HighlightOutcome.invalid;
		case CacheStatus.ioError:
			return entry.outcome = HighlightOutcome.ioError;
		case CacheStatus.hit:
			if (data.rawFallback())
				return entry.outcome = HighlightOutcome.raw;
			try {
				entry.overlay = new HighlightOverlay;
			} catch (OutOfMemoryError) {
				return entry.outcome = HighlightOutcome.overlayError;
			}
			final switch (entry.overlay.build(doc, source, data.markup(),
						maxOverlayBytes - totalBytes)) {
			case OverlayStatus.raw:
				return entry.outcome = HighlightOutcome.raw;
			case OverlayStatus.invalid:
				return entry.outcome = HighlightOutcome.invalid;
			case OverlayStatus.limit:
				return entry.outcome = HighlightOutcome.overlayError;
			case OverlayStatus.ready:
				totalBytes += entry.overlay.allocatedBytes;
				return entry.outcome = HighlightOutcome.ready;
			}
		}
	}

	const(ubyte)[] colorsFor(const Document doc, NodeId textNode) const
	{
		foreach (ref entry; entries[0 .. used]) {
			if (entry.outcome != HighlightOutcome.ready)
				continue;
			const colors = entry.overlay.colorsFor(doc, textNode);
			if (colors.length)
				return colors;
		}
		return null;
	}
}
