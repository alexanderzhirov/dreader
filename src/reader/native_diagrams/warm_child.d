/// One warm local worker child (Mermaid, highlight.js, ...), owned
/// exclusively by a low-priority reader lane. Only immutable request
/// payloads traverse the private pipe. All request writes and reply reads
/// are nonblocking; a child PID is never forgotten before waitpid has
/// reaped it, even when a request fails or is cancelled. A `Policy` supplies
/// the worker arguments, request validation and the post-ACK cache check.
module reader.native_diagrams.warm_child;

version (D_BetterC) {
} else {

	import reader.native_diagrams.process : JobStatus;
	import reader.native_diagrams.io : absolute, view, copyZ, pathLimit;
	import reader.native_diagrams.eviction : CacheLimits;
	import reader.native_diagrams.limits_cli : CacheLimitArguments;
	import reader.native_diagrams.warm_protocol;
	import reader.js_engine : jsEngineArgument;

	import core.stdc.errno : errno, EINTR, EAGAIN, EWOULDBLOCK, ECHILD, ESRCH, EPIPE;
	import core.stdc.stdio : snprintf;
	import core.stdc.string : strcmp;
	import core.sys.posix.fcntl : fcntl, F_GETFL, F_SETFL, O_NONBLOCK, O_CLOEXEC;
	import core.sys.posix.unistd : pipe2, read, write, fdClose = close, environ;
	import core.sys.posix.spawn : posix_spawn, posix_spawn_file_actions_t, posix_spawn_file_actions_init,
		posix_spawn_file_actions_adddup2, posix_spawn_file_actions_destroy;
	import core.sys.posix.sys.types : pid_t;
	import core.sys.posix.sys.wait : waitpid, WNOHANG, WIFEXITED, WEXITSTATUS,
		WIFSIGNALED, WTERMSIG;
	import core.sys.posix.sys.resource : getpriority, PRIO_PROCESS;
	import core.sys.posix.signal : kill, SIGKILL, SIGPIPE, sigset_t, sigemptyset, sigaddset,
		sigpending, sigismember, pthread_sigmask, SIG_BLOCK, SIG_SETMASK, sigtimedwait;
	import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC;

	private bool monotonicMs(out ulong result) nothrow @nogc
	{
		timespec now;
		if (clock_gettime(CLOCK_MONOTONIC, &now) != 0 || now.tv_sec < 0
				|| now.tv_nsec < 0 || now.tv_nsec >= 1_000_000_000
				|| cast(ulong) now.tv_sec > (ulong.max - 999) / 1000)
			return false;
		result = cast(ulong) now.tv_sec * 1000 + cast(ulong) now.tv_nsec / 1_000_000;
		return true;
	}

	private bool nonblocking(int fd) nothrow @nogc
	{
		const flags = fcntl(fd, F_GETFL);
		return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
	}

	/// SIGPIPE must never terminate the reading process if a worker dies
	/// mid-request. Temporarily block it on this thread only, and consume
	/// a signal produced by our failed write if it wasn't already pending.
	private auto safePipeWrite(int fd, const(void)* data, size_t size) nothrow @nogc
	{
		sigset_t pipeSignal, oldMask, pending;
		if (sigemptyset(&pipeSignal) || sigaddset(&pipeSignal, SIGPIPE))
			return cast(typeof(write(fd, data, size)))-1;
		const maskError = pthread_sigmask(SIG_BLOCK, &pipeSignal, &oldMask);
		if (maskError) {
			errno = maskError;
			return cast(typeof(write(fd, data, size)))-1;
		}
		const wasPending = sigpending(&pending) == 0 && sigismember(&pending, SIGPIPE) == 1;
		const count = write(fd, data, size);
		const saved = errno;
		if (count < 0 && saved == EPIPE && !wasPending) {
			timespec immediate;
			while (sigtimedwait(&pipeSignal, null, &immediate) < 0 && errno == EINTR) {
			}
		}
		pthread_sigmask(SIG_SETMASK, &oldMask, null);
		errno = saved;
		return count;
	}

	alias WarmProcessHook = void delegate() nothrow @nogc;

	/// Explicitly close before the lane terminates. No GC finalizer operates
	/// on the PID or descriptors. Hooks account for the actual owned lifetime,
	/// including idle warm processes, not just active requests.
	final class WarmChild(Policy) {
		private enum pathSlots = Policy.assetCount + 2; // executable, assets..., cache
		private pid_t child;
		private int requestFd = -1, replyFd = -1;
		private bool killing;
		private WarmProcessHook startedHook, reapedHook;
		private uint leaseMs;
		private char[pathLimit][pathSlots] paths;
		private char[128] gcOption;
		private CacheLimits activeLimits;

		private JobStatus current, pendingTerminal;
		private const(char)* reason;
		private int workerExit = -1;
		private ulong deadlineMs, idleDeadlineMs, retireDeadlineMs;
		private uint nextId, activeId;
		private immutable(char)[] source;
		private Policy.Cache cache;
		private WarmFrame requestHeader, replyHeader;
		private size_t requestSent, sourceSent, replyRead;
		private bool launchedRequest, sentRequest, hadPriorSession;
		private bool sawReply;
		private WarmReply reply;
		private size_t payload;

		this(WarmProcessHook started = null, WarmProcessHook reaped = null,
				uint idleLeaseMs = warmIdleMs)
		{
			startedHook = started;
			reapedHook = reaped;
			leaseMs = idleLeaseMs && idleLeaseMs <= warmIdleMs ? idleLeaseMs : warmIdleMs;
		}

		@property bool ownsProcess() const nothrow @nogc
		{
			return child > 0;
		}

		@property JobStatus status() const nothrow @nogc
		{
			return current;
		}

		@property const(char)* error() const nothrow @nogc
		{
			return reason is null ? "" : reason;
		}

		@property int exitCode() const nothrow @nogc
		{
			return workerExit;
		}

		@property bool launched() const nothrow @nogc
		{
			return launchedRequest;
		}

		@property bool requestDelivered() const nothrow @nogc
		{
			return sentRequest;
		}

		@property bool libraryReused() const nothrow @nogc
		{
			return sawReply && reply.libraryReused;
		}

		@property bool cacheHit() const nothrow @nogc
		{
			return sawReply && reply.cacheHit;
		}

		@property bool receivedReply() const nothrow @nogc
		{
			return sawReply;
		}

		@property WarmStatus replyStatus() const nothrow @nogc
		{
			return reply.status;
		}

		@property size_t payloadBytes() const nothrow @nogc
		{
			return payload;
		}
		/// A bounded cold retry is appropriate after a failed reused session
		/// or transport failure. Never retry an acknowledged cold render error.
		@property bool canRetryCold() const nothrow @nogc
		{
			return current == JobStatus.failed && remainingTimeoutMs() && (!sawReply
					|| reply.status != WarmStatus.cacheFull) && (!sawReply
					|| reply.status == WarmStatus.success || hadPriorSession || reply.libraryReused);
		}

		uint remainingTimeoutMs() const nothrow @nogc
		{
			ulong now;
			if (!deadlineMs || !monotonicMs(now) || now >= deadlineMs)
				return 0;
			return cast(uint)(deadlineMs - now);
		}

		private void closeDescriptors() nothrow @nogc
		{
			if (requestFd >= 0)
				fdClose(requestFd);
			if (replyFd >= 0)
				fdClose(replyFd);
			requestFd = replyFd = -1;
		}

		private void stopProcess() nothrow @nogc
		{
			closeDescriptors();
			if (child > 0 && !killing) {
				killing = true;
				// PID is still owned; never signal an already reaped process.
				if (kill(child, SIGKILL) != 0 && errno != ESRCH && reason is null)
					reason = "Cannot terminate warm worker";
			}
		}

		private bool reap(bool block = false) nothrow @nogc
		{
			if (child <= 0)
				return true;
			int waitStatus;
			pid_t result;
			do
				result = waitpid(child, &waitStatus, block ? 0 : WNOHANG);
			while (result < 0 && errno == EINTR);
			if (result != child && !(result < 0 && errno == ECHILD))
				return false;
			if (workerExit < 0 && result == child) {
				if (WIFEXITED(waitStatus))
					workerExit = WEXITSTATUS(waitStatus);
				else if (WIFSIGNALED(waitStatus))
					workerExit = 128 + WTERMSIG(waitStatus);
			}
			child = 0;
			killing = false;
			idleDeadlineMs = retireDeadlineMs = 0;
			closeDescriptors();
			if (reapedHook !is null)
				reapedHook();
			return true;
		}

		private void releaseRequest() nothrow @nogc
		{
			source = null;
			cache = null;
			requestSent = sourceSent = replyRead = 0;
			activeId = 0;
		}

		private void terminal(JobStatus status, const(char)* detail,
				bool retire, bool graceful = false) nothrow @nogc
		{
			reason = detail;
			releaseRequest();
			if (retire && child > 0) {
				pendingTerminal = status;
				ulong now;
				if (graceful && monotonicMs(now) && now <= ulong.max - 1_000) {
					// Acknowledged work is already published. Let the child
					// explicitly close native resources and emit final diagnostics.
					closeDescriptors();
					retireDeadlineMs = now + 1_000;
				} else
					stopProcess();
				if (reap()) {
					current = pendingTerminal;
					pendingTerminal = JobStatus.idle;
				}
			} else {
				current = status;
				pendingTerminal = JobStatus.idle;
			}
		}

		/// Called by a lane's timed idle wait. A process never survives the
		/// idle deadline merely because no new diagram was requested.
		void serviceIdle() nothrow @nogc
		{
			if (child <= 0 || current == JobStatus.running)
				return;
			if (reap())
				return;
			ulong now;
			if (killing || !monotonicMs(now)) {
				stopProcess();
			} else if (retireDeadlineMs) {
				if (now >= retireDeadlineMs)
					stopProcess();
			} else if (idleDeadlineMs && now >= idleDeadlineMs) {
				if (now <= ulong.max - 1_000) {
					// EOF at an idle frame boundary is normal shutdown.
					closeDescriptors();
					retireDeadlineMs = now + 1_000;
				} else
					stopProcess();
			}
			if (killing || retireDeadlineMs)
				reap();
		}

		private bool matching(const Policy.Cache requestedCache,
				const ref Policy.Options options, const(char)* gc) nothrow @nogc
		{
			const assets = Policy.assets(options);
			if (strcmp(paths[0].ptr, options.executable) != 0)
				return false;
			foreach (i, asset; assets)
				if (strcmp(paths[1 + i].ptr, asset) != 0)
					return false;
			return strcmp(paths[pathSlots - 1].ptr, requestedCache.directory()) == 0
				&& strcmp(gcOption.ptr, gc) == 0 && activeLimits == requestedCache.limits;
		}

		private bool spawn(const Policy.Cache requestedCache,
				const ref Policy.Options options, const(char)* gc) nothrow @nogc
		{
			const(char)*[pathSlots] arguments;
			arguments[0] = options.executable;
			foreach (i, asset; Policy.assets(options))
				arguments[1 + i] = asset;
			arguments[pathSlots - 1] = requestedCache.directory();
			foreach (i, argument; arguments)
				if (!copyZ(paths[i][], view(argument)))
					return false;
			if (!copyZ(gcOption[], view(gc)))
				return false;

			// This call is only legal on an already lowered worker lane.
			// posix_spawn avoids running D code in a post-fork threaded copy.
			errno = 0;
			const priority = getpriority(PRIO_PROCESS, 0);
			if (priority < 10)
				return false;

			int[2] requests = [-1, -1], replies = [-1, -1];
			scope (exit) {
				foreach (fd; requests)
					if (fd >= 0)
						fdClose(fd);
				foreach (fd; replies)
					if (fd >= 0)
						fdClose(fd);
			}
			if (pipe2(requests, O_CLOEXEC) || pipe2(replies, O_CLOEXEC))
				return false;
			if (!nonblocking(requests[1]) || !nonblocking(replies[0]))
				return false;

			// Choose distinct child-only transfer FDs above every original.
			// Duplication never clobbers another action's source descriptor
			// (including when the original pipes happened to use 3 and 4).
			int highest = 2;
			foreach (fd; requests)
				if (fd > highest)
					highest = fd;
			foreach (fd; replies)
				if (fd > highest)
					highest = fd;
			if (highest > int.max - 2)
				return false;
			const childRead = highest + 1, childWrite = highest + 2;
			char[16] readNumber, writeNumber;
			if (snprintf(readNumber.ptr, readNumber.length, "%d", childRead) <= 0
					|| snprintf(writeNumber.ptr, writeNumber.length, "%d", childWrite) <= 0)
				return false;
			posix_spawn_file_actions_t actions;
			if (posix_spawn_file_actions_init(&actions))
				return false;
			scope (exit)
				posix_spawn_file_actions_destroy(&actions);
			if (posix_spawn_file_actions_adddup2(&actions, requests[0], childRead)
					|| posix_spawn_file_actions_adddup2(&actions, replies[1], childWrite))
				return false;
			// All four source pipe FDs are already close-on-exec. Only the
			// two dup2 targets survive, and stdout/stderr remain diagnostics.
			const(char)*[pathSlots + 8] argv;
			size_t used;
			argv[used++] = paths[0].ptr;
			argv[used++] = gcOption.ptr;
			argv[used++] = jsEngineArgument.ptr;
			argv[used++] = Policy.workerArgument.ptr;
			foreach (i; 1 .. pathSlots)
				argv[used++] = paths[i].ptr;
			argv[used++] = readNumber.ptr;
			argv[used++] = writeNumber.ptr;
			auto limits = requestedCache.limits;
			CacheLimitArguments limitArgs;
			if (limits != CacheLimits.init) {
				if (!limitArgs.format(limits))
					return false;
				argv[used++] = limitArgs.bytes.ptr;
				argv[used++] = limitArgs.entries.ptr;
			}
			pid_t pid;
			if (posix_spawn(&pid, argv[0], &actions, null, argv.ptr, environ) != 0 || pid <= 0)
				return false;
			child = pid;
			activeLimits = limits;
			requestFd = requests[1];
			requests[1] = -1;
			replyFd = replies[0];
			replies[0] = -1;
			killing = false;
			nextId = 0;
			if (startedHook !is null)
				startedHook();
			return true;
		}

		private bool reject(const(char)* detail) nothrow @nogc
		{
			reason = detail;
			current = JobStatus.failed;
			return false;
		}

		/// Start a single request, not a new process if the previous one is
		/// safely reusable. Source is copied before any asynchronous transfer.
		bool start(Policy.Cache requestedCache, const(char)[] input, const ref Policy
				.Options options)
		{
			if (current == JobStatus.running) {
				reason = "Warm worker request already active";
				return false;
			}
			releaseRequest();
			current = pendingTerminal = JobStatus.idle;
			reason = null;
			workerExit = -1;
			deadlineMs = 0;
			launchedRequest = sentRequest = sawReply = hadPriorSession = false;
			payload = 0;
			reply = WarmReply.init;
			serviceIdle();
			if (requestedCache is null || !requestedCache.configured() || !input.length
					|| input.length > maxWarmPayloadBytes || !Policy.validRequest(requestedCache, input)
					|| !absolute(options.executable) || !Policy.validAssets(options)
					|| !options.timeoutMs || options.timeoutMs > 600_000)
				return reject("Invalid warm worker options/cache key");
			ulong now;
			if (!monotonicMs(now) || now > ulong.max - options.timeoutMs)
				return reject("Cannot establish warm worker deadline");
			deadlineMs = now + options.timeoutMs;
			const gc = Policy.gcArgument(input);
			if (child > 0 && (killing || retireDeadlineMs || nextId == uint.max
					|| !matching(requestedCache, options, gc))) {
				stopProcess();
				if (!reap(true))
					return reject("Cannot reap previous warm worker");
			}
			auto snapshot = input.idup;
			hadPriorSession = child > 0;
			if (!hadPriorSession) {
				if (!spawn(requestedCache, options, gc))
					return reject("Cannot spawn low-priority warm worker");
				launchedRequest = true;
			}
			activeId = ++nextId;
			bool preserveCache;
			static if (__traits(hasMember, Policy.Options, "preserveCache"))
				preserveCache = options.preserveCache;
			if (!encodeRequest(WarmRequest(activeId,
					cast(uint) snapshot.length, preserveCache), requestHeader)) {
				stopProcess();
				reap(true);
				return reject("Cannot encode warm worker request");
			}
			source = snapshot;
			cache = requestedCache;
			idleDeadlineMs = 0;
			current = JobStatus.running;
			return true;
		}

		private enum Transfer : ubyte {
			complete,
			pending,
			failed
		}

		private Transfer send(const(void)[] bytes, ref size_t sent) nothrow @nogc
		{
			while (sent < bytes.length) {
				const count = safePipeWrite(requestFd,
						cast(const(ubyte)*) bytes.ptr + sent, bytes.length - sent);
				if (count < 0) {
					if (errno == EINTR)
						continue;
					if (errno == EAGAIN || errno == EWOULDBLOCK)
						return Transfer.pending;
					return Transfer.failed;
				}
				if (!count)
					return Transfer.failed;
				sent += cast(size_t) count;
			}
			return Transfer.complete;
		}

		private Transfer receive() nothrow @nogc
		{
			while (replyRead < replyHeader.length) {
				const count = read(replyFd, replyHeader.ptr + replyRead,
						replyHeader.length - replyRead);
				if (count < 0) {
					if (errno == EINTR)
						continue;
					if (errno == EAGAIN || errno == EWOULDBLOCK)
						return Transfer.pending;
					return Transfer.failed;
				}
				if (!count)
					return Transfer.failed;
				replyRead += cast(size_t) count;
			}
			return Transfer.complete;
		}

		private JobStatus waiting() nothrow @nogc
		{
			ulong now;
			if (!monotonicMs(now))
				terminal(JobStatus.failed, "Cannot check warm worker deadline", true);
			else if (now >= deadlineMs)
				terminal(JobStatus.failed, "Warm worker request timed out", true);
			// The child may have died before producing an ACK. For a completed
			// transmission the caller first attempted to read buffered bytes.
else if (reap())
				terminal(JobStatus.failed, "Warm worker exited before reply", false);
			return current;
		}

		JobStatus poll() nothrow
		{
			if (current != JobStatus.running) {
				serviceIdle();
				return current;
			}
			if (pendingTerminal != JobStatus.idle) {
				if (reap()) {
					current = pendingTerminal;
					pendingTerminal = JobStatus.idle;
				} else if (!killing && retireDeadlineMs) {
					ulong now;
					if (!monotonicMs(now) || now >= retireDeadlineMs)
						stopProcess();
				}
				return current;
			}
			if (child <= 0) {
				terminal(JobStatus.failed, "Warm worker exited before reply", false);
				return current;
			}

			const headerResult = send(cast(const(void)[]) requestHeader[], requestSent);
			if (headerResult == Transfer.failed) {
				terminal(JobStatus.failed, "Cannot send warm worker request header", true);
				return current;
			}
			if (headerResult == Transfer.pending)
				return waiting();
			const sourceResult = send(cast(const(void)[]) source, sourceSent);
			if (sourceResult == Transfer.failed) {
				terminal(JobStatus.failed, "Cannot send warm worker source", true);
				return current;
			}
			if (sourceResult == Transfer.pending)
				return waiting();
			sentRequest = true;

			const received = receive();
			if (received == Transfer.failed) {
				terminal(JobStatus.failed, "Warm worker closed reply pipe", true);
				return current;
			}
			// Never reap the process with a partially empty reply buffer unless
			// reading first found EOF. A final ACK can race child exit.
			if (received == Transfer.pending) {
				ulong now;
				if (!monotonicMs(now))
					terminal(JobStatus.failed, "Cannot check warm worker deadline", true);
				else if (now >= deadlineMs)
					terminal(JobStatus.failed, "Warm worker request timed out", true);
				return current;
			}
			WarmReply decoded;
			if (!decodeReply(replyHeader, decoded) || decoded.id != activeId
					|| (launchedRequest && decoded.libraryReused)) {
				terminal(JobStatus.failed, "Invalid warm worker reply", true);
				return current;
			}
			sawReply = true;
			reply = decoded;
			if (reply.status != WarmStatus.success) {
				terminal(JobStatus.failed, warmStatusMessage(reply.status), true, true);
				return current;
			}
			// ACK is not evidence of a valid drawing. Independently load the
			// atomically published record using exactly the snapshotted source,
			// current cache fingerprint and content validation.
			if (!Policy.verify(cache, source, payload)) {
				terminal(JobStatus.failed, "Warm worker cache record missing or invalid", true);
				return current;
			}
			workerExit = 0;
			ulong now;
			const keep = !reply.retire && monotonicMs(now) && now <= ulong.max - leaseMs;
			if (keep)
				idleDeadlineMs = now + leaseMs;
			terminal(JobStatus.succeeded, null, !keep, true);
			return current;
		}

		void cancel() nothrow
		{
			// A response already available can still complete, as in DiagramJob.
			if (current != JobStatus.running || poll() != JobStatus.running)
				return;
			if (pendingTerminal != JobStatus.idle)
				return;
			terminal(JobStatus.cancelled, "Warm worker request cancelled", true);
		}

		/// Explicit shutdown / lane switching: close endpoints and kill/reap
		/// the child before allowing another resource-owning worker to start.
		void close() nothrow @nogc
		{
			stopProcess();
			if (child > 0)
				reap(true);
			releaseRequest();
			current = pendingTerminal = JobStatus.idle;
			idleDeadlineMs = deadlineMs = retireDeadlineMs = 0;
		}
	}

}
