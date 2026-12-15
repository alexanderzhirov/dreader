// Bookshelf path policy and visibility-gated local image provider test.
// Actual fixtures are rendered by the native D image engine, no JS linkage.
module images_test;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;

import dreader.images.local : LocalImages;
import reader.resources;
import pbengine.dom : Document;
import pbengine.html : HtmlDiagnostic, parseHtml;
import pbengine.css : StyleSheet, CssDiagnostic, parseStylesheet;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import pbengine.layout : LayoutOptions, LayoutResult, layoutDocument, LayoutObjectBox,
	LayoutObjectStatus, LayoutInlineBox, LayoutInlineMetrics, LayoutInlineStatus;
import core.stdc.stdio : printf, snprintf, FILE, fopen, fclose, fread, fwrite;
import core.stdc.string : strcmp;
import core.sys.posix.stdlib : mkdtemp;
import core.sys.posix.fcntl : open, O_WRONLY, O_APPEND;
import core.sys.posix.unistd : write, close, unlink, rmdir, symlink;
import core.sys.posix.sys.stat : mkdir, mkfifo;
import std.algorithm.comparison : min;

private bool path(const(char)* directory, const(char)* name, char[] result) nothrow
{
	const n = snprintf(result.ptr, result.length, "%s/%s", directory, name);
	return n > 0 && n < result.length;
}

private bool copyFile(const(char)* source, const(char)* target, out size_t bytes) nothrow
{
	auto input = fopen(source, "rb");
	if (input is null)
		return false;
	scope (exit)
		fclose(input);
	auto output = fopen(target, "wb");
	if (output is null)
		return false;
	bool ok = true;
	ubyte[8192] buffer;
	while (true) {
		const count = fread(buffer.ptr, 1, buffer.length, input);
		if (!count)
			break;
		if (fwrite(buffer.ptr, 1, count, output) != count) {
			ok = false;
			break;
		}
		bytes += count;
	}
	return fclose(output) == 0 && ok && bytes > 0;
}

private bool check(bool condition, const(char)* message) nothrow
{
	if (!condition)
		printf("FAIL %s\n", message);
	return condition;
}

