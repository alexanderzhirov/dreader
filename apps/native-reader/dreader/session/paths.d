/// GC-owned document/bookmark paths; queue owns its independent worker paths.
module dreader.session.paths;

import reader.navigation : makePositionPath;
import core.exception : OutOfMemoryError;
import core.stdc.string : strlen;
import core.sys.posix.stdlib : realpath;

enum size_t sessionPathLimit = 4096;

final class SessionPaths {
	private string documentPath, bookPath, positionPath;
nothrow:
	@property const(char)* document() const @nogc
	{
		return documentPath.length ? documentPath.ptr : null;
	}

	@property const(char)* bookRoot() const @nogc
	{
		return bookPath.length ? bookPath.ptr : null;
	}

	@property const(char)* bookmark() const @nogc
	{
		return positionPath.length ? positionPath.ptr : null;
	}

	void clear() @nogc
	{
		documentPath = bookPath = positionPath = null;
	}

	bool canonicalDocument(const(char)* input)
	{
		documentPath = bookPath = null;
		char[sessionPathLimit] buffer;
		if (input is null || input[0] != '/' || realpath(input, buffer.ptr) is null)
			return false;
		const length = strlen(buffer.ptr);
		if (length < 2 || length >= buffer.length)
			return false;
		size_t slash = length;
		while (slash && buffer[slash - 1] != '/')
			--slash;
		if (!slash)
			return false;
		const n = slash == 1 ? 1 : slash - 1;
		try {
			documentPath = buffer[0 .. length].idup ~ "\0";
			bookPath = buffer[0 .. n].idup ~ "\0";
			return true;
		} catch (OutOfMemoryError) {
			documentPath = bookPath = null;
			return false;
		}
	}

	bool configureBookmark(const(char)* stateDirectory, ulong contentHash)
	{
		positionPath = null;
		if (stateDirectory is null)
			return true;
		char[sessionPathLimit] buffer;
		if (!makePositionPath(stateDirectory, document, contentHash, buffer[]))
			return false;
		try {
			positionPath = buffer[0 .. strlen(buffer.ptr)].idup ~ "\0";
			return true;
		} catch (OutOfMemoryError) {
			return false;
		}
	}

}
