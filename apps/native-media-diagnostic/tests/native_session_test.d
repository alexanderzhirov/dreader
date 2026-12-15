// Actual Markdown -> native session, navigation/search/bookmark and optional
// real background Mermaid worker. No JS linked into this test foreground.
module native_session_test;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;

import dreader.session;
import prerender_checks : checkPrerender;
import dreader.session.headings : HeadingLookup;
import reader.markdown.model : Document, Heading;
import reader.navigation : Position, PositionLoadResult, maxPositionOffset;
import reader.native_diagrams : WorkerOptions;
import reader.native_media : MediaWorkerOptions;
import dreader.media.controller : QueueKind;
import pbengine.dom : byteEqual;
import core.stdc.stdio : FILE, fopen, fclose, fputs, printf, snprintf;
import core.stdc.string : strlen, strcmp, memcpy;
import core.sys.posix.stdlib : mkdtemp;
import core.sys.posix.sys.stat : mkdir;
import core.sys.posix.unistd : unlink, rmdir;
import core.sys.posix.dirent : opendir, readdir, closedir;
import core.sys.posix.time : timespec, nanosleep, clock_gettime, CLOCK_MONOTONIC;

private bool joinPath(const(char)* root, const(char)* name, char[] out_)
{
	const n = snprintf(out_.ptr, out_.length, "%s/%s", root, name);
	return n > 0 && cast(size_t) n < out_.length;
}

private void cleanup(const(char)* directory)
{
	auto d = opendir(directory);
	if (d !is null) {
		while (auto e = readdir(d)) {
			auto name = e.d_name.ptr;
			if (!strcmp(name, ".") || !strcmp(name, ".."))
				continue;
			char[4096] path;
			if (joinPath(directory, name, path[]))
				unlink(path.ptr);
		}
		closedir(d);
	}
	rmdir(directory);
}

private bool writeFixture(const(char)* path)
{
	auto f = fopen(path, "wb");
	if (f is null)
		return false;
	const begin = "# Начало\n\nShort start.\n\n## Глава ЁЖ\n\n";
	bool ok = fputs(begin.ptr, f) >= 0;
	foreach (i; 0 .. 30)
		ok = ok && fputs("Повторяем строку документа с обычным текстом.\n\n",
				f) >= 0;
	const end = "### Подраздел\n\nФраза **ЧЕРЕЗ** *спаны* и Alpha BETA.\n\n"
		~ "Заключительный абзац.\n\n## Схемы\n\n"
		~ "```mermaid\nflowchart TD\n A[HIDDEN_TOKEN] --> B[Готово]\n```\n\n"
		~ "```text\nSEARCH_CODE\n```\n";
	ok = ok && fputs(end.ptr, f) >= 0;
	return fclose(f) == 0 && ok;
}
/// The diagram is one section ahead of the reading position.
private bool writeUpcomingFixture(const(char)* path)
{
	auto f = fopen(path, "wb");
	if (f is null)
		return false;
	const text = "# Начало\n\nКороткий текст.\n\n## Перед схемой\n\nТекст перед схемой.\n\n" ~ "## Схема\n\n```mermaid\nflowchart LR\n P[UPCOMING_TOKEN] --> Q[Готово]\n```\n";
	const ok = fputs(text.ptr, f) >= 0;
	return fclose(f) == 0 && ok;
}
/// Three visible code blocks in explicit languages, all uncached.
private bool writeCodeFixture(const(char)* path)
{
	auto f = fopen(path, "wb");
	if (f is null)
		return false;
	const text = "# Начало\n\nТекст.\n\n## Код\n\n```bash\necho WARM_ONE\n```\n\n"
		~ "```d\nvoid main() { int warmTwo = 2; }\n```\n\n"
		~ "```json\n{\"warm\": [3, true]}\n```\n";
	const ok = fputs(text.ptr, f) >= 0;
	return fclose(f) == 0 && ok;
}

private bool require(bool condition, const(char)* message, NativeReaderSession session)
{
	if (!condition)
		printf("FAIL SESSION %s code=%u detail=%s section=%zu offset=%.0f height=%u max=%u\n",
				message, cast(uint) session.errorCode,
				session.error, session.position.section, session.position.offset,
				session.contentHeight, session.maxScroll);
	return condition;
}

private bool same(Position a, Position b)
{
	return a.section == b.section && a.offset == b.offset;
}