private int applicationMain(int argc, char** argv) nothrow
{
	if (argc != 4) {
		printf("usage: images-test FIXTURE_DIR REGULAR_FONT MONO_FONT\n");
		return 2;
	}
	char[128] folder = 0;
	enum pattern = "/tmp/pb740-local-images-XXXXXX";
	foreach (i, c; pattern)
		folder[i] = c;
	if (mkdtemp(folder.ptr) is null)
		return 3;
	scope (exit)
		rmdir(folder.ptr);

	char[4096] assets, first, second, vectorFile, linked, linkFile, fifo, source;
	if (!path(folder.ptr, "assets", assets[]) || mkdir(assets.ptr, 0x1c0) != 0)
		return 4;
	scope (exit)
		rmdir(assets.ptr);
	if (!path(assets.ptr, "alpha icon.png", first[]) || !path(assets.ptr,
			"далеко.jpg", second[]) || !path(assets.ptr, "shape.svg",
			vectorFile[]) || !path(folder.ptr, "linked", linked[])
			|| !path(folder.ptr, "symlink.png", linkFile[])
			|| !path(folder.ptr, "pipe.png", fifo[]))
		return 5;
	scope (exit) {
		unlink(first.ptr);
		unlink(second.ptr);
		unlink(vectorFile.ptr);
		unlink(linked.ptr);
		unlink(linkFile.ptr);
		unlink(fifo.ptr);
	}
	size_t firstBytes, secondBytes, svgBytes;
	if (!path(argv[1], "rgba-filters.png", source[]) || !copyFile(source.ptr,
			first.ptr, firstBytes) || !path(argv[1], "offscreen.jpg", source[])
			|| !copyFile(source.ptr, second.ptr, secondBytes) || symlink(assets.ptr,
				linked.ptr) != 0 || symlink(source.ptr, linkFile.ptr) != 0
			|| mkfifo(fifo.ptr, 0x180) != 0 || !path(argv[1], "shape.svg",
				source[]) || !copyFile(source.ptr, vectorFile.ptr, svgBytes))
		return 6;

	auto book = new BookResources;
	scope (exit)
		book.close();
	if (!check(book.configure(folder.ptr) == ResourceStatus.ok, "absolute secure book root"))
		return 7;
	ResourceFile file;
	ResourceBytes bytes;
	if (!check(book.openFile("./assets/alpha%20icon.png",
			file) == ResourceStatus.ok && file.size() == firstBytes && file.readAll(bytes) == ResourceStatus.ok
			&& bytes.bytes.length == firstBytes,
			"decode percent spaces and read local regular file"))
		return 8;
	if (!check(book.openFile("assets/%D0%B4%D0%B0%D0%BB%D0%B5%D0%BA%D0%BE.jpg",
			file) == ResourceStatus.ok && file.size() == secondBytes,
			"UTF-8 percent-encoded local filename"))
		return 9;
	// A retained GC slice is a snapshot even after ResourceBytes is reused.
	auto pngSnapshot = bytes.bytes;
	if (!check(file.readPrefix(16, bytes) == ResourceStatus.ok
			&& bytes.bytes.length == 16, "reused byte result reads distinct local file"))
		return 9;
	import core.memory : GC;

	GC.collect();
	static immutable ubyte[8] pngSignature = [137, 80, 78, 71, 13, 10, 26, 10];
	if (!check(pngSnapshot.length == firstBytes && pngSnapshot[0 .. 8] == pngSignature,
			"retained GC resource snapshot survives subsequent read"))
		return 9;
	foreach (invalid; [
		"../outside.png", "assets/%2e%2e/alpha.png", "%2fetc/passwd",
		"assets/%5cname", "%252e%252e/a", "https://example.test/p.png",
		"file:/etc/passwd", "/etc/passwd", "//host/a", "assets/alpha.png?query=1",
		"assets/alpha.png#fragment", "assets/%00foo", "assets/%1ffoo"
	]) {
		if (!check(book.openFile(invalid, file) == ResourceStatus.blocked,
				"path policy rejects escape/scheme"))
			return 10;
	}
	if (!check(book.openFile("linked/alpha%20icon.png", file) == ResourceStatus.blocked
			&& book.openFile("symlink.png", file) == ResourceStatus.blocked && book.openFile("pipe.png",
			file) == ResourceStatus.blocked && book.openFile("missing.png", file) == ResourceStatus.missing,
			"symlink file/directory and FIFO rejected, missing classified"))
		return 11;
	auto badRoot = new BookResources;
	scope (exit)
		badRoot.close();
	if (!check(badRoot.configure(linked.ptr) != ResourceStatus.ok, "symlink root rejected"))
		return 12;

	Font regular, mono;
	if (!regular.open(argv[2], 24) || !mono.open(argv[3], 24))
		return 13;
	Document tree;

	HtmlDiagnostic html;
	enum markup = q"HTML
<img id="first" src="assets/alpha%20icon.png" alt="PNG с прозрачностью">
<pre>Строка 1
Строка 2
Строка 3
Строка 4
Строка 5
Строка 6
Строка 7
Строка 8
Строка 9
Строка 10
Строка 11
Строка 12
Строка 13
Строка 14
Строка 15
</pre>
<img id="second" src="assets/далеко.jpg" alt="Фотография">
<p><img src="missing.png" alt="Отсутствует изображение"></p>
<p><img src="symlink.png" alt="Заблокировано изображение"></p>
HTML";
	if (!parseHtml(markup, tree, html))
		return 14;
	StyleSheet sheet;

	CssDiagnostic css;
	if (!parseStylesheet("pre {font-size:24px;white-space:pre-wrap}", sheet, css))
		return 15;
	GraySurface surface;
	if (!surface.create(360, 220))
		return 16;
	LayoutOptions options;
	options.margin = 12;
	options.baseFontSize = 24;
	auto images = new LocalImages;
	scope (exit)
		images.close();
	if (!images.configure(folder.ptr, regular, &mono))
		return 17;
	LayoutResult top, bottom;
	images.startPass();
	if (!layoutDocument(tree, sheet, surface, regular, top, options, &mono, images.provider()))
		return 18;
	const a = images.stats;
	if (!check(a.queried == 4 && a.reserved == 2 && a.visible == 1
			&& a.decoded == 1 && a.png == 1 && a.jpeg == 0 && a.decodedBytes == firstBytes
			&& a.metadataBytes < firstBytes + secondBytes && a.missing == 1
			&& a.blocked == 1 && top.objects == 2 && top.visibleObjects == 1,
			"first viewport decodes PNG only, offscreen JPEG metadata only, alt fallback"))
		return 19;
	LayoutResult replay;
	images.startReplay();
	if (!layoutDocument(tree, sheet, surface, regular, replay, options,
			&mono, images.provider()) || !check(images.stats.metadataBytes == 0 && images.stats.reserved == 2
			&& images.stats.decodedBytes == firstBytes && replay.contentHeight == top.contentHeight,
			"same-geometry replay reuses metadata, visible decode only"))
		return 25;
	options.scrollY = top.contentHeight > surface.height ? top.contentHeight - surface.height : 0;
	images.startPass();
	if (!layoutDocument(tree, sheet, surface, regular, bottom, options, &mono, images.provider()))
		return 20;
	const b = images.stats;
	if (!check(b.reserved == 2 && b.visible == 1 && b.decoded == 1 && b.png == 0
			&& b.jpeg == 1 && b.decodedBytes == secondBytes && bottom.contentHeight == top.contentHeight,
			"scroll selects real JPEG, PNG offscreen and geometry unchanged"))
		return 21;

	Document vectorDoc;

	if (!parseHtml("<img src=\"assets/shape.svg\" alt=\"SVG\">", vectorDoc, html))
		return 26;
	images.startPass();
	options.scrollY = 0;
	LayoutResult vectorLayout;
	if (!layoutDocument(vectorDoc, sheet, surface, regular, vectorLayout,
			options, &mono, images.provider()) || !check(images.stats.svg == 1
			&& images.stats.decoded == 1 && images.stats.decodedBytes == svgBytes && images.stats.partialSvg == 0
			&& vectorLayout.visibleObjects == 1, "native SVG through local provider"))
		return 27;

	// A tiny image embedded in prose (even through a formatting wrapper)
	// is an atomic real inline object, while an image-only paragraph remains
	// a centered block. Missing inline image must fall through to literal alt.
	Document prose;

	enum proseMarkup = q"HTML
<p>До <strong><img id="tiny" src="assets/alpha%20icon.png" alt="PNG"></strong> после.</p>
<p>  <img id="solo" src="assets/shape.svg" alt="SVG">  </p>
<pre>Строка 1
Строка 2
Строка 3
Строка 4
Строка 5
Строка 6
Строка 7
Строка 8
Строка 9
Строка 10
Строка 11
Строка 12
Строка 13
Строка 14
Строка 15
</pre>
<p>Перед <a href="#local"><img id="far" src="assets/далеко.jpg" alt="JPEG"></a> после.</p>
<p>Отсутствует <img id="unavailable" src="missing.png" alt="ALT"> в строке.</p>
HTML";
	if (!parseHtml(proseMarkup, prose, html))
		return 28;
	images.startPass();
	options.scrollY = 0;
	LayoutResult inlineTop, inlineBottom, inlineReplay;
	if (!layoutDocument(prose, sheet, surface, regular, inlineTop, options,
			&mono, images.provider()))
		return 29;
	const topInline = images.stats;
	if (!check(topInline.inlineReserved == 2 && topInline.inlineVisible == 1
			&& topInline.reserved == 1 && topInline.visible == 1 && topInline.decoded == 2
			&& topInline.png == 1 && topInline.svg == 1 && topInline.jpeg == 0
			&& topInline.missing == 1 && topInline.decodedBytes == firstBytes + svgBytes
			&& inlineTop.inlineObjects == 2 && inlineTop.visibleInlineObjects == 1
			&& inlineTop.objects == 1,
			"inline tiny PNG in prose, standalone SVG block, far JPEG metadata only"))
		return 30;
	images.startReplay();
	if (!layoutDocument(prose, sheet, surface, regular, inlineReplay, options,
			&mono, images.provider()) || !check(images.stats.metadataBytes == 0
			&& images.stats.inlineReserved == 2 && images.stats.inlineVisible == 1
			&& inlineReplay.contentHeight == inlineTop.contentHeight,
			"inline replay preserves geometry and metadata"))
		return 31;
	options.scrollY = inlineTop.contentHeight > surface.height
		? inlineTop.contentHeight - surface.height : 0;
	images.startPass();
	if (!layoutDocument(prose, sheet, surface, regular, inlineBottom, options,
			&mono, images.provider()) || !check(images.stats.inlineReserved == 2
			&& images.stats.inlineVisible == 1 && images.stats.jpeg == 1
			&& images.stats.decodedBytes == secondBytes && images.stats.visible == 0
			&& inlineBottom.contentHeight == inlineTop.contentHeight,
			"scroll decodes only visible inline JPEG, keeps line geometry"))
		return 32;

	images.startPass();
	LayoutInlineMetrics metrics;
	uint blockHeight;
	const tiny = prose.findById("tiny"), solo = prose.findById("solo"),
		unavailable = prose.findById("unavailable");
	if (!check(images.queryInline(prose, tiny, 24, 300,
			metrics) == LayoutInlineStatus.handled && metrics.width == 4 && metrics.ascent == 5
			&& metrics.descent == 0 && images.queryBlock(prose, tiny, 300, blockHeight) == LayoutObjectStatus.unhandled,
			"actual intrinsic inline dimensions, bottom edge on baseline"))
		return 33;
	surface.clear();
	// Clip two pixels horizontally and the first source row vertically.
	// Values below are exact RGBA fixture's grayscale row1, cols2/3.
	const clipped = LayoutInlineBox(-2, -1, 4, metrics, 0, 2, 0, 4);
	if (!check(images.paintInline(prose, tiny, clipped, surface)
			&& surface.pixels[0] == 156 && surface.pixels[1] == 221
			&& surface.pixels[2] == 255 && surface.pixels[cast(size_t) 4 * surface.width] == 255,
			"inline paint clips horizontal+vertical extents and does not overwrite neighboring text"))
		return 34;
	if (!check(images.queryInline(prose, solo, 24, 300,
			metrics) == LayoutInlineStatus.unhandled && images.queryBlock(prose,
			solo, 300, blockHeight) == LayoutObjectStatus.handled
			&& blockHeight == 100, "image-only whitespace paragraph stays block"))
		return 35;
	if (!check(images.queryInline(prose, unavailable, 24, 300,
			metrics) == LayoutInlineStatus.unhandled && images.queryBlock(prose,
			unavailable, 300, blockHeight) == LayoutObjectStatus.unhandled,
			"unavailable inline image goes to ordinary alt-text flow, never blank sourceFallback"))
		return 36;

	// Race/change after metadata must not decode different bytes at old
	// geometry. Same reserved rectangle falls back honestly instead.
	images.startPass();
	uint height;
	const id = tree.findById("first");
	if (images.queryBlock(tree, id, 300, height) != LayoutObjectStatus.handled)
		return 22;
	auto fd = open(first.ptr, O_WRONLY | O_APPEND);
	if (fd < 0)
		return 23;
	ubyte extra = 0;
	const changed = write(fd, &extra, 1) == 1;
	close(fd);
	if (!changed)
		return 23;
	const box = LayoutObjectBox(0, 0, 300, height, 0, min(height, surface.height));
	if (!check(images.paintBlock(tree, id, box, surface)
			&& images.stats.changed == 1 && images.stats.decoded == 0
			&& images.stats.decodedBytes == 0, "changed file never decoded at stale geometry"))
		return 24;
	printf("LOCAL_IMAGES_TEST PASS metadata_top=%zu decoded_top=%zu decoded_bottom=%zu content_height=%u inline_top=%zu inline_bottom=%zu\n",
			a.metadataBytes, a.decodedBytes, b.decodedBytes, top.contentHeight,
			inlineTop.visibleInlineObjects, inlineBottom.visibleInlineObjects);
	return 0;
}
