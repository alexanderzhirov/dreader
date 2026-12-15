// Differential measurement cache tests use actual FreeType fonts and the
// native layout. Pixel equality is required, not a timing threshold.
module glyph_metrics_test;
import pbengine.dom;
import pbengine.html;
import pbengine.css;
import pbengine.font;
import pbengine.layout;
import pbengine.surface;
import core.stdc.stdio : puts, printf;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC;

private bool require(bool ok, const(char)* message)
{
	if (!ok)
		printf("FAIL glyph metrics %s\n", message);
	return ok;
}

private double nowMs() nothrow @nogc
{
	timespec t;
	return clock_gettime(CLOCK_MONOTONIC, &t) == 0 ? cast(double) t.tv_sec
		* 1000 + t.tv_nsec / 1_000_000.0 : -1;
}
/// Same mask, whatever pitch/flow either view uses.
private bool sameMask(const ref GlyphView a, const ref GlyphView b)
{
	if (a.width != b.width || a.rows != b.rows || a.left != b.left
			|| a.top != b.top || a.advance64 != b.advance64)
		return false;
	static const(ubyte)* rowOf(const ref GlyphView g, uint row)
	{
		const pitch = g.pitch < 0 ? -g.pitch : g.pitch;
		return g.buffer + cast(size_t)(g.pitch < 0 ? g.rows - 1 - row : row) * pitch;
	}

	foreach (row; 0 .. a.rows)
		if (rowOf(a, row)[0 .. a.width] != rowOf(b, row)[0 .. b.width])
			return false;
	return true;
}

/// Cached masks equal fresh FreeType renders across interleaved sizes;
/// lazily applied face sizes keep metrics exact; pixel bytes stay bounded.
private bool pixelCache(ref Font font, const(char)* path)
{
	static immutable dchar[] text = ['A', 'ж', 'g', '→', ' ', 'W'];
	static immutable uint[] sizes = [20, 57, 20, 133, 9, 57];
	foreach (round; 0 .. 2)
		foreach (size; sizes)
			foreach (cp; text) {
				GlyphView cached, fresh;
				if (!font.setSize(size) || !font.cachedGlyph(cp, cached)
						|| !font.cachedGlyph(cp, cached))
					return false;
				if (!font.glyph(cp, fresh) || !sameMask(cached, fresh))
					return false;
			}
	if (font.glyphBitmapStats.hits < sizes.length * text.length * 3)
		return false;
	// Metrics follow the requested size although the face is resized lazily.
	foreach (size; sizes) {
		Font reference;
		FontMetrics expected, actual;
		if (!reference.open(path, size) || !reference.metrics(expected))
			return false;
		if (!font.setSize(size) || !font.metrics(actual) || actual != expected)
			return false;
	}
	foreach (size; 10u .. 400u) {
		GlyphView g;
		if (!font.setSize(size) || !font.cachedGlyph('W', g))
			return false;
	}
	return font.glyphBitmapStats.bytes <= 4 * 1024 * 1024;
}

