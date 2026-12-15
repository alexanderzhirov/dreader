/// Saves the current UI frame as a grayscale PNG in the user-visible
/// `screens` folder of the document storage (PocketBook keeps its own
/// screenshots there too). Never overwrites an existing file.
module ui.screenshot;

import pbengine.surface : GraySurface;
import std.datetime.systime : SysTime, Clock;
import std.file : exists, isDir, mkdirRecurse;
import std.format : format;
import std.path : buildPath;
import std.string : toStringz;

/// The folder for screenshots under the document root (`/mnt` means the
/// internal storage plus a card: use the internal one).
string screenshotDirectory(string documents)
{
	return buildPath(documents == "/mnt" ? "/mnt/ext1" : documents, "screens");
}

/// Writes `frame` as `dreader-YYYYMMDD-HHMMSS[-N].png`. Returns the path,
/// or null when the folder or the file cannot be written.
string saveScreenshot(const(GraySurface)* frame, string directory, SysTime now = Clock.currTime)
{
	if (frame is null || !frame.valid)
		return null;
	try {
		mkdirRecurse(directory);
		if (!directory.isDir)
			return null;
		const stem = format("dreader-%04d%02d%02d-%02d%02d%02d", now.year,
				cast(int) now.month, now.day, now.hour, now.minute, now.second);
		foreach (n; 1 .. 100) {
			const path = buildPath(directory, n == 1 ? stem ~ ".png" : format("%s-%d.png", stem, n));
			if (path.exists)
				continue;
			return frame.writePng(path.toStringz) ? path : null;
		}
	} catch (Exception) {
	}
	return null;
}

unittest {
	import std.file : tempDir, rmdirRecurse, getSize;
	import std.datetime.date : DateTime;
	import std.conv : to;
	import core.thread : getpid;

	assert(screenshotDirectory("/mnt") == "/mnt/ext1/screens");
	assert(screenshotDirectory("/mnt/ext1") == "/mnt/ext1/screens");
	const dir = buildPath(tempDir, "dreader-screenshot-" ~ getpid.to!string);
	scope (exit)
		if (dir.exists)
			rmdirRecurse(dir);
	GraySurface s;
	assert(s.create(8, 6));
	s.clear(200);
	const at = SysTime(DateTime(2026, 12, 10, 15, 4, 5));
	const first = saveScreenshot(&s, dir, at), second = saveScreenshot(&s, dir, at);
	assert(first == buildPath(dir, "dreader-20261210-150405.png") && getSize(first) > 0);
	assert(second == buildPath(dir, "dreader-20261210-150405-2.png"));
	assert(saveScreenshot(null, dir, at) is null);
}