private bool percentFragment(const(char)* id, char[] buffer, out size_t length)
{
	enum hex = "0123456789ABCDEF";
	auto text = id[0 .. strlen(id)];
	if (text.length > (buffer.length - 1) / 3)
		return false;
	buffer[length++] = '#';
	foreach (c; text) {
		const b = cast(ubyte) c;
		buffer[length++] = '%';
		buffer[length++] = hex[b >> 4];
		buffer[length++] = hex[b & 15];
	}
	return true;
}

private void sleepMs(uint ms)
{
	timespec t;
	t.tv_sec = ms / 1000;
	t.tv_nsec = (ms % 1000) * 1_000_000;
	nanosleep(&t, null);
}

private ulong nowMs()
{
	timespec t;
	if (clock_gettime(CLOCK_MONOTONIC, &t) != 0)
		return 0;
	return cast(ulong) t.tv_sec * 1000 + t.tv_nsec / 1_000_000;
}

private bool checkHeadingLookup()
{
	// Actual parser suffixes duplicate slugs; a synthetic duplicate verifies
	// that the index nevertheless returns the first occurrence like BetterC.
	Heading[3] headings;
	headings[0].idText = "повтор";
	headings[1].idText = "другой";
	headings[2].idText = "повтор";
	auto model = new Document;
	model.headings = headings[].dup;
	auto lookup = new HeadingLookup;
	if (!lookup.rebuild(model) || !lookup.indexed)
		return false;
	size_t index;
	if (!lookup.find(model, "повтор", index) || index != 0
			|| !lookup.find(model, "другой", index) || index != 1
			|| lookup.find(model, "нет", index))
		return false;
	lookup.clear();
	headings[1].idText = "новый";
	model.headings = headings[1 .. $].dup;
	if (lookup.indexed || lookup.find(model, "другой", index)
			|| !lookup.find(model, "повтор", index) || index != 1)
		return false;
	if (!lookup.rebuild(model) || !lookup.indexed)
		return false;
	return lookup.find(model, "новый", index) && index == 0
		&& !lookup.find(model, "другой", index);
}

private bool writeRepeatedHeadingFixture(const(char)* path)
{
	auto f = fopen(path, "wb");
	if (f is null)
		return false;
	const ok = fputs(
			"# Повтор\n\nПервый.\n\n## Повтор\n\nВторой.\n\n## Повтор\n\nТретий.\n", f) >= 0;
	return fclose(f) == 0 && ok;
}

