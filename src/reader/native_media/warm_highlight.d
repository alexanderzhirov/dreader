/// The warm highlight.js child: one loaded library serves every code block
/// of a reading session instead of a cold process (and a full library load)
/// per block. Built on the generic `WarmChild`.
///
/// Only explicit languages are served (the reader highlights only fenced
/// code with a `language-*` class). Automatic detection initializes and
/// retains the whole language registry (hundreds of MiB); it stays on the
/// one-shot worker with its own memory policy.
module reader.native_media.warm_highlight;

version (D_BetterC) {
} else {

	import reader.native_diagrams.warm_child : WarmChild;
	import reader.native_diagrams.gc_policy : automaticGcArgument;
	import reader.native_diagrams.record_data : CacheStatus;
	import reader.native_media.cache : MediaCache, MediaData;
	import reader.native_media.job : MediaWorkerOptions;
	import reader.native_media.spec : MediaSpec, MediaKind, validMediaSource,
		maxMediaSourceBytes, maxMediaLanguageBytes;
	import reader.native_diagrams.warm_protocol : maxWarmPayloadBytes;

	enum warmHighlightArgument = "--highlight-warm";

	static assert(maxMediaLanguageBytes + 1 + maxMediaSourceBytes <= maxWarmPayloadBytes,
			"every valid highlight request must fit one warm frame");

	private bool absolute(const(char)* path) pure nothrow @nogc
	{
		return path !is null && path[0] == '/';
	}

	/// Request payload: the language name, a newline, then the exact code
	/// bytes. Language names never contain a newline (see `validMediaSpec`).
	string encodeHighlightPayload(const(char)[] language, const(char)[] source) pure nothrow @safe
	{
		return (language ~ "\n" ~ source).idup;
	}

	/// Splits a payload into the highlight cache identity and its source.
	/// Accepts explicit-language requests only.
	bool decodeHighlightPayload(const(char)[] payload, out MediaSpec spec, out const(char)[] source) pure nothrow @safe @nogc
	{
		foreach (i, c; payload) {
			if (c != '\n')
				continue;
			spec = MediaSpec(MediaKind.highlight, 0, 0, payload[0 .. i]);
			source = payload[i + 1 .. $];
			return i && validMediaSource(spec, source);
		}
		return false;
	}

	/// True when a highlight request can use the warm child.
	bool warmHighlightEligible(const MediaSpec spec) pure nothrow @safe @nogc
	{
		return spec.kind == MediaKind.highlight && spec.language.length != 0;
	}

	/// highlight.js: the render-library pack is the only asset.
	struct HighlightWarmPolicy {
		alias Cache = MediaCache;
		alias Options = MediaWorkerOptions;
		enum workerArgument = warmHighlightArgument;
		enum size_t assetCount = 1;

		static const(char)*[assetCount] assets(const ref Options options) nothrow @nogc
		{
			return [options.packPath];
		}

		static bool validAssets(const ref Options options) nothrow @nogc
		{
			return absolute(options.packPath);
		}

		static bool validRequest(const Cache, const(char)[] payload) nothrow @nogc
		{
			MediaSpec spec;
			const(char)[] source;
			return decodeHighlightPayload(payload, spec, source);
		}

		static const(char)* gcArgument(const(char)[]) nothrow @nogc
		{
			return automaticGcArgument();
		}
		/// Independently load the published record for exactly this identity.
		static bool verify(Cache cache, const(char)[] payload, out size_t bytes) nothrow
		{
			MediaSpec spec;
			const(char)[] source;
			if (!decodeHighlightPayload(payload, spec, source))
				return false;
			MediaData data;
			if (cache.load(spec, source, data) != CacheStatus.hit)
				return false;
			bytes = data.markup.length;
			return true;
		}
	}

	alias WarmHighlightProcess = WarmChild!HighlightWarmPolicy;

	unittest {
		MediaSpec spec;
		const(char)[] source;
		assert(decodeHighlightPayload(encodeHighlightPayload("bash", "echo 1\nexit"), spec, source));
		assert(spec.language == "bash" && source == "echo 1\nexit");
		assert(!decodeHighlightPayload(encodeHighlightPayload("", "x"), spec, source));
		assert(!decodeHighlightPayload(encodeHighlightPayload("d", ""), spec, source));
		assert(!decodeHighlightPayload("no-newline", spec, source));
		assert(!decodeHighlightPayload("bad lang\nx", spec, source));
	}

}
