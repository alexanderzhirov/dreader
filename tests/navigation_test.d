module navigation_test;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;

import reader.navigation;
import core.stdc.stdio : printf, fopen, fclose, fseek, fputc, SEEK_SET;
import core.stdc.stdlib : exit;
import core.stdc.string : strcmp;
import core.sys.posix.stdlib : mkdtemp;
import core.sys.posix.unistd : unlink, rmdir, symlink;

private void check(bool condition, const(char)* name) nothrow @nogc
{
	if (!condition) {
		printf("FAIL %s\n", name);
		exit(1);
	}
}

private bool same(Position left, Position right) pure nothrow @nogc @safe
{
	return left.section == right.section && left.offset == right.offset;
}

private int applicationMain() nothrow @nogc
{
	// Bounded positions and overlap-aware pagination.
	check(same(Position.init, Position(0, 0.0)), "default");
	check(!validPosition(Position(0, 0.0), 0), "empty doc invalid");
	check(!validPosition(Position(0, double.nan), 1), "reject NaN");
	check(!validPosition(Position(0, double.infinity), 1), "reject infinity");
	check(!validPosition(Position(0, -0.1), 1), "reject negative");
	check(!validPosition(Position(4, 0), 4), "reject section range");
	check(same(clampPosition(Position(2, 999.0), 3, 123.0), Position(2, 123.0)), "clamp offset");
	check(same(clampPosition(Position(2, double.nan), 3, 123.0), Position(2, 0.0)), "clamp NaN");
	check(same(clampPosition(Position(9, 999.0), 3, 123.0), Position(2, 0.0)), "clamp section");
	check(same(stepSection(Position(0, 777.0), 3, +1), Position(1, 0.0)), "next section");
	check(same(stepSection(Position(2, 123.0), 3, +1), Position(2, 123.0)),
			"last section unchanged");
	check(same(stepSection(Position(2, 123.0), 3, -1), Position(1, 0.0)), "previous section");
	check(same(stepSection(Position(2, 123.0), 0, -1), Position.init), "no sections");

	auto page = pageStep(Position(0, 0), 3, 1000.0, 300.0, +1);
	check(page.changed && !page.toEnd && same(page.target, Position(0, 270.0)),
			"page forward with overlap");
	page = pageStep(Position(0, 890.0), 3, 1000.0, 300.0, +1);
	check(page.changed && !page.toEnd && same(page.target, Position(0, 1000.0)), "page to bottom");
	page = pageStep(Position(0, 1000.0), 3, 1000.0, 300.0, +1);
	check(page.changed && !page.toEnd && same(page.target, Position(1, 0.0)), "page across section");
	page = pageStep(Position(1, 0), 3, 1000.0, 300.0, -1);
	check(page.changed && page.toEnd && same(page.target, Position(0, 0.0)),
			"page backward across section");
	page = pageStep(Position(1, 10), 3, 1000.0, 300.0, -1);
	check(page.changed && !page.toEnd && same(page.target, Position(1, 0.0)), "page to top");
	page = pageStep(Position(0, 0), 3, 1000.0, 300.0, -1);
	check(!page.changed && !page.toEnd && same(page.target, Position(0, 0.0)), "beginning of doc");
	page = pageStep(Position(2, 1000), 3, 1000.0, 300.0, +1);
	check(!page.changed && !page.toEnd && same(page.target, Position(2, 1000.0)), "end of doc");
	page = pageStep(Position(1, 0), 3, 0.0, 300.0, +1);
	check(page.changed && same(page.target, Position(2, 0.0)), "short section");
	page = pageStep(Position(1, 0), 3, 10.0, double.nan, +1);
	check(!page.changed, "bad viewport");

	// Cache key includes document path and content, deterministic and bounded.
	char[64] directory;
	foreach (i, c; "/tmp/pb740-reader-nav.XXXXXX\0")
		directory[i] = c;
	check(mkdtemp(directory.ptr) !is null, "mkdtemp");
	scope (exit)
		rmdir(directory.ptr);
	char[4096] file, other, changed;
	enum ulong hash = 0x123456789ABCDEF0UL;
	check(makePositionPath(directory.ptr, "/books/руководство.md",
			hash, file[]), "make state path");
	scope (exit)
		unlink(file.ptr);
	check(makePositionPath(directory.ptr, "/books/second.md", hash, other[]), "second path");
	scope (exit)
		unlink(other.ptr);
	check(makePositionPath(directory.ptr, "/books/руководство.md",
			hash + 1, changed[]), "changed content path");
	check(strcmp(file.ptr, other.ptr) != 0 && strcmp(file.ptr, changed.ptr) != 0,
			"state keys distinct");
	check(makePositionPath(directory.ptr, "/books/руководство.md", hash,
			changed[]) && strcmp(file.ptr, changed.ptr) == 0, "deterministic state key");
	check(!makePositionPath("relative", "/book.md", hash, changed[]), "reject relative dir");
	check(!makePositionPath(directory.ptr, "relative.md", hash, changed[]),
			"reject relative document");
	check(!makePositionPath(directory.ptr, "/book.md", hash, changed[0 .. 1]),
			"reject undersized buffer");

	Position position = Position(2, 1234.125), loaded = Position(7, 7.0);
	check(loadPosition(file.ptr, hash, 4, loaded) == PositionLoadResult.missing
			&& same(loaded, Position(7, 7.0)), "no previous state");
	check(savePosition(file.ptr, hash, 4, position), "save");
	check(loadPosition(file.ptr, hash, 4, loaded) == PositionLoadResult.ok
			&& same(loaded, position), "exact round trip");
	check(loadPosition(file.ptr, hash + 1, 4, loaded) == PositionLoadResult.stale
			&& same(loaded, position), "stale document rejected");
	check(loadPosition(file.ptr, hash, 2, loaded) == PositionLoadResult.invalid,
			"changed number of sections");
	check(!savePosition(file.ptr, hash, 4, Position(4, 0)), "invalid save rejected");
	check(loadPosition(file.ptr, hash, 4, loaded) == PositionLoadResult.ok
			&& same(loaded, position), "old state retained");

	// Replace, checksum failure, truncation, overlong data, symlinks.
	position = Position(1, 0.125);
	check(savePosition(file.ptr, hash, 4, position), "atomic replace");
	check(loadPosition(file.ptr, hash, 4, loaded) == PositionLoadResult.ok
			&& same(loaded, position), "replacement read");
	auto stream = fopen(file.ptr, "r+b");
	check(stream !is null, "open for corruption");
	check(fseek(stream, 10, SEEK_SET) == 0 && fputc('0', stream) >= 0
			&& fclose(stream) == 0, "corrupt checksum");
	check(loadPosition(file.ptr, hash, 4, loaded) == PositionLoadResult.invalid,
			"checksum rejection");
	check(savePosition(file.ptr, hash, 4, position), "restore");
	stream = fopen(file.ptr, "ab");
	check(stream !is null && fputc('x', stream) >= 0 && fclose(stream) == 0, "add trailing byte");
	check(loadPosition(file.ptr, hash, 4, loaded) == PositionLoadResult.invalid,
			"overlong record rejected");
	stream = fopen(file.ptr, "wb");
	check(stream !is null && fputc('x', stream) >= 0 && fclose(stream) == 0, "truncate file");
	check(loadPosition(file.ptr, hash, 4, loaded) == PositionLoadResult.invalid,
			"truncated record rejected");
	check(savePosition(file.ptr, hash, 4, position), "restore again");
	check(symlink(file.ptr, other.ptr) == 0, "create test symlink");
	check(loadPosition(other.ptr, hash, 4, loaded) == PositionLoadResult.invalid,
			"symlink rejected");

	printf("PASS navigation + atomic position persistence\n");
	return 0;
}
