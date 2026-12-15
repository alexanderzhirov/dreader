// Real PNG/JPEG/SVG decoder fixtures, no QuickJS or browser.
module image_test;

import pbengine.image;
import pbengine.surface : GraySurface;
import pbengine.font : Font;
import core.stdc.stdio : printf, snprintf, FILE, fopen, fclose, fread, fgetc, EOF;
import core.stdc.stdlib : malloc, free;
import std.algorithm.comparison : equal;
import std.math : abs;

private struct Bytes {
	ubyte* data;
	size_t length;
	@disable this(this);
	~this() nothrow
	{
		free(data);
	}

	const(ubyte)[] view() const nothrow
	{
		return data[0 .. length];
	}

	bool load(const(char)* directory, const(char)* name) nothrow
	{
		free(data);
		data = null;
		length = 0;
		char[4096] path;
		const n = snprintf(path.ptr, path.length, "%s/%s", directory, name);
		if (n <= 0 || n >= path.length)
			return false;
		auto file = fopen(path.ptr, "rb");
		if (file is null)
			return false;
		scope (exit)
			fclose(file);
		enum cap = 64 * 1024;
		data = cast(ubyte*) malloc(cap);
		if (data is null)
			return false;
		length = fread(data, 1, cap, file);
		return length && fgetc(file) == EOF;
	}
}

private bool check(bool ok, const(char)* name) nothrow
{
	if (!ok)
		printf("FAIL %s\n", name);
	return ok;
}

private bool exact(const(char)* directory, const(char)* name, uint w, uint h,
		const(ubyte)[] expected) nothrow
{
	Bytes b;
	GraySurface image;
	ImageReport report;
	ImageInfo info;
	ImageError error;
	return b.load(directory, name) && check(probeImage(b.view[0 .. 33], info,
			error) && info.kind == ImageKind.png && info.width == w && info.height == h, name)
		&& check(renderImage(b.view,
				image, w, h, null, report), name) && check(equal(image.pixels, expected), name);
}

private bool adam7(const(char)* directory, const(char)* interlaced, const(char)* reference) nothrow
{
	Bytes a, b;
	GraySurface first, second;
	ImageReport ra, rb;
	if (!a.load(directory, interlaced) || !b.load(directory, reference)
			|| !renderImage(a.view, first, 9, 9, null, ra) || !renderImage(b.view,
				second, 9, 9, null, rb) || !equal(first.pixels, second.pixels))
		return false;
	return renderImage(a.view, first, 4, 4, null, ra) && renderImage(b.view,
			second, 4, 4, null, rb) && equal(first.pixels, second.pixels);
}

private bool jpeg(const(char)* directory, const(char)* name) nothrow
{
	Bytes b;
	GraySurface image;
	ImageInfo info;
	ImageError error;
	ImageReport report;
	if (!b.load(directory, name) || !probeImage(b.view, info, error)
			|| info.kind != ImageKind.jpeg || info.width != 32
			|| info.height != 32 || !renderImage(b.view, image, 32, 32, null, report))
		return false;
	const red = image.pixels[8 * 32 + 8], green = image.pixels[8 * 32 + 24],
		blue = image.pixels[24 * 32 + 8], white = image.pixels[24 * 32 + 24];
	printf("JPEG %s gray=%u,%u,%u,%u\n", name, red, green, blue, white);
	return abs(cast(int) red - 76) <= 3 && abs(cast(int) green - 150) <= 3
		&& abs(cast(int) blue - 29) <= 3 && white > 250;
}

private bool svg(const(char)* directory, const(char)* name, uint intrinsicW,
		uint intrinsicH, uint w, uint h, ref Font font) nothrow
{
	Bytes b;
	GraySurface image;
	ImageInfo info;
	ImageError error;
	ImageReport report;
	if (!b.load(directory, name))
		return false;
	if (!probeImage(b.view, info, error) || info.kind != ImageKind.svg
			|| info.width != intrinsicW || info.height != intrinsicH) {
		printf("SVG probe fail %s error=%u kind=%u dimensions=%ux%u\n", name,
				cast(uint) error, cast(uint) info.kind, info.width, info.height);
		return false;
	}
	if (!renderImage(b.view, image, w, h, &font, report)) {
		printf("SVG fail %s error=%u svg=%u node=%u\n", name,
				cast(uint) report.error, cast(uint) report.svg.error, report.svg.errorNode);
		return false;
	}
	printf("SVG %s intrinsic=%ux%u render=%ux%u geometry=%zu partial=%u\n", name,
			info.width, info.height, w, h, report.svg.geometry, cast(uint) report.partial);
	return report.svg.geometry >= 1
		&& image.pixels[cast(size_t)(h / 2) * w + w / 4] < 120
		&& image.pixels[cast(size_t)(h / 2) * w + (w * 9 / 10)] > 230;
}

