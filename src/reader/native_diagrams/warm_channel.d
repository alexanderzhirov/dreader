/// Child side of the private warm-worker pipe pair, shared by every warm
/// worker kind (Mermaid, highlight.js): inherited-descriptor validation,
/// deadline-bounded frame transfer, and the sequential request loop with
/// its retention policy (request quota, peak RSS, idle lease). A service
/// sees only a validated payload; it never handles paths or frames.
module reader.native_diagrams.warm_channel;

version (D_BetterC) {
} else {

	import reader.native_diagrams.warm_protocol;
	import core.memory : GC;
	import core.time : MonoTime;
	import core.stdc.stdio : printf, fflush, stdout;
	import core.stdc.errno : errno, EINTR;
	import core.sys.posix.poll : poll, pollfd, POLLIN, POLLOUT;
	import core.sys.posix.unistd : read, write, close;
	import core.sys.posix.fcntl : fcntl, F_GETFL, F_SETFD, FD_CLOEXEC,
		O_ACCMODE, O_RDONLY, O_WRONLY;
	import core.sys.posix.sys.stat : stat_t, fstat, S_ISFIFO;
	import core.sys.posix.sys.resource : getrusage, rusage, RUSAGE_SELF;

	/// Bound for a frame or payload once its transfer has begun.
	enum uint warmTransferTimeoutMs = 5_000;

	/// Parses an inherited descriptor number (never stdin/stdout/stderr).
	bool decimalFd(const(char)* text, out int fd) pure nothrow @nogc
	{
		if (text is null || !*text)
			return false;
		foreach (i; 0 .. 11) {
			const c = text[i];
			if (!c)
				return fd >= 3;
			if (c < '0' || c > '9')
				return false;
			const digit = c - '0';
			if (fd > (int.max - digit) / 10)
				return false;
			fd = fd * 10 + digit;
		}
		return false;
	}

	private bool pipeEndpoint(int fd, int mode) nothrow @nogc
	{
		stat_t st;
		if (fd < 3 || fstat(fd, &st) || !S_ISFIFO(st.st_mode))
			return false;
		const flags = fcntl(fd, F_GETFL);
		return flags >= 0 && (flags & O_ACCMODE) == mode && fcntl(fd, F_SETFD, FD_CLOEXEC) == 0;
	}

	double elapsedMs(MonoTime start) nothrow @nogc
	{
		return (MonoTime.currTime - start).total!"usecs" / 1000.0;
	}

	enum ReadState : ubyte {
		complete,
		idle,
		closed,
		malformed
	}

	/// The inherited request/reply pipes. Owns both descriptors: they are
	/// closed deterministically when the channel leaves scope.
	struct WarmChannel {
		private int readFd = -1, writeFd = -1;
		@disable this(this);

		/// Adopts the two descriptor arguments: distinct FIFOs opened read-only
		/// and write-only respectively; both become close-on-exec.
		bool open(const(char)* readText, const(char)* writeText) nothrow @nogc
		{
			int r, w;
			if (!decimalFd(readText, r) || !decimalFd(writeText, w) || r == w
					|| !pipeEndpoint(r, O_RDONLY) || !pipeEndpoint(w, O_WRONLY))
				return false;
			readFd = r;
			writeFd = w;
			return true;
		}

		~this() nothrow @nogc
		{
			if (readFd >= 0)
				close(readFd);
			if (writeFd >= 0)
				close(writeFd);
			readFd = writeFd = -1;
		}

		/// Poll before every blocking read, with an absolute finite transfer
		/// budget. EOF at the frame boundary is normal parent shutdown; a
		/// partial header/payload or over-deadline source never reaches a service.
		ReadState receive(void[] bytes, uint timeoutMs) nothrow
		{
			const start = MonoTime.currTime;
			size_t received;
			while (received < bytes.length) {
				const elapsed = (MonoTime.currTime - start).total!"msecs";
				if (elapsed >= timeoutMs)
					return received ? ReadState.malformed : ReadState.idle;
				pollfd ready = pollfd(readFd, POLLIN, 0);
				const result = .poll(&ready, 1, cast(int)(timeoutMs - elapsed));
				if (result < 0) {
					if (errno == EINTR)
						continue;
					return ReadState.malformed;
				}
				if (!result)
					return received ? ReadState.malformed : ReadState.idle;
				// HUP may follow data; read first to consume bytes still buffered.
				const count = read(readFd, cast(ubyte*) bytes.ptr + received,
						bytes.length - received);
				if (count < 0) {
					if (errno == EINTR)
						continue;
					return ReadState.malformed;
				}
				if (!count)
					return received ? ReadState.malformed : ReadState.closed;
				received += cast(size_t) count;
			}
			return ReadState.complete;
		}

		bool reply(WarmReply message) nothrow
		{
			WarmFrame frame;
			if (!encodeReply(message, frame))
				return false;
			const start = MonoTime.currTime;
			size_t sent;
			while (sent < frame.length) {
				const elapsed = (MonoTime.currTime - start).total!"msecs";
				if (elapsed >= warmTransferTimeoutMs)
					return false;
				pollfd ready = pollfd(writeFd, POLLOUT, 0);
				const result = .poll(&ready, 1, cast(int)(warmTransferTimeoutMs - elapsed));
				if (result < 0) {
					if (errno == EINTR)
						continue;
					return false;
				}
				if (!result || !(ready.revents & POLLOUT))
					return false;
				const count = write(writeFd, frame.ptr + sent, frame.length - sent);
				if (count < 0) {
					if (errno == EINTR)
						continue;
					return false;
				}
				if (!count)
					return false;
				sent += cast(size_t) count;
			}
			return true;
		}
	}

	/// One kind of warm worker session behind the shared request loop.
	interface WarmService {
		/// Executes one validated request and publishes its cache record
		/// before returning. A non-null `retire` reason ends the session after
		/// the reply (failure, an empty daemon, a non-reusable Realm, ...).
		WarmReply execute(uint id, const(char)[] payload, bool preserveCache,
				out const(char)* retire);
	}

	/// How long one child may serve: memory is traded for latency within
	/// these bounds, then the child exits and the next request starts fresh.
	struct WarmRetention {
		uint maxRequests = warmMaxRenders;
		size_t peakRssKiB = warmPeakRssKiB;
		uint idleMs = warmIdleMs;
	}

	private long peakRss() nothrow @nogc
	{
		rusage usage;
		return getrusage(RUSAGE_SELF, &usage) == 0 && usage.ru_maxrss > 0
			? cast(long) usage.ru_maxrss : -1;
	}

	/// Serves sequential requests until an idle lease expires, the parent
	/// closes the pipe, the session retires or the protocol is violated.
	/// Returns the process exit code. `tag` prefixes the diagnostic lines.
	int serveWarmRequests(ref WarmChannel channel, WarmService service,
			const WarmRetention retention, const(char)* tag)
	{
		uint expected = 1;
		for (;;) {
			WarmFrame frame;
			final switch (channel.receive(frame[], retention.idleMs)) {
			case ReadState.idle:
				printf("%s warm stop reason=idle\n", tag);
				return 0;
			case ReadState.closed:
				printf("%s warm stop reason=eof\n", tag);
				return 0;
			case ReadState.malformed:
				return 1;
			case ReadState.complete:
				break;
			}
			WarmRequest request;
			if (!decodeRequest(frame, request) || request.id != expected)
				return 1;
			auto payload = new char[request.sourceBytes];
			if (channel.receive(payload, warmTransferTimeoutMs) != ReadState.complete)
				return 1;

			const start = MonoTime.currTime;
			const heap = GC.stats();
			const profile = GC.profileStats();
			const(char)* retire;
			auto reply = service.execute(request.id, payload, request.preserveCache, retire);
			if (expected >= retention.maxRequests && retire is null)
				retire = "quota";
			const rss = peakRss();
			if ((rss < 0 || cast(ulong) rss > retention.peakRssKiB) && retire is null)
				retire = "rss";
			reply.retire = reply.retire || retire !is null;
			const gc = GC.profileStats();
			printf("%s warm request=%u status=%u library_reused=%u cache_hit=%u retire=%u requests_served=%u elapsed_ms=%.3f peak_rss_kib=%lld allocated_thread_bytes=%llu gc_collections=%zu gc_pause_us=%lld retire_reason=%s\n",
					tag, reply.id, cast(uint) reply.status,
					cast(uint) reply.libraryReused, cast(uint) reply.cacheHit,
					cast(uint) reply.retire, expected, elapsedMs(start), rss, GC.stats()
						.allocatedInCurrentThread - heap.allocatedInCurrentThread,
					gc.numCollections - profile.numCollections, (gc.totalPauseTime - profile.totalPauseTime)
						.total!"usecs", retire is null ? "none" : retire);
			fflush(stdout);
			++expected;
			// Publication and validation precede the reply; a failure cannot
			// accidentally be mistaken for success by the parent process.
			if (!channel.reply(reply))
				return 1;
			if (reply.retire)
				return reply.status == WarmStatus.success ? 0 : 1;
		}
	}

	unittest {
		int fd;
		assert(decimalFd("3", fd) && fd == 3);
		assert(decimalFd("2147483647", fd) && fd == int.max);
		assert(!decimalFd("2", fd) && !decimalFd("", fd) && !decimalFd("4x", fd));
		assert(!decimalFd("2147483648", fd) && !decimalFd(null, fd));
	}

}
