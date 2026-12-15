// Common local renderer child process. Foreground polling is nonblocking.
module reader.native_diagrams.process;

import reader.native_diagrams.record : maxDiagramSourceBytes;
import reader.native_diagrams.io : pathLimit, absolute, makePath, writeAll;
import core.stdc.errno : errno, EINTR, ECHILD, ESRCH;
import core.sys.posix.stdlib : mkstemp;
import core.sys.posix.unistd : fdClose = close, unlink, fork, execv, _exit, environ;
import core.sys.posix.spawn : posix_spawn;
import core.sys.posix.sys.types : pid_t;
import core.sys.posix.sys.wait : waitpid, WNOHANG, WIFEXITED, WEXITSTATUS, WIFSIGNALED, WTERMSIG;
import core.sys.posix.signal : kill, SIGKILL;
import core.sys.posix.sys.resource : getpriority, setpriority, PRIO_PROCESS;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC;

enum JobStatus : ubyte {
	idle,
	running,
	succeeded,
	failed,
	cancelled
}

private enum StopRequest : ubyte {
	none,
	user,
	deadline,
	clockError
}

private bool monotonic(out ulong ns) @nogc nothrow
{
	timespec t;
	if (clock_gettime(CLOCK_MONOTONIC, &t) != 0 || t.tv_sec < 0 || t.tv_nsec < 0
			|| t.tv_nsec >= 1_000_000_000
			|| cast(ulong) t.tv_sec > (ulong.max - 999_999_999) / 1_000_000_000)
		return false;
	ns = cast(ulong) t.tv_sec * 1_000_000_000 + cast(ulong) t.tv_nsec;
	return true;
}

/// Single active PID owned by the reader. Process success means a successful
/// worker exit; the caller must still validate the corresponding cache entry.
/// No shell is invoked. Worker command line:
/// argv prefix, owned raw source file, then argv suffix
///
/// poll() and cancel() use waitpid(WNOHANG). close()/destruction is a shutdown
/// operation which kills and reaps an active child before unlinking its source.
struct WorkerProcess {
	private pid_t child;
	private char[pathLimit] sourcePath = 0;
	private JobStatus current;
	private StopRequest stop;
	private ulong deadline;
	private int workerExit = -1;
	private const(char)* reason;

	@disable this(this);
	@nogc nothrow ~this()
	{
		close();
	}

@nogc nothrow:

	JobStatus status() const
	{
		return current;
	}

	const(char)* error() const
	{
		return reason is null ? "" : reason;
	}

	int exitCode() const
	{
		return workerExit;
	}

	private bool fail(const(char)* message)
	{
		reason = message;
		current = JobStatus.failed;
		return false;
	}

	private void eraseSource()
	{
		if (sourcePath[0])
			unlink(sourcePath.ptr);
		sourcePath[0] = 0;
	}

	// A validation failure resets an inactive job without changing an
	// already-running PID. Wrappers preserve their own option/key rules.
	bool reject(const(char)* message)
	{
		if (child > 0) {
			reason = "Native diagram worker already running";
			return false;
		}
		eraseSource();
		reason = null;
		current = JobStatus.idle;
		stop = StopRequest.none;
		workerExit = -1;
		return fail(message);
	}

	bool start(const(char)* directory, const(char)[] source,
			const(char)*[] beforeSource, const(char)*[] afterSource, uint timeoutMs)
	{
		if (child > 0) {
			reason = "Native diagram worker already running";
			return false;
		}
		eraseSource();
		reason = null;
		current = JobStatus.idle;
		stop = StopRequest.none;
		workerExit = -1;
		enum maxArguments = 17; // includes explicit backend identity
		if (!absolute(directory) || !source.length || source.length > maxDiagramSourceBytes
				|| !beforeSource.length || beforeSource.length + afterSource.length + 2 > maxArguments
				|| !absolute(beforeSource[0]) || !timeoutMs || timeoutMs > 600_000)
			return fail("Invalid native worker command");
		foreach (arg; beforeSource)
			if (arg is null)
				return fail("Null worker command argument");
		foreach (arg; afterSource)
			if (arg is null)
				return fail("Null worker command argument");
		if (!makePath(sourcePath[], directory, ".native-source-XXXXXX"))
			return fail("Native diagram source path too long");
		auto fd = mkstemp(sourcePath.ptr);
		if (fd < 0) {
			// mkstemp may have constructed a name without creating a file;
			// never unlink an unowned name on failure.
			sourcePath[0] = 0;
			return fail("Cannot create native worker source file");
		}
		const written = writeAll(fd, source);
		const closed = fdClose(fd) == 0;
		if (!written || !closed) {
			eraseSource();
			return fail("Cannot write native worker source");
		}
		ulong now;
		const timeoutNs = cast(ulong) timeoutMs * 1_000_000;
		if (!monotonic(now) || now > ulong.max - timeoutNs) {
			eraseSource();
			return fail("Cannot establish native worker deadline");
		}
		deadline = now + timeoutNs;

		// Build argv before fork. The child does only low-priority setup and
		// direct exec; all strings remain valid in its private address space.
		const(char)*[maxArguments] arguments;
		size_t argc;
		foreach (arg; beforeSource)
			arguments[argc++] = arg;
		arguments[argc++] = sourcePath.ptr;
		foreach (arg; afterSource)
			arguments[argc++] = arg;
		arguments[argc] = null;
		// The threaded scheduler lowers each worker lane's Linux nice
		// value before dispatch. Its child inherits that value and can
		// launch through POSIX spawn without running application or GC code
		// in a post-fork copy of a multithreaded reader. The legacy direct
		// (single-lane) Job API retains the original nice-before-exec path.
		errno = 0;
		const previousPriority = getpriority(PRIO_PROCESS, 0);
		if (previousPriority == -1 && errno != 0) {
			eraseSource();
			return fail("Cannot read native worker priority");
		}
		pid_t pid;
		if (previousPriority >= 10) {
			const error = posix_spawn(&pid, arguments[0], null, null, arguments.ptr, environ);
			if (error != 0 || pid <= 0) {
				eraseSource();
				return fail("Cannot spawn native diagram worker");
			}
		} else {
			pid = fork();
			if (pid < 0) {
				eraseSource();
				return fail("Cannot launch native diagram worker");
			}
			if (!pid) {
				if (setpriority(PRIO_PROCESS, 0, 10) != 0)
					_exit(126);
				execv(arguments[0], cast(char**) arguments.ptr);
				_exit(127);
			}
		}
		child = pid;
		current = JobStatus.running;
		return true;
	}

