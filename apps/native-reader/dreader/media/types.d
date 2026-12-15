// Shared reader/worker candidate records. Dimensions are intrinsic to the
// reserved block, never inferred from cache contents after publication.
module dreader.media.types;

import pbengine.dom : NodeId;
import reader.native_media : MediaKind, MediaSpec, CacheStatus;
import dreader.media.source : MediaSource;

enum uint nativeChartHeight = 720, nativeMathHeight = 220, nativeDrawioPageHeight = 720;
enum size_t maxPendingMedia = 32;

struct PendingMedia {
	NodeId node;
	MediaKind kind;
	uint width, height;
	CacheStatus status;
	uint fontSize; // only inline math
	MediaSpec spec(const ref MediaSource source) const nothrow @nogc
	{
		return kind == MediaKind.inlineMath ? MediaSpec(kind, width, 0, null, fontSize,
				source.displayMath) : MediaSpec(kind, width, height, source.language);
	}
}

/// Raster replacement counters are separate from flowed code overlays:
/// reserved/visible/hits/misses etc count only chart and display math.
struct MediaMetrics {
	size_t reserved, visible, hits, misses, invalid, ioErrors, renderErrors, sourceErrors;
	size_t chartReserved, mathReserved, chartVisible, mathVisible, chartHits, mathHits;
	size_t drawioReserved, drawioVisible, drawioHits;
	size_t highlightVisible, highlightHits, highlightRaw, highlightMisses, highlightInvalid;
	size_t highlightIoErrors, highlightErrors, highlightSourceErrors;
	size_t inlineReserved, inlineVisible, inlineHits, inlineMisses, inlineRaw, inlineInvalid;
	size_t inlineIoErrors, inlineErrors, inlineSourceErrors, inlineMetricsReads;
	size_t pendingOverflow;
}
