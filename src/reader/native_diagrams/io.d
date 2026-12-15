// Small POSIX byte/path primitives shared by the cache and worker.
module reader.native_diagrams.io;

import core.stdc.errno : errno, EINTR;
import core.stdc.string : strlen;
import core.sys.posix.unistd : read, write;
import std.algorithm.comparison : equal, min;

package enum size_t pathLimit = 4096;

package nothrow @nogc bool absolute(const(char)* path)
{
	return path !is null && *path == '/';
}

package nothrow @nogc const(char)[] view(const(char)* text)
{
	return text is null ? null : text[0 .. strlen(text)];
}

package nothrow @nogc bool copyZ(char[] output, const(char)[] text)
{
	if (text.length >= output.length)
		return false;
	foreach (i, ch; text) {
		if (ch == 0)
			return false;
		output[i] = ch;
	}
	output[text.length] = 0;
	return true;
}

package nothrow @nogc bool makePath(char[] output, const(char)* directory, const(char)[] name)
{
	auto base = view(directory);
	if (!base.length || base.length + name.length + 2 > output.length)
		return false;
	size_t n;
	foreach (ch; base)
		output[n++] = ch;
	if (base[$ - 1] != '/')
		output[n++] = '/';
	foreach (ch; name)
		output[n++] = ch;
	output[n] = 0;
	return true;
}

// Complete reads are distinct from a truncated cache and actual I/O errors.
package enum ReadStatus : ubyte {
	complete,
	truncated,
	ioError
}

package nothrow @nogc ReadStatus readAll(int fd, char[] output)
{
	while (output.length) {
		const count = read(fd, output.ptr, output.length);
		if (count < 0) {
			if (errno == EINTR)
				continue;
			return ReadStatus.ioError;
		}
		if (!count)
			return ReadStatus.truncated;
		output = output[cast(size_t) count .. $];
	}
	return ReadStatus.complete;
}

package nothrow @nogc bool writeAll(int fd, const(char)[] data)
{
	while (data.length) {
		const count = write(fd, data.ptr, data.length);
		if (count < 0) {
			if (errno == EINTR)
				continue;
			return false;
		}
		if (!count)
			return false;
		data = data[cast(size_t) count .. $];
	}
	return true;
}

package nothrow @nogc ReadStatus compareFile(int fd, const(char)[] expected, out bool same)
{
	same = true;
	char[8192] data;
	while (expected.length) {
		auto n = min(data.length, expected.length);
		const status = readAll(fd, data[0 .. n]);
		if (status != ReadStatus.complete)
			return status;
		if (!equal(cast(const(ubyte)[]) data[0 .. n], cast(const(ubyte)[]) expected[0 .. n]))
			same = false;
		expected = expected[n .. $];
	}
	return ReadStatus.complete;
}
