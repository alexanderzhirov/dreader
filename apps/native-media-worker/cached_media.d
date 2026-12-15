/// Worker-side cache acceptance shared by the one-shot and warm workers.
module cached_media;

import reader.native_media : MediaCache, MediaSpec, MediaData, MediaKind, CacheStatus;
import pbengine.highlight.model : HighlightedCode;
import pbengine.highlight.cached : decodeHighlightMarkup;

/// True when the cache already holds a usable record for exactly this
/// input. A raster envelope already verifies exact length, checksum and
/// key; highlight markup is also checked against the exact original text,
/// so an invalid-but-structured payload never turns into an endless HIT.
bool verifiedCacheHit(MediaCache cache, MediaSpec spec, const(char)[] input, ref MediaData prior)
{
	if (cache.load(spec, input, prior) != CacheStatus.hit)
		return false;
	if (spec.kind != MediaKind.highlight || prior.rawFallback)
		return true;
	HighlightedCode checked;
	return decodeHighlightMarkup(prior.markup, input, checked);
}