	private void requestStop(StopRequest request)
	{
		if (child <= 0 || stop != StopRequest.none)
			return;
		stop = request;
		// PID remains owned until waitpid reaps it. SIGKILL makes cancel
		// deterministic even if a renderer cannot poll its JS deadline.
		if (kill(child, SIGKILL) != 0 && errno != ESRCH) {
			reason = "Cannot terminate native diagram worker";
		}
	}

	private JobStatus finish(int waitStatus)
	{
		child = 0;
		eraseSource();
		final switch (stop) {
		case StopRequest.user:
			current = JobStatus.cancelled;
			reason = "Native diagram worker cancelled";
			break;
		case StopRequest.deadline:
			current = JobStatus.failed;
			reason = "Native diagram worker timed out";
			break;
		case StopRequest.clockError:
			current = JobStatus.failed;
			reason = "Cannot check native worker deadline";
			break;
		case StopRequest.none:
			if (WIFEXITED(waitStatus)) {
				workerExit = WEXITSTATUS(waitStatus);
				if (!workerExit) {
					current = JobStatus.succeeded;
					reason = null;
				} else {
					current = JobStatus.failed;
					reason = "Native diagram worker returned an error";
				}
			} else if (WIFSIGNALED(waitStatus)) {
				workerExit = 128 + WTERMSIG(waitStatus);
				current = JobStatus.failed;
				reason = "Native diagram worker terminated by a signal";
			} else {
				current = JobStatus.failed;
				reason = "Unexpected native worker process state";
			}
			break;
		}
		return current;
	}

	JobStatus poll()
	{
		if (child <= 0)
			return current;
		int waitStatus;
		auto result = waitpid(child, &waitStatus, WNOHANG);
		if (result == child)
			return finish(waitStatus);
		if (result < 0) {
			if (errno == EINTR)
				return JobStatus.running;
			if (errno == ECHILD) {
				child = 0;
				eraseSource();
				if (stop == StopRequest.user) {
					current = JobStatus.cancelled;
					return current;
				}
				fail("Native diagram worker could not be reaped");
				return current;
			}
			// An unexpected polling error must not allow a PID to be reused
			// by this job; the owned child is still killed/reaped at close().
			reason = "Cannot poll native diagram worker";
			requestStop(StopRequest.clockError);
			return current;
		}
		if (stop == StopRequest.none) {
			ulong now;
			if (!monotonic(now))
				requestStop(StopRequest.clockError);
			else if (now >= deadline)
				requestStop(StopRequest.deadline);
		}
		return JobStatus.running;
	}

	void cancel()
	{
		if (child <= 0)
			return;
		// First observe a completed worker before issuing a signal.
		if (poll() != JobStatus.running)
			return;
		requestStop(StopRequest.user);
		poll();
	}

	void close()
	{
		if (child > 0) {
			requestStop(StopRequest.user);
			int waitStatus;
			pid_t result;
			do {
				result = waitpid(child, &waitStatus, 0);
			}
			while (result < 0 && errno == EINTR);
			if (result == child)
				finish(waitStatus);
			else
				child = 0;
		}
		eraseSource();
		child = 0;
		current = JobStatus.idle;
		stop = StopRequest.none;
		deadline = 0;
	}
}
