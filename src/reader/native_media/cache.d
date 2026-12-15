// Typed facade over exactly the same native-diagram record store and LRU.
// Raster records are exact raw or compressed grayscale W*H; highlight uses M+verified
// markup; inline math uses a versioned baseline-crop envelope. R is a
// deterministic raw fallback for highlight/inline math only.
module reader.native_media.cache;

import reader.native_media.spec;
import reader.native_media.inline_record;
import reader.native_media.raster_record : RasterRecord, RasterDecode,
	decodeRaster, RasterChunkVisitor, streamRaster, verifyRaster;
import reader.native_diagrams : SvgData, CacheStatus, CacheLimits;
import reader.native_diagrams.store : CacheRecordStore;
import std.array : uninitializedArray;
import core.exception : OutOfMemoryError;

struct MediaData {
	private SvgData entry;
	private immutable(ubyte)[] decoded;
	private MediaKind kind;
	private bool ready, inlineBitmap;
	private InlineMathMetrics inlineSize;

nothrow @nogc:
	void clear()
	{
		entry.clear();
		decoded = null;
		ready = inlineBitmap = false;
		kind = MediaKind.init;
		inlineSize = InlineMathMetrics.init;
	}

	const(ubyte)[] pixels() const
	{
		if (!ready || kind == MediaKind.highlight)
			return null;
		auto bytes = entry.text();
		if (kind == MediaKind.inlineMath)
			return inlineBitmap ? cast(const(ubyte)[]) bytes[inlineHeaderBytes .. $] : null;
		return decoded.length ? decoded : cast(const(ubyte)[]) bytes;
	}

	InlineMathMetrics inlineMetrics() const
	{
		return inlineSize;
	}

	const(char)[] markup() const
	{
		auto bytes = entry.text();
		return ready && kind == MediaKind.highlight && bytes.length
			&& bytes[0] == 'M' ? bytes[1 .. $] : null;
	}

	bool rawFallback() const
	{
		auto bytes = entry.text();
		return ready && (kind == MediaKind.highlight
				|| kind == MediaKind.inlineMath) && bytes.length == 1 && bytes[0] == 'R';
	}
}

final class MediaCache {
	private CacheRecordStore storage;
	private const(char)* reason;
	private bool evictionComplete = true;
	private bool visitingRaster;

	this() nothrow
	{
		storage = new CacheRecordStore;
	}

nothrow:
	@nogc bool configured() const
	{
		return storage.configured();
	}

	@nogc const(char)* directory() const
	{
		return storage.directory();
	}

	@nogc const(char)* error() const
	{
		return reason is null ? "" : reason;
	}

	@nogc CacheLimits limits() const
	{
		return storage.limits();
	}

	@nogc bool lastEvictionComplete() const
	{
		return evictionComplete;
	}

	bool configure(const(char)* absoluteDir, CacheLimits limits = CacheLimits.init)
	{
		reason = null;
		evictionComplete = true;
		if (!storage.configure(absoluteDir, limits)) {
			reason = storage.error();
			return false;
		}
		return true;
	}

	@nogc private bool fail(const(char)* message)
	{
		reason = message;
		return false;
	}
	// Dynamic typed media keys use a small stack fingerprint. The store
	// owns its directory once; no class allocation or stat per lookup.
	@nogc private bool key(MediaSpec spec, const(char)[] source, char[] fingerprint, out size_t used) const
	{
		return configured() && validMediaSource(spec, source)
			&& makeMediaFingerprint(spec, fingerprint, used);
	}

	@nogc bool pathFor(MediaSpec spec, const(char)[] source, char[] output) const
	{
		char[maxMediaFingerprintBytes] fingerprint;
		size_t used;
		return key(spec, source, fingerprint[], used)
			&& storage.pathFor(fingerprint[0 .. used], source, output);
	}

	private CacheStatus fetch(MediaSpec spec, const(char)[] source, ref SvgData output, bool touch)
	{
		output.clear();
		reason = null;
		char[maxMediaFingerprintBytes] fingerprint;
		size_t used;
		if (!key(spec, source, fingerprint[], used)) {
			reason = "Invalid native media request";
			return CacheStatus.invalid;
		}
		const status = storage.load(fingerprint[0 .. used], source, output, touch);
		if (status != CacheStatus.hit)
			reason = storage.error();
		return status;
	}

	private CacheStatus decodeStatus(RasterDecode decoded) @nogc
	{
		final switch (decoded) {
		case RasterDecode.ok:
			return CacheStatus.hit;
		case RasterDecode.allocation:
			reason = "Cannot allocate decompressed raster";
			return CacheStatus.ioError;
		case RasterDecode.invalid:
			reason = "Invalid native media payload envelope/size";
			return CacheStatus.invalid;
		}
	}

	private bool blockRaster(MediaSpec spec) pure @safe @nogc
	{
		return spec.kind == MediaKind.chart || spec.kind == MediaKind.math
			|| spec.kind == MediaKind.drawio;
	}

	/// Stream a block into the foreground staging buffer. Chunk slices are
	/// ephemeral and provisional until status=hit; no decoded raster is
	/// retained by the cache. On invalid/ioError the caller must not publish
	/// partial results and must replace the entire visible box with fallback.
	/// Immutable, independently retainable load() semantics are unchanged.
	CacheStatus visitRasterChunks(MediaSpec spec, const(char)[] source,
			scope RasterChunkVisitor visitor, out bool accepted, bool touch = true)
	{
		if (!blockRaster(spec) || visitor is null || visitingRaster) {
			reason = "Invalid or nested native raster visitor";
			return CacheStatus.invalid;
		}
		visitingRaster = true;
		scope (exit)
			visitingRaster = false;
		SvgData record;
		const status = fetch(spec, source, record, touch);
		if (status != CacheStatus.hit)
			return status;
		const payload = record.text();
		const expected = cast(size_t) spec.width * spec.height;
		if (payload.length == expected) {
			accepted = visitor(0, cast(const(ubyte)[]) payload);
			return CacheStatus.hit;
		}
		return decodeStatus(streamRaster(payload, expected, visitor, accepted));
	}