private int applicationMain(int argc, char** argv)
{
	if (argc != 4 && argc != 9) {
		printf("usage: native_session_test REGULAR.ttf MONO.ttf OUTPUT.png [MERMAID_WORKER MERMAID_PACK MEDIA_WORKER MEDIA_PACK MATH_FONTS]\n");
		return 2;
	}
	if (!checkHeadingLookup()) {
		printf("FAIL SESSION heading index first match/rebuild\n");
		return 1;
	}
	char[64] directory = 0;
	enum name = "/tmp/pb740-native-session-XXXXXX";
	foreach (i, c; name)
		directory[i] = c;
	if (mkdtemp(directory.ptr) is null)
		return 1;
	char[4096] cachePath, statePath, bookPath;
	if (!joinPath(directory.ptr, "cache", cachePath[])
			|| !joinPath(directory.ptr, "state", statePath[])
			|| !joinPath(directory.ptr, "test.md", bookPath[]))
		return 1;
	scope (exit) {
		cleanup(cachePath.ptr);
		cleanup(statePath.ptr);
		unlink(bookPath.ptr);
		rmdir(directory.ptr);
	}
	if (mkdir(cachePath.ptr, 0x1c0) != 0 || mkdir(statePath.ptr, 0x1c0) != 0
			|| !writeFixture(bookPath.ptr))
		return 1;

	NativeSessionOptions opts;
	opts.regularFontPath = argv[1];
	opts.monoFontPath = argv[2];
	opts.cacheDirectory = cachePath.ptr;
	opts.stateDirectory = statePath.ptr;
	opts.width = 480;
	opts.height = 300;
	opts.margin = 20;
	opts.fontSize = 20;
	opts.localImages = false;
	auto session = new NativeReaderSession;
	scope (exit)
		session.close();
	if (!require(session.open(bookPath.ptr, opts) && session.isOpen
			&& session.model.sectionCount == 3 && session.model.headingCount == 4
			&& session.position.section == 0 && session.position.offset == 0 && session.surface.valid
			&& session.lastBookmarkLoad == PositionLoadResult.missing,
			"open actual Markdown", session))
		return 1;
	auto initialModel = session.model;
	auto initialTree = session.currentTree;
	const initialNodes = initialTree.nodeCount;
	foreach (i; 0 .. 10) {
		if (session.position.section != 0)
			break;
		if (!session.page(1))
			return 1;
	}
	if (!require(session.position.section == 1 && session.gotoSection(1, 0)
			&& session.maxScroll > 600 && session.scrollBy(120) && session.position.offset == 120,
			"page across sections and local scroll", session))
		return 1;
	import core.memory : GC;

	GC.collect();
	if (!require(session.model is initialModel
			&& session.currentTree !is initialTree && initialTree.nodeCount == initialNodes
			&& initialTree.root != 0,
			"retained GC DOM snapshot survives section replacement", session))
		return 1;
	const prior = session.position;
	if (!require(session.page(1) && session.position.section == 1
			&& session.position.offset > prior.offset && session.scrollTo(maxPositionOffset)
			&& session.position.offset == session.maxScroll,
			"page overlap and clamp section end", session))
		return 1;
	const endOfSection = session.position;
	if (!require(session.page(1) && session.position.section == 2
			&& session.position.offset == 0 && session.page(-1) && same(session.position,
			endOfSection), "next and previous section end planning", session))
		return 1;

	if (!require(session.gotoHeading(2) && session.position.section == 1
			&& session.position.offset > 500 && session.metrics.targetAnchorFound,
			"nested heading exact anchor", session))
		return 1;
	char[4096] fragment;
	size_t fragBytes;
	if (!percentFragment(session.model.headings[1].id, fragment[], fragBytes))
		return 1;
	if (!require(session.gotoFragment(fragment[0 .. fragBytes])
			&& session.position.section == 1 && session.position.offset < 100,
			"percent-encoded UTF-8 heading fragment", session))
		return 1;

	auto results = new SearchResults;
	if (!require(session.search("фРАЗа через СПАНЫ", results)
			&& results.count == 1 && results.hits[0].section == 1
			&& results.hits[0].node != results.hits[0].endNode,
			"Cyrillic case folding and phrase across spans", session))
		return 1;
	const hit = results.hits[0];
	if (!require(session.gotoSection(0) && session.jump(hit)
			&& session.position.section == 1 && session.position.offset > 500
			&& session.metrics.targetAnchorFound,
			"search result jump via stable text byte", session))
		return 1;
	const beforeBad = session.position;
	SearchHit stale = hit;
	stale.contentHash += 1;
	if (!require(!session.jump(stale) && same(session.position, beforeBad)
			&& session.isOpen, "stale document result rejected", session))
		return 1;
	SearchHit malformed = hit;
	malformed.node = uint.max;
	if (!require(!session.jump(malformed) && same(session.position, beforeBad)
			&& session.surface.valid, "bad anchor preserves published frame", session))
		return 1;
	if (!require(session.search("alpha beta", results) && results.count == 1
			&& session.search("ёж", results) && results.count == 1
			&& session.search("hidden_token", results) && results.count == 0
			&& session.search("search_code", results) && results.count == 1 && results.hits[0].section == 2,
			"Latin/Cyrillic search, exclude diagram source, include code", session))
		return 1;
	if (!require(session.search("повторяем", results, 1)
			&& results.count == 1 && results.truncated && !session.search("   ",
			results) && results.error == SearchError.invalidQuery && !session.search("x", results, 0)
			&& results.error == SearchError.limit,
			"bounded search and explicit invalid queries", session))
		return 1;

	if (!require(session.gotoSection(1, 160) && session.saveBookmark(),
			"save atomic reading bookmark", session))
		return 1;
	const saved = session.position;
	session.close();
	if (!require(session.open(bookPath.ptr, opts) && same(session.position,
			saved) && session.lastBookmarkLoad == PositionLoadResult.ok && session.gotoSection(0)
			&& session.loadBookmark() == PositionLoadResult.ok && same(session.position,
			saved) && session.tick() == NativeSessionTick.idle && session.capture(argv[3]),
			"restore bookmark and capture native viewport", session))
		return 1;

	if (argc == 9) {
		session.close();
		opts.background = true;
		opts.restoreBookmark = false;
		opts.queue.prerenderMermaid = false; // this first test isolates visible-only navigation
		opts.queue.mermaid = WorkerOptions(argv[4], argv[5], argv[2], 120_000);
		opts.queue.localMedia = MediaWorkerOptions(argv[6], argv[7], argv[1],
				argv[2], argv[8], 120_000);
		if (!require(session.open(bookPath.ptr, opts) && session.gotoSection(2,
				0) && session.busy && session.queueStats.started == 1,
				"schedule visible real Mermaid worker", session))
			return 1;
		if (!require(session.gotoSection(1, 160) && session.position.section == 1,
				"navigate while old worker is active", session))
			return 1;
		const reading = session.position;
		bool repainted = false;
		const start = nowMs();
		while (nowMs() - start < 120_000 && session.busy) {
			const before = nowMs();
			const event = session.tick();
			if (event == NativeSessionTick.error || event == NativeSessionTick.jobFailed)
				return require(false, "background worker completion", session) ? 0 : 1;
			if (event == NativeSessionTick.running && nowMs() - before > 200)
				return require(false, "nonblocking worker tick", session) ? 0 : 1;
			if (event == NativeSessionTick.repainted)
				repainted = true;
			sleepMs(10);
		}
		if (!require(repainted && session.queueStats.ready == 1
				&& same(session.position, reading) && session.gotoSection(2, 0) && session.mermaidStats.hits == 1,
				"old section worker publication, current anchor intact, cached hit", session))
			return 1;

		// Prerender: reading the section before an uncached diagram renders
		// it on the idle warm lane, so it is cached before it is visible.
		session.close();
		opts.queue.prerenderMermaid = true;
		if (!writeUpcomingFixture(bookPath.ptr) || !require(session.open(bookPath.ptr,
				opts) && session.queueStats.prerendered == 0 && session.busy
				&& session.tick() == NativeSessionTick.running && session.queueStats.prerendered == 1
				&& session.gotoSection(1, 0) && session.queueStats.prerendered == 1
				&& session.busy, "prerender future section from document start", session))
			return 1;
		const render = nowMs();
		while (nowMs() - render < 120_000 && session.busy) {
			const event = session.tick();
			if (event == NativeSessionTick.error || event == NativeSessionTick.jobFailed)
				return require(false, "prerender completion", session) ? 0 : 1;
			sleepMs(10);
		}
		const q = session.queueStats;
		if (!require(q.ready == 1 && q.prerenderReady == 1 && q.started == 1
				&& q.failed == 0 && session.position.section == 1,
				"diagram cached ahead of need", session))
			return 1;
		if (!require(session.gotoSection(2, 0) && session.mermaidStats.hits == 1
				&& !session.busy && session.queueStats.started == 1,
				"visible diagram served from the prerendered cache", session))
			return 1;
		printf("SESSION_PRERENDER PASS prerendered=%zu ready=%zu render_ms=%llu\n",
				q.prerendered, q.prerenderReady, cast(ulong)(nowMs() - render));

		// Code blocks: the first loads highlight.js once in the warm child
		// on the last lane; every further block reuses the loaded library.
		session.close();
		if (!writeCodeFixture(bookPath.ptr) || !require(session.open(bookPath.ptr,
				opts) && session.gotoSection(1, 0) && session.busy,
				"schedule visible code blocks", session))
			return 1;
		const code = nowMs();
		while (nowMs() - code < 120_000 && session.busy) {
			const event = session.tick();
			if (event == NativeSessionTick.error || event == NativeSessionTick.jobFailed)
				return require(false, "code block highlight completion", session) ? 0 : 1;
			sleepMs(10);
		}
		const h = session.queueStats;
		if (!require(h.ready == 3 && h.failed == 0
				&& h.byKind[QueueKind.highlight] == 3 && h.warmReused == 2 && h.processesStarted == 1
				&& session.mediaStats.highlightHits == 3,
				"code blocks share one warm highlight.js child", session))
			return 1;
		printf("SESSION_WARM_HIGHLIGHT PASS ready=%zu warm_reused=%zu processes=%zu highlight_ms=%llu\n",
				h.ready, h.warmReused, h.processesStarted, cast(ulong)(nowMs() - code));
		session.close();
		if (!checkPrerender(bookPath.ptr, cachePath.ptr, opts))
			return 1;
	}
	session.close();
	opts.background = false;
	opts.restoreBookmark = false;
	if (!writeRepeatedHeadingFixture(bookPath.ptr) || !require(session.open(bookPath.ptr,
			opts) && session.model.headingCount == 3 && session.gotoFragment("#повтор")
			&& session.position.section == 0 && session.gotoFragment("#повтор-1")
			&& session.position.section == 1 && session.gotoFragment("#повтор-2")
			&& session.position.section == 2 && session.gotoFragment("#повтор")
			&& session.position.section == 0 && !session.gotoFragment("#начало"),
			"repeated heading slugs and index reset after reopening another document", session))
		return 1;
	session.close();
	printf("PASS native reading session navigation, Unicode search, fragments, bookmarks, viewport%s\n",
			argc == 9 ? ", actual background worker".ptr : "".ptr);
	return 0;
}
