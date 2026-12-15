/// Private, versioned frame codec for the reader-owned local Mermaid child.
/// Requests carry only length-bearing diagram bytes, never paths or code for
/// the child to execute. The cache and asset paths are fixed at spawn.
module reader.native_diagrams.warm_protocol;

version (D_BetterC) {
} else {

	import reader.native_diagrams.record : maxDiagramSourceBytes;
	import reader.js_engine : jsEngineProtocolTag;

	enum warmWorkerArgument = "--mermaid-warm";
	/// Memory is traded for render latency: a loaded library (several seconds
	/// to load on PB740) survives a long read between diagrams and a series
	/// of diagrams, bounded by the idle lease, the request quota and peak RSS.
	enum uint warmIdleMs = 300_000;
	// QuickJS grows 21 -> 36 MiB over 64 host requests (ARM/QEMU 57 MiB at
	// #64), far below the RSS threshold: it keeps its library for 64 renders.
	enum uint warmMaxRenders = 64;
	/// Idle-reuse high-water threshold, not a replacement for the existing
	/// interpreter limits or active-job watchdog. Heavy sessions are retired.
	enum size_t warmPeakRssKiB = 256 * 1024;

	/// Largest request payload: a source plus a short per-kind header (for
	/// highlight.js, the language line).
	enum size_t maxWarmPayloadBytes = maxDiagramSourceBytes + 128;

	enum size_t warmFrameBytes = 16;
	alias WarmFrame = ubyte[warmFrameBytes];

	private enum ubyte protocolVersion = 1;
	private enum ubyte requestType = 1;
	private enum ubyte preserveCacheFlag = 1;
	private enum ubyte replyType = 2;
	private enum ubyte cacheHitFlag = 1;
	private enum ubyte reusedFlag = 2;
	private enum ubyte retireFlag = 4;
	private enum ubyte allFlags = cacheHitFlag | reusedFlag | retireFlag;
	private immutable ubyte[4] magic = [0x50, 0x42, 0x57, 0x4D]; // PBWM

	struct WarmRequest {
		uint id;
		uint sourceBytes;
		bool preserveCache = false;
	}

	enum WarmStatus : uint {
		success,
		cache,
		font,
		prepare,
		library,
		render,
		validate,
		publish,
		cacheFull
	}

	struct WarmReply {
		uint id;
		WarmStatus status;
		bool cacheHit;
		bool libraryReused;
		bool retire;
	}

	private uint load32(const(ubyte)[] bytes) pure nothrow @nogc @safe
	{
		assert(bytes.length == 4);
		uint value;
		foreach_reverse (b; bytes)
			value = (value << 8) | b;
		return value;
	}

	private void store32(ubyte[] bytes, uint value) pure nothrow @nogc @safe
	{
		assert(bytes.length == 4);
		foreach (ref b; bytes) {
			b = cast(ubyte) value;
			value >>= 8;
		}
	}

	private void header(ref WarmFrame frame, ubyte kind, ubyte flags, uint id, uint value) pure nothrow @nogc @safe
	{
		frame[0 .. 4] = magic[];
		frame[4] = protocolVersion;
		frame[5] = kind;
		frame[6] = flags;
		frame[7] = jsEngineProtocolTag;
		store32(frame[8 .. 12], id);
		store32(frame[12 .. 16], value);
	}

	private bool validHeader(const ref WarmFrame frame, ubyte kind) pure nothrow @nogc @safe
	{
		return frame[0 .. 4] == magic[] && frame[4] == protocolVersion
			&& frame[5] == kind && frame[7] == jsEngineProtocolTag && load32(frame[8 .. 12]) != 0;
	}

	private bool validRequest(const ref WarmRequest request) pure nothrow @nogc @safe
	{
		return request.id != 0 && request.sourceBytes != 0
			&& request.sourceBytes <= maxWarmPayloadBytes;
	}

	bool encodeRequest(WarmRequest request, out WarmFrame frame) pure nothrow @nogc @safe
	{
		if (!validRequest(request))
			return false;
		header(frame, requestType, request.preserveCache ? preserveCacheFlag : 0,
				request.id, request.sourceBytes);
		return true;
	}

	bool decodeRequest(const ref WarmFrame frame, out WarmRequest request) pure nothrow @nogc @safe
	{
		if (!validHeader(frame, requestType) || (frame[6] & ~preserveCacheFlag))
			return false;
		auto decoded = WarmRequest(load32(frame[8 .. 12]),
				load32(frame[12 .. 16]), (frame[6] & preserveCacheFlag) != 0);
		if (!validRequest(decoded))
			return false;
		request = decoded;
		return true;
	}

	private bool validReply(const ref WarmReply reply) pure nothrow @nogc @safe
	{
		return reply.id != 0 && cast(uint) reply.status <= cast(uint) WarmStatus.max
			&& (!reply.cacheHit || (reply.status == WarmStatus.success && !reply.libraryReused))
			&& (reply.status == WarmStatus.success || reply.retire);
	}

	bool encodeReply(WarmReply reply, out WarmFrame frame) pure nothrow @nogc @safe
	{
		if (!validReply(reply))
			return false;
		const flags = cast(ubyte)((reply.cacheHit ? cacheHitFlag
				: 0) | (reply.libraryReused ? reusedFlag : 0) | (reply.retire ? retireFlag : 0));
		header(frame, replyType, flags, reply.id, cast(uint) reply.status);
		return true;
	}

	bool decodeReply(const ref WarmFrame frame, out WarmReply reply) pure nothrow @nogc @safe
	{
		if (!validHeader(frame, replyType) || (frame[6] & ~allFlags))
			return false;
		const flags = frame[6];
		auto decoded = WarmReply(load32(frame[8 .. 12]),
				cast(WarmStatus) load32(frame[12 .. 16]), (flags & cacheHitFlag) != 0,
				(flags & reusedFlag) != 0, (flags & retireFlag) != 0);
		if (!validReply(decoded))
			return false;
		reply = decoded;
		return true;
	}

	const(char)* warmStatusMessage(WarmStatus status) pure nothrow @nogc @safe
	{
		final switch (status) {
		case WarmStatus.success:
			return "";
		case WarmStatus.cache:
			return "Warm worker cache configuration failed";
		case WarmStatus.font:
			return "Warm worker font preparation failed";
		case WarmStatus.prepare:
			return "Warm worker session preparation failed";
		case WarmStatus.library:
			return "Warm worker module load failed";
		case WarmStatus.render:
			return "Warm worker render failed";
		case WarmStatus.validate:
			return "Warm worker output validation failed";
		case WarmStatus.publish:
			return "Warm worker cache publication failed";
		case WarmStatus.cacheFull:
			return "Speculative cache publication would evict an existing record";
		}
	}

	unittest {
		WarmFrame frame;
		WarmRequest parsed;
		assert(encodeRequest(WarmRequest(0x12345678, maxDiagramSourceBytes), frame));
		assert(frame[8 .. 12] == [0x78, 0x56, 0x34, 0x12]);
		assert(decodeRequest(frame, parsed) && parsed == WarmRequest(0x12345678,
				maxDiagramSourceBytes));
		foreach (i; 0 .. 8) {
			auto bad = frame;
			bad[i] ^= 0x80;
			assert(!decodeRequest(bad, parsed));
		}
		assert(!encodeRequest(WarmRequest(1, 0), frame));
		assert(encodeRequest(WarmRequest(1, maxWarmPayloadBytes), frame));
		assert(!encodeRequest(WarmRequest(1, maxWarmPayloadBytes + 1), frame));
		assert(!encodeRequest(WarmRequest(0, 1), frame));
		assert(encodeRequest(WarmRequest(1, 321, true), frame));
		assert(decodeRequest(frame, parsed) && parsed.preserveCache && parsed.sourceBytes == 321);
		WarmReply reply;
		const good = WarmReply(42, WarmStatus.success, false, true, false);
		assert(encodeReply(good, frame) && decodeReply(frame, reply) && good == reply);
		assert(!decodeRequest(frame, parsed));
		auto bad = frame;
		bad[6] |= 0x80;
		assert(!decodeReply(bad, reply));
		bad = frame;
		bad[12] = 255;
		assert(!decodeReply(bad, reply));
		assert(!encodeReply(WarmReply(1, WarmStatus.render, false, true, false), frame));
		assert(!encodeReply(WarmReply(1, WarmStatus.render, true, false, true), frame));
		assert(!encodeReply(WarmReply(1, WarmStatus.success, true, true, false), frame));
		assert(encodeReply(WarmReply(1, WarmStatus.render, false, true, true), frame));
		assert(decodeReply(frame, reply) && reply.retire && reply.libraryReused);
	}

}
