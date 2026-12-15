/// Line-oriented diagnostic records of the foreground (`KEY field=value`)
/// for the device log and host tests. Formats are checked at compile time
/// by std.format; like C stdio, a failed write never throws.
module ui.log;

import std.stdio : File, stdout, stderr;

/// Writes one formatted line to standard output.
void logLine(string format, Args...)(Args args) nothrow
{
	emit!format(stdout, args);
}

/// Writes one formatted line to standard error.
void errorLine(string format, Args...)(Args args) nothrow
{
	emit!format(stderr, args);
}

/// Flushes both standard streams (before exit or a long blocking call).
void flushLogs() nothrow
{
	try {
		stdout.flush();
		stderr.flush();
	} catch (Exception) {
	}
}

private void emit(string format, Args...)(ref File target, Args args) nothrow
{
	try
		target.writefln!format(args);
	catch (Exception) {
	}
}

unittest {
	import std.format : format;

	// The same compile-time checked format renders exactly like the former
	// printf records, including enums passed as their numeric value.
	enum Page : ubyte {
		library,
		reading
	}

	assert(format!"UI_COMMAND page=%s action=%s index=%s"(cast(uint) Page.reading,
			3u, size_t(7)) == "UI_COMMAND page=1 action=3 index=7");
	assert(format!"delta_px=%.1f size=%sx%s"(-42.26, 1404u,
			1872u) == "delta_px=-42.3 size=1404x1872");
}
