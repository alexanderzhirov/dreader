/// Shared local media keys/cache/job API, independent of JS or renderer.
module reader.native_media;
public import reader.native_media.spec : MediaKind, MediaSpec, validMediaSpec,
	validMediaSource, mediaKindName, maxMediaSourceBytes,
	maxMediaRasterBytes, maxMediaMarkupBytes, maxMediaDimension, maxMediaLanguageBytes;
public import reader.native_media.cache : MediaCache, MediaData;
public import reader.native_media.inline_record : InlineMathMetrics, maxInlineMathRasterBytes;
public import reader.native_media.job : MediaJob, MediaWorkerOptions;
public import reader.native_diagrams : CacheStatus, CacheLimits, JobStatus;