private int run(int argc, char** argv)
{

	if (argc != 3) {
		printf("usage: image-test FIXTURE_DIR REGULAR_FONT\n");
		return 2;
	}
	static immutable ubyte[20] rgba = [
		0, 76, 202, 255, 255, 29, 156, 221, 18, 93, 186, 255, 151, 104, 199,
		99, 208, 110, 193, 20
	];
	static immutable ubyte[4] palette = [0, 255, 202, 29];
	static immutable ubyte[8] gray1 = [0, 255, 255, 0, 255, 0, 0, 255];
	static immutable ubyte[2] gray16 = [128, 127], rgb = [255, 150];
	if (!exact(argv[1], "rgba-filters.png", 4, 5, rgba[]) || !exact(argv[1],
			"palette.png", 4, 1, palette[]) || !exact(argv[1], "gray1.png", 8,
			1, gray1[]) || !exact(argv[1], "gray16-alpha.png", 2, 1,
			gray16[]) || !exact(argv[1], "rgb-transparent.png", 2, 1, rgb[]))
		return 3;
	Bytes b;
	GraySurface image;
	ImageInfo info;
	ImageError error;
	ImageReport report;
	if (!b.load(argv[1], "rgba-filters.png") || !renderImage(b.view, image, 2, 1, null, report))
		return 4;
	uint left, right;
	foreach (y; 0 .. 5) {
		left += rgba[y * 4] + rgba[y * 4 + 1];
		right += rgba[y * 4 + 2] + rgba[y * 4 + 3];
	}
	if (!check(image.pixels[0] == (left + 5) / 10
			&& image.pixels[1] == (right + 5) / 10, "area resampling"))
		return 5;
	if (!b.load(argv[1], "crc-invalid.png") || !check(!renderImage(b.view,
			image, 4, 5, null, report) && !image.valid, "PNG CRC reject"))
		return 6;
	static immutable ubyte[1] black = [0];
	if (!exact(argv[1], "interlaced.png", 1, 1, black[])
			|| !check(adam7(argv[1], "adam7-rgba.png",
				"adam7-reference-rgba.png") && adam7(argv[1], "adam7-palette.png",
				"adam7-reference-palette.png"), "Adam7 all-pass reconstruction and area resize"))
		return 7;
	if (!b.load(argv[1], "huge-header.png") || !check(!probeImage(b.view,
			info, error) && error == ImageError.limit, "pixel limit in metadata"))
		return 8;
	if (!check(jpeg(argv[1], "color.jpg") && jpeg(argv[1], "progressive.jpg"),
			"baseline/progressive JPEG"))
		return 9;
	if (!b.load(argv[1], "truncated.jpg") || !check(!renderImage(b.view,
			image, 32, 32, null, report) && !image.valid, "truncated JPEG rejected"))
		return 10;
	Font regular;
	if (!regular.open(argv[2], 20))
		return 11;
	if (!check(svg(argv[1], "shape.svg", 200, 100, 100, 50, regular)
			&& svg(argv[1], "no-viewbox.svg", 100, 50, 50, 25, regular), "local SVG viewports"))
		return 12;
	if (!b.load(argv[1], "relative.svg") || !check(probeImage(b.view, info,
			error) && info.width == 300 && info.height == 150,
			"relative SVG uses viewBox intrinsic ratio"))
		return 13;
	if (!b.load(argv[1], "external-dtd.svg") || !check(!probeImage(b.view,
			info, error) && error == ImageError.unsupported, "external DTD rejected"))
		return 14;
	printf("IMAGE_TEST PASS (PNG filters, Adam7, packed/palette/16-bit/alpha, JPEG, native SVG, limits and malformed inputs)\n");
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
