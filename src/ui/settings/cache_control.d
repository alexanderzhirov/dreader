/// Explicit UI cache actions. Call only after closing/draining the session.
module ui.settings.cache_control;

import reader.native_diagrams.eviction : CacheLimits, clearOwnedCache, trimOwnedCache;
import ui.library.persistence : validStatePath;
import std.string : toStringz;

bool clearCache(string privateDirectory, out size_t removed)
{
	return validStatePath(privateDirectory) && clearOwnedCache(privateDirectory.toStringz, removed);
}

bool applyCacheLimits(string privateDirectory, CacheLimits limits)
{
	return validStatePath(privateDirectory) && trimOwnedCache(privateDirectory.toStringz, limits);
}