	/// Verification for scheduling/completion: read the record through the
	/// same key/source/checksum gate as load, validate the entire zlib stream
	/// with bounded scratch and report decoded byte count without creating
	/// an immutable full raster which no consumer will paint.
	CacheStatus validateRaster(MediaSpec spec, const(char)[] source,
			out size_t decodedBytes, bool touch = true)
	{
		if (!blockRaster(spec)) {
			reason = "Invalid native raster verification";
			return CacheStatus.invalid;
		}
		SvgData record;
		const status = fetch(spec, source, record, touch);
		if (status != CacheStatus.hit)
			return status;
		const payload = record.text();
		const expected = cast(size_t) spec.width * spec.height;
		const decoded = payload.length == expected ? CacheStatus.hit
			: decodeStatus(verifyRaster(payload, expected));
		if (decoded == CacheStatus.hit)
			decodedBytes = expected;
		return decoded;
	}

	CacheStatus load(MediaSpec spec, const(char)[] source, ref MediaData output, bool touch = true)
	{
		output.clear();
		const status = fetch(spec, source, output.entry, touch);
		if (status != CacheStatus.hit)
			return status;
		const payload = output.entry.text();
		bool valid;
		if (spec.kind == MediaKind.highlight) {
			valid = payload.length && (payload[0] == 'M' && payload.length > 1
					|| payload[0] == 'R' && payload.length == 1);
		} else if (spec.kind == MediaKind.inlineMath) {
			valid = payload.length == 1 && payload[0] == 'R';
			if (!valid && decodeInlineMathHeader(spec, payload, output.inlineSize)) {
				output.inlineBitmap = true;
				valid = true;
			}
		} else {
			const expected = cast(size_t) spec.width * spec.height;
			valid = payload.length == expected; // legacy/small/incompressible raw
			if (!valid) {
				const status_ = decodeRaster(payload, expected, output.decoded);
				if (status_ != RasterDecode.ok) {
					output.clear();
					return decodeStatus(status_);
				}
				valid = true;
				// The lossless decoded result no longer needs the compressed
				// record bytes. Release that reference before painting.
				if (valid)
					output.entry.clear();
			}
		}
		if (!valid) {
			output.clear();
			reason = "Invalid native media payload envelope/size";
			return CacheStatus.invalid;
		}
		output.kind = spec.kind;
		output.ready = true;
		return CacheStatus.hit;
	}

	@nogc private bool store(MediaSpec spec, const(char)[] source, const(char)[] payload)
	{
		reason = null;
		evictionComplete = true;
		char[maxMediaFingerprintBytes] fingerprint;
		size_t used;
		if (!key(spec, source, fingerprint[], used))
			return fail("Invalid native media request");
		const ok = storage.store(fingerprint[0 .. used], source, payload);
		reason = storage.error();
		evictionComplete = storage.lastEvictionComplete();
		return ok;
	}

	@nogc bool storeRaster(MediaSpec spec, const(char)[] source, const(ubyte)[] pixels)
	{
		if ((spec.kind != MediaKind.chart && spec.kind != MediaKind.math
				&& spec.kind != MediaKind.drawio) || !validMediaSpec(spec)
				|| pixels.length != cast(size_t) spec.width * spec.height)
			return fail("Invalid native media raster dimensions");
		RasterRecord compressed;
		if (compressed.compress(pixels))
			return store(spec, source, cast(const(char)[]) compressed.bytes);
		return store(spec, source, cast(const(char)[]) pixels);
	}

	bool storeInlineMath(MediaSpec spec, const(char)[] source,
			InlineMathMetrics metrics, const(ubyte)[] pixels)
	{
		if (!validInlineMathMetrics(spec, metrics)
				|| pixels.length != cast(size_t) metrics.width * metrics.height)
			return fail("Invalid inline math metrics or raster dimensions");
		const length = inlineHeaderBytes + pixels.length;
		char[] payload;
		try
			payload = uninitializedArray!(char[])(length);
		catch (OutOfMemoryError)
			return fail("Cannot allocate inline math envelope");
		encodeInlineMathHeader(payload[0 .. inlineHeaderBytes], metrics);
		payload[inlineHeaderBytes .. $] = cast(const(char)[]) pixels;
		return store(spec, source, payload);
	}
	// Worker must verify the markup against exact source before storing it;
	// foreground decodes with the same native HighlightedCode validator.
	bool storeHighlight(MediaSpec spec, const(char)[] source, const(char)[] markup)
	{
		if (spec.kind != MediaKind.highlight || !markup.length || markup.length
				> maxMediaMarkupBytes)
			return fail("Invalid native highlight markup size");
		char[] payload;
		try
			payload = uninitializedArray!(char[])(markup.length + 1);
		catch (OutOfMemoryError)
			return fail("Cannot allocate native highlight envelope");
		payload[0] = 'M';
		payload[1 .. $] = markup;
		return store(spec, source, payload);
	}

	@nogc bool storeRawFallback(MediaSpec spec, const(char)[] source)
	{
		return spec.kind == MediaKind.highlight || spec.kind == MediaKind.inlineMath ? store(spec,
				source, "R") : fail("Raw fallback is only valid for highlight/inline math");
	}
}
