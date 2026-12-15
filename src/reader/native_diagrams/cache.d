/// Fixed-identity diagram facade over the shared local record store.
module reader.native_diagrams.cache;

import reader.native_diagrams.record : nativeDiagramVersion, maxVersionBytes;
import reader.native_diagrams.eviction : CacheLimits;
import reader.native_diagrams.store : CacheRecordStore;
public import reader.native_diagrams.record_data : SvgData, CacheStatus;

/// GC-owned cache identity; no fd or process is held between operations.
final class DiagramCache {
	private CacheRecordStore storage;
	private string identity;
	private const(char)* configurationError;

	this() nothrow
	{
		storage = new CacheRecordStore;
	}

	nothrow bool configure(const(char)* absoluteDir,
			const(char)[] fingerprint = nativeDiagramVersion, CacheLimits limits = CacheLimits.init)
	{
		configurationError = null;
		identity = null;
		if (!fingerprint.length || fingerprint.length > maxVersionBytes) {
			configurationError = "Invalid native diagram cache fingerprint";
			return false;
		}
		if (!storage.configure(absoluteDir, limits))
			return false;
		identity = fingerprint.idup;
		return true;
	}

	nothrow CacheStatus load(const(char)[] source, ref SvgData result, bool touch = true)
	{
		return storage.load(identity, source, result, touch);
	}

nothrow @nogc:
	bool configured() const
	{
		return identity.length && storage.configured();
	}

	const(char)* directory() const
	{
		return configured() ? storage.directory() : null;
	}

	CacheLimits limits() const
	{
		return storage.limits();
	}

	const(char)[] versionFingerprint() const
	{
		return identity;
	}

	const(char)* error() const
	{
		return configurationError is null ? storage.error() : configurationError;
	}

	bool lastEvictionComplete() const
	{
		return !configured() || storage.lastEvictionComplete();
	}

	bool pathFor(const(char)[] source, char[] output) const
	{
		return storage.pathFor(identity, source, output);
	}

	bool store(const(char)[] source, const(char)[] svg, bool preserveExisting = false)
	{
		return storage.store(identity, source, svg, preserveExisting);
	}
}
