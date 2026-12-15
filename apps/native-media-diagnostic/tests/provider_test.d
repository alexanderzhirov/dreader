// Focused native (no QuickJS linkage) cache provider + layout regression.
module provider_test;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;

import dreader.media.provider;
import dreader.diagrams.source : countMermaidBlocks;
import reader.native_media : MediaCache, MediaSpec, MediaKind, CacheStatus;
import reader.native_media.spec : makeMediaFingerprint, maxMediaFingerprintBytes;
import reader.native_diagrams : DiagramCache, SvgData;
import pbengine.dom : Document, NodeId, NodeKind, byteEqual;
import pbengine.html : HtmlDiagnostic, parseHtml;
import pbengine.css : StyleSheet, CssDiagnostic, parseStylesheet;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import pbengine.layout : LayoutResult, LayoutOptions, layoutDocument;
import core.stdc.stdio : printf, snprintf;
import core.stdc.stdlib : malloc, free;
import core.stdc.string : strcmp;
import core.sys.posix.stdlib : mkdtemp;
import core.sys.posix.unistd : unlink, rmdir;
import core.sys.posix.dirent : opendir, readdir, closedir;
import core.sys.posix.sys.stat : stat_t, stat;
import core.sys.posix.utime : utimbuf, utime;

private bool check(bool condition, const(char)* message) nothrow
{
	if (!condition)
		printf("FAIL: %s\n", message);
	return condition;
}

private void cleanup(const(char)* directory) nothrow
{
	auto stream = opendir(directory);
	if (stream !is null) {
		while (auto entry = readdir(stream)) {
			auto name = entry.d_name.ptr;
			if (!strcmp(name, ".") || !strcmp(name, ".."))
				continue;
			char[4096] path;
			const len = snprintf(path.ptr, path.length, "%s/%s", directory, name);
			if (len > 0 && len < path.length)
				unlink(path.ptr);
		}
		closedir(stream);
	}
	rmdir(directory);
}

private ulong pixelHash(const ref GraySurface surface) nothrow
{
	ulong hash = 14695981039346656037UL;
	foreach (pixel; surface.pixels)
		hash = (hash ^ pixel) * 1099511628211UL;
	return hash;
}

private bool sameGeometry(const ref LayoutResult a, const ref LayoutResult b) nothrow
{
	return a.contentHeight == b.contentHeight && a.lines == b.lines
		&& a.blocks == b.blocks && a.glyphs == b.glyphs
		&& a.paintedGlyphs == b.paintedGlyphs && a.objects == b.objects
		&& a.visibleObjects == b.visibleObjects && a.clippedLines == b.clippedLines
		&& a.horizontalOverflowLines == b.horizontalOverflowLines
		&& a.forcedWordSplits == b.forcedWordSplits;
}

private bool pendingHas(const(PendingMedia)[] pending, NodeId id, MediaKind kind, CacheStatus status) nothrow
{
	foreach (candidate; pending)
		if (candidate.node == id && candidate.kind == kind && candidate.status == status)
			return true;
	return false;
}

private bool timestamp(const(char)* path, long expected, bool equal) nothrow
{
	stat_t m;
	if (stat(path, &m) != 0)
		return false;
	static if (__traits(hasMember, stat_t, "st_mtim"))
		const value = cast(long) m.st_mtim.tv_sec;
	else
		const value = cast(long) m.st_mtime;
	return equal ? value == expected : value > expected;
}