private int run(int argc, char** argv)
{

	if (argc != 4) {
		puts("usage: glyph_metrics_test REGULAR.ttf MONO.ttf OUTPUT.png");
		return 2;
	}
	Font regular, mono;
	if (!regular.open(argv[1], 20) || !mono.open(argv[2], 20))
		return 1;
	GlyphMetrics a, b, c;
	GlyphView g;
	if (!require(regular.measureGlyph('A', 20, a)
			&& regular.glyphCacheStats.misses == 1 && regular.glyphCacheStats.bytes <= 40 * 1024,
			"first load measures real raster and allocates bounded cache"))
		return 1;
	if (!require(regular.measureGlyphByIndex(regular.glyphIndex('A'), 20, b)
			&& a == b && regular.glyphCacheStats.hits == 1, "scalar/index share actual glyph key"))
		return 1;
	if (!require(regular.measureGlyph('A', 35, c) && c.rows != a.rows
			&& regular.glyphCacheStats.misses == 2 && regular.pixelSize == 35,
			"pixel size participates in key"))
		return 1;
	if (!require(regular.measureGlyph('A', 20, b) && b == a
			&& regular.pixelSize == 35 && regular.glyphCacheStats.hits == 2,
			"hit does not mutate glyph slot/face size"))
		return 1;
	if (!require(regular.setSize(20) && regular.glyph('A', g)
			&& g.rows == a.rows && g.width == a.width && g.top == a.top
			&& g.left == a.left && g.advance64 == a.advance64 && a.supportedBitmap,
			"exact measured raster metrics"))
		return 1;
	if (!require(regular.measureGlyph('A', 20, b, false) && a == b
			&& regular.glyphCacheStats.hits == 2 && regular.glyphCacheStats.misses == 2,
			"uncached comparison touches neither cache nor counters"))
		return 1;
	foreach (i; 0 .. 1500) {
		const uint sizes = cast(uint)(12 + i % 23);
		if (!regular.measureGlyph(cast(dchar)('A' + i % 26), sizes, b))
			return 1;
	}
	if (!require(regular.glyphCacheStats.bytes <= 40 * 1024, "many sizes remain bounded"))
		return 1;
	regular.close();
	if (!require(!regular.glyphCacheStats.bytes
			&& !regular.glyphCacheStats.hits && regular.open(argv[1], 20)
			&& regular.measureGlyph('A', 20, b) && b == a && regular.glyphCacheStats.misses == 1
			&& !regular.glyphCacheStats.hits, "close/reopen invalidates face-specific data"))
		return 1;
	regular.clearGlyphCache();
	mono.clearGlyphCache();
	if (!require(pixelCache(regular, argv[1]), "pixel cache"))
		return 1;
	regular.clearGlyphCache();
	regular.setSize(20);

	// Repeated prose, headings, explicit combining marks, and fenced code
	// stress the whole-section measurement done for every viewport.
	enum paragraph = "<h2>Чтение Markdown AV</h2><p>office AV affliction e&#x301; " ~ "Кириллица: локальный рендер без сети; положение текста сохраняется.</p>" ~ "<pre><code>const char* file_name = \"example.md\";\nprintf(\"%s\", file_name);</code></pre>";
	enum repeat = 84;
	char[repeat * paragraph.length] html;
	foreach (i; 0 .. repeat)
		html[i * paragraph.length .. (i + 1) * paragraph.length] = paragraph[];
	Document doc;
	scope (exit)
		doc = null;
	StyleSheet sheet;
	scope (exit)
		sheet = null;
	HtmlDiagnostic hd;
	CssDiagnostic cd;
	if (!parseHtml(html[], doc, hd) || !parseStylesheet("", sheet, cd))
		return 1;
	GraySurface cached, uncached;
	if (!cached.create(580, 600) || !uncached.create(580, 600))
		return 1;
	LayoutOptions options;
	options.margin = 16;
	options.baseFontSize = 23;
	LayoutResult gold, actual;
	options.cacheGlyphMetrics = false;
	const before = nowMs();
	foreach (i; 0 .. 3) {
		options.scrollY = cast(uint)(i * 700);
		if (!layoutDocument(doc, sheet, uncached, regular, gold, options, &mono))
			return 1;
	}
	const uncachedMs = nowMs() - before;
	options.cacheGlyphMetrics = true;
	const start = nowMs();
	foreach (i; 0 .. 3) {
		options.scrollY = cast(uint)(i * 700);
		if (!layoutDocument(doc, sheet, cached, regular, actual, options, &mono))
			return 1;
	}
	const cachedMs = nowMs() - start;
	if (!require(gold.contentHeight == actual.contentHeight
			&& gold.lines == actual.lines && gold.glyphs == actual.glyphs
			&& gold.shapedRuns == actual.shapedRuns && gold.firstVisibleAnchor.node == actual.firstVisibleAnchor.node
			&& gold.firstVisibleAnchor.byteOffset == actual.firstVisibleAnchor.byteOffset
			&& gold.firstVisibleAnchor.screenY == actual.firstVisibleAnchor.screenY
			&& uncached.pixels == cached.pixels,
			"cached and uncached viewport ink/geometry/anchor exact"))
		return 1;
	const reg = regular.glyphCacheStats, fixed = mono.glyphCacheStats;
	if (!require(reg.hits > reg.misses && fixed.hits > fixed.misses
			&& reg.bytes + fixed.bytes <= 80 * 1024 && cached.writePng(argv[3]),
			"repeated layout hits and bounded combined cache"))
		return 1;
	printf("PASS exact glyph metrics: uncached_ms=%.3f cached_ms=%.3f glyphs=%zu lines=%zu hits=%zu misses=%zu bytes=%zu\n",
			uncachedMs, cachedMs, actual.glyphs, actual.lines,
			reg.hits + fixed.hits, reg.misses + fixed.misses, reg.bytes + fixed.bytes);
	return 0;
}

int main(string[] args)
{
	import std.string : toStringz;

	auto argv = new char*[args.length + 1];
	foreach (i, arg; args)
		argv[i] = cast(char*) arg.toStringz();
	return run(cast(int) args.length, argv.ptr);
}
