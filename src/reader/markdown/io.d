/// Bounded local-file loading and document handoff; no renderer dependency.
module reader.markdown.io;

import reader.markdown.model : Document, maxMarkdownBytes;
import reader.markdown.parser : parseMarkdown;
import reader.markdown.diagnostics : resetMarkdownError, error;
import core.stdc.stdio : fclose, fread, fseek, ftell, fgetc, ferror, EOF, SEEK_SET, SEEK_END;
import core.exception : OutOfMemoryError;
import core.sys.posix.stdio : fdopen;
import core.sys.posix.fcntl : open, O_RDONLY, O_NONBLOCK;
import core.sys.posix.unistd : close;
import core.sys.posix.sys.stat : stat_t, fstat, S_ISREG;

nothrow:

/// Load a local, absolute, seekable path. The previous document is unchanged
/// if opening, validation, allocation or parsing fails.
bool loadMarkdown(const(char)* absolutePath, ref Document doc)
{
	resetMarkdownError();
	if (absolutePath is null || absolutePath[0] != '/')
		return error("Markdown path must be absolute");
	const fd = open(absolutePath, O_RDONLY | O_NONBLOCK);
	if (fd < 0)
		return error("Cannot open Markdown file");
	stat_t metadata;
	if (fstat(fd, &metadata) != 0 || !S_ISREG(metadata.st_mode)) {
		close(fd);
		return error("Markdown input must be a regular local file");
	}
	auto file = fdopen(fd, "rb");
	if (file is null) {
		close(fd);
		return error("Cannot open Markdown stream");
	}
	scope (exit)
		fclose(file);
	if (fseek(file, 0, SEEK_END) != 0)
		return error("Markdown input must be a seekable file");
	const length = ftell(file);
	if (length < 0 || cast(ulong) length > maxMarkdownBytes)
		return error("Markdown file exceeds 8 MiB limit or cannot be measured");
	if (fseek(file, 0, SEEK_SET) != 0)
		return error("Cannot rewind Markdown file");
	const n = cast(size_t) length;
	char[] bytes;
	try
		bytes = new char[n + 1];
	catch (OutOfMemoryError) {
		return error("Out of memory reading Markdown");
	}
	if (fread(bytes.ptr, 1, n, file) != n || fgetc(file) != EOF || ferror(file))
		return error("Markdown read failed or file changed while reading");
	bytes[n] = 0;
	return parseMarkdown(bytes[0 .. n], doc);
}