private int applicationMain(int argc, char** argv)
{
	if (argc != 3) {
		printf("Usage: provider-test REGULAR.ttf MONO.ttf\n");
		return 1;
	}
	char[128] directory = 0;
	enum folder = "/tmp/pb740-native-media-provider-XXXXXX";
	foreach (i, c; folder)
		directory[i] = c;
	if (mkdtemp(directory.ptr) is null)
		return 2;
	scope (exit)
		cleanup(directory.ptr);
	Font regular, mono;
	if (!regular.open(argv[1], 24) || !mono.open(argv[2], 24))
		return 3;
	Document doc;

	HtmlDiagnostic issue;
	enum input = q"HTML
<pre id="code" data-pb740-highlight><code class="language-javascript">const x = 42; // &amp; комментарий
</code></pre>
<pre id="chart" data-pb740-chart>{"type":"bar","data":{"labels":["A"],"datasets":[{"data":[1]}]}}</pre>
<pre id="mermaid" data-pb740-mermaid>flowchart TD
A--&gt;B
</pre>
<p>Разделитель после диаграммы.</p>
<pre id="math" data-pb740-math>\frac{a}{b}</pre>
<pre id="far-code" data-pb740-highlight><code class="language-none">raw far code</code></pre>
HTML";
	if (!parseHtml(input, doc, issue))
		return 4;
	const code = doc.findById("code"), chart = doc.findById("chart"),
		math = doc.findById("math"), far = doc.findById("far-code");
	if (!code || !chart || !math || !far)
		return 5;
	// Exercise exact offset mapping across more than one D text node.
	NodeId additional;
	const parent = doc.node(code).firstChild;
	if (!doc.appendNode(NodeKind.text, parent, "", "return x;\n", additional))
		return 6;
	MediaSource codeSource, chartSource, farSource;
	if (!extractMediaSource(doc, code, codeSource) || !extractMediaSource(doc,
			chart, chartSource) || !extractMediaSource(doc, far, farSource))
		return 7;
	if (!check(byteEqual(codeSource.text,
			"const x = 42; // & комментарий\nreturn x;\n") && byteEqual(codeSource.language,
			"javascript") && countMermaidBlocks(doc) == 1,
			"exact source, entity decoding and code language"))
		return 8;

	StyleSheet sheet;

	CssDiagnostic cssIssue;
	if (!parseStylesheet("pre {font-size:24px;white-space:pre-wrap} code {font-family:JetBrains Mono}",
			sheet, cssIssue))
		return 9;
	GraySurface surface;
	if (!surface.create(600, 520))
		return 10;
	LayoutOptions options;
	options.margin = 20;
	options.baseFontSize = 24;
	auto media = new MediaBlocks;
	scope (exit)
		media.close();
	if (!media.configure(directory.ptr, regular, &mono))
		return 11;
	auto cache = new MediaCache;
	if (!cache.configure(directory.ptr))
		return 12;

	// Prepopulate an offscreen highlight sentinel and deliberately old
	// timestamp; first viewport must not even touch it.
	MediaSpec farSpec = MediaSpec(MediaKind.highlight, 0, 0, farSource.language);
	char[4096] farPath;
	if (!cache.storeRawFallback(farSpec, farSource.text)
			|| !cache.pathFor(farSpec, farSource.text, farPath[]))
		return 13;
	utimbuf old;
	old.actime = 1000;
	old.modtime = 1000;
	if (utime(farPath.ptr, &old) != 0)
		return 14;
	LayoutResult cold;
	media.startPass();
	if (!layoutDocument(doc, sheet, surface, regular, cold, options, &mono, media.provider()))
		return 15;
	auto stats = media.stats;
	if (!check(stats.reserved == 2 && stats.visible == 1 && stats.chartVisible == 1
			&& stats.mathVisible == 0 && stats.highlightVisible == 1 && stats.highlightMisses == 1
			&& media.mermaidStats.reserved == 1 && media.mermaidStats.visible == 0
			&& cold.objects == 3 && !media.needsHighlightRepaint() && media.pending.length == 2
			&& pendingHas(media.pending, code, MediaKind.highlight, CacheStatus.miss)
			&& pendingHas(media.pending, chart, MediaKind.chart, CacheStatus.miss)
			&& timestamp(farPath.ptr, 1000, true),
			"cold viewport schedules visible chart/code only; offscreen cache untouched"))
		return 16;

	MediaSpec chartSpec;
	foreach (candidate; media.pending)
		if (candidate.node == chart)
			chartSpec = candidate.spec(chartSource);
	if (!chartSpec.width || chartSpec.height != nativeChartHeight)
		return 17;
	auto pixels = cast(ubyte*) malloc(cast(size_t) chartSpec.width * chartSpec.height);
	if (pixels is null)
		return 18;
	scope (exit)
		free(pixels);
	foreach (i, ref pixel; pixels[0 .. cast(size_t) chartSpec.width * chartSpec.height])
		pixel = cast(ubyte)(i % chartSpec.width < chartSpec.width / 2 ? 60 : 230);
	MediaSpec codeSpec = MediaSpec(MediaKind.highlight, 0, 0, codeSource.language);
	enum markup = `<span class="hljs-keyword">const</span> x = <span class="hljs-number">42</span>; <span class="hljs-comment">// &amp; комментарий</span>
<span class="hljs-keyword">return</span> x;
`;
	if (!cache.storeRaster(chartSpec, chartSource.text,
			pixels[0 .. cast(size_t) chartSpec.width * chartSpec.height])
			|| !cache.storeHighlight(codeSpec, codeSource.text, markup))
		return 19;

	LayoutResult readyRaw, readyColors;
	media.startPass();
	if (!layoutDocument(doc, sheet, surface, regular, readyRaw, options,
			&mono, media.provider()) || !check(media.stats.chartHits == 1
			&& media.stats.highlightHits == 1 && media.pending.length == 0
			&& media.needsHighlightRepaint(), "ready bitmap plus verified visible code overlay"))
		return 20;
	const rawHash = pixelHash(surface);
	if (!check(cold.contentHeight == readyRaw.contentHeight && cold.lines == readyRaw.lines
			&& cold.objects == readyRaw.objects,
			"replacement height unchanged on cache publication"))
		return 21;
	// Removing the first-pass highlight file proves the repaint itself uses
	// only retained colors, not another load/JS session.
	char[4096] codePath;
	if (!cache.pathFor(codeSpec, codeSource.text, codePath[]) || unlink(codePath.ptr) != 0)
		return 22;
	media.startHighlightPass();
	if (!layoutDocument(doc, sheet, surface, regular, readyColors, options,
			&mono, media.provider()) || !check(sameGeometry(readyRaw, readyColors)
			&& pixelHash(surface) != rawHash && media.stats.chartHits == 1 && media.stats.highlightHits == 1
			&& media.pending.length == 0 && !media.needsHighlightRepaint() && timestamp(farPath.ptr, 1000, true),
			"second pass changes only shades and retains ready state without disk reload"))
		return 23;

	// Envelope-valid but plaintext-mismatched markup must remain raw and
	// be reported as an invalid pending entry rather than painted.
	if (!cache.storeHighlight(codeSpec, codeSource.text,
			"<span class=\"hljs-string\">WRONG</span>"))
		return 24;
	LayoutResult invalidResult;
	media.startPass();
	if (!layoutDocument(doc, sheet, surface, regular, invalidResult, options,
			&mono, media.provider()) || !check(media.stats.highlightInvalid == 1 && !media.needsHighlightRepaint()
			&& pendingHas(media.pending, code, MediaKind.highlight, CacheStatus.invalid)
			&& sameGeometry(readyRaw, invalidResult)
			&& pixelHash(surface) == rawHash,
			"invalid cached highlight rejected; exact raw pixels restored"))
		return 25;

	// Streaming bitmap paint is provisional until the exact zlib stream
	// end has been checked. A checksum-valid payload with a trailing byte
	// delivers many chunks then fails. The invalid placeholder must fully
	// overwrite those pixels, matching a cache which fails immediately.
	char[maxMediaFingerprintBytes] fingerprint;
	size_t used;
	auto broken = new DiagramCache;
	SvgData packed;
	if (!makeMediaFingerprint(chartSpec, fingerprint[], used)
			|| !broken.configure(directory.ptr, fingerprint[0 .. used])
			|| !check(broken.load(chartSource.text, packed) == CacheStatus.hit
				&& packed.text.length > 8 && packed.text[0 .. 4] == "PBZ1",
				"obtain compressed fixture chart"))
		return 27;
	if (!broken.store(chartSource.text, packed.text ~ "x"))
		return 28;
	LayoutResult corruptLate;
	media.startPass();
	if (!layoutDocument(doc, sheet, surface, regular, corruptLate, options,
			&mono, media.provider()) || !check(!media.stats.chartHits && media.stats.invalid == 1
			&& pendingHas(media.pending, chart, MediaKind.chart, CacheStatus.invalid) && sameGeometry(cold,
			corruptLate), "late stream validation reports honest invalid fallback"))
		return 29;
	const lateHash = pixelHash(surface);
	if (!broken.store(chartSource.text, packed.text[0 .. 8] ~ "bad"))
		return 30;
	LayoutResult corruptEarly;
	media.startPass();
	if (!layoutDocument(doc, sheet, surface, regular, corruptEarly, options,
			&mono, media.provider()) || !check(sameGeometry(corruptLate, corruptEarly)
			&& pixelHash(surface) == lateHash && media.stats.invalid == 1
			&& !media.stats.chartHits, "partial stream never leaks into rendered fallback"))
		return 31;

	// Scroll to end: math and the previously offscreen raw fallback become
	// visible now. The sentinel is not rescheduled, and only now is touched.
	options.scrollY = cold.contentHeight > surface.height ? cold.contentHeight - surface.height : 0;
	LayoutResult farPage;
	media.startPass();
	if (!layoutDocument(doc, sheet, surface, regular, farPage, options,
			&mono, media.provider()) || !check(media.stats.mathVisible == 1
			&& media.stats.highlightVisible == 1 && media.stats.highlightRaw == 1
			&& media.stats.highlightInvalid == 0 && pendingHas(media.pending, math,
			MediaKind.math, CacheStatus.miss) && !pendingHas(media.pending, far, MediaKind.highlight,
			CacheStatus.miss) && timestamp(farPath.ptr, 1000, false) && farPage.contentHeight == cold.contentHeight,
			"new viewport alone loads math/raw highlight; raw sentinel is not queued"))
		return 26;
	printf("NATIVE_MEDIA_PROVIDER_TEST PASS cold_height=%u raw_hash=%016llx shaded_hash_changed=1\n",
			cold.contentHeight, rawHash);
	return 0;
}
