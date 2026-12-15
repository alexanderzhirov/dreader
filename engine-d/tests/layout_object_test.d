module layout_object_test;

import pbengine.dom;
import pbengine.html;
import pbengine.css;
import pbengine.layout;
import pbengine.font;
import pbengine.surface;
import core.stdc.stdio : puts, printf;

private struct Probe {
	size_t queries, paints;
	bool rejectQuery, rejectPaint;
	LayoutObjectBox first, second;
}

private LayoutObjectStatus query(Probe* p, const Document doc, NodeId id, uint width, out uint height) nothrow @nogc
{
	auto name = doc.attribute(id, "data-object");
	if (!name.length)
		return LayoutObjectStatus.unhandled;

	++p.queries;
	if (p.rejectQuery || width != 70)
		return LayoutObjectStatus.error;
	if (byteEqual(name, "a"))
		height = 20;
	else if (byteEqual(name, "b"))
		height = 50;
	else if (byteEqual(name, "c"))
		height = 10;
	else
		return LayoutObjectStatus.error;
	return LayoutObjectStatus.handled;
}

private bool paint(Probe* p, const Document doc, NodeId id,
		const ref LayoutObjectBox box, ref GraySurface surface) nothrow @nogc
{

	if (p.paints == 0)
		p.first = box;
	else if (p.paints == 1)
		p.second = box;
	++p.paints;
	if (p.rejectPaint)
		return false;
	const shade = byteEqual(doc.attribute(id, "data-object"), "a") ? 60 : 120;
	surface.fillRect(box.x, cast(int) box.visibleTop, cast(int) box.width,
			cast(int) box.visibleHeight, cast(ubyte) shade);
	return true;
}

private ubyte pixel(ref GraySurface s, uint x, uint y)
{
	return s.pixels[cast(size_t) y * s.width + x];
}
/// Block layout roles backed by the probe.
private final class ProbeBlocks : BlockObjectProvider {
	private Probe* p;
	this(Probe* p)
	{
		this.p = p;
	}

nothrow:
	LayoutObjectStatus queryBlock(const Document doc, NodeId id, uint width, out uint height)
	{
		return query(p, doc, id, width, height);
	}

	bool paintBlock(const Document doc, NodeId id, const ref LayoutObjectBox box,
			ref GraySurface surface)
	{
		return paint(p, doc, id, box, surface);
	}
}

/// A fallback observer without inline queries is an inconsistent request.
private final class LoneFallbackObserver : InlineFallbackObserver {
	bool observeInlineFallback(const Document, NodeId, uint, uint) nothrow
	{
		return true;
	}
}

private int run(int argc, char** argv)
{

	if (argc != 4) {
		puts("usage: layout_object_test REGULAR.ttf MONO.ttf OUTPUT.png");
		return 2;
	}
	Font regular, mono;
	if (!regular.open(argv[1], 25) || !mono.open(argv[2], 25))
		return 1;
	Document doc;
	scope (exit)
		doc = null;
	StyleSheet sheet;
	scope (exit)
		sheet = null;
	HtmlDiagnostic hd;
	CssDiagnostic cd;
	if (!parseHtml("<div class='o' data-object='a'><p>Fallback must not render</p></div>"
			~ "<canvas class='o' data-object='b'></canvas>" ~ "<svg class='o' data-object='c'><path /></svg>"
			~ "<div class='hidden' data-object='bad'>Hidden</div>", doc, hd) || !parseStylesheet(
			".o{margin-top:3px;margin-bottom:2px;margin-left:4px;margin-right:6px}" ~ ".hidden{display:none}",
			sheet, cd))
		return 1;
	GraySurface surface;
	if (!surface.create(100, 40))
		return 1;
	LayoutOptions options;
	options.margin = 10;
	LayoutResult result;
	Probe probe;
	auto provider = LayoutObjectProvider.of(new ProbeBlocks(&probe));
	if (!layoutDocument(doc, sheet, surface, regular, result, options, &mono,
			provider) || probe.queries != 3 || probe.paints != 2 || result.objects != 3
			|| result.visibleObjects != 2 || result.glyphs != 0 || result.unsupportedElements != 0
			|| result.contentHeight != 115 || probe.first.x != 14
			|| probe.first.y != 13 || probe.first.width != 70
			|| probe.first.height != 20 || probe.first.visibleTop != 13
			|| probe.first.visibleHeight != 20 || probe.second.y != 38
			|| probe.second.height != 50 || probe.second.visibleHeight != 2
			|| pixel(surface, 13, 15) != 255 || pixel(surface, 14, 15) != 60
			|| pixel(surface, 83, 32) != 60 || pixel(surface, 84, 32) != 255
			|| pixel(surface, 15, 37) != 255 || pixel(surface, 15, 38) != 120) {
		printf(
				"FAIL object layout height=%u objects=%zu visible=%zu queries=%zu paints=%zu glyphs=%zu unsupported=%zu\n",
				result.contentHeight, result.objects, result.visibleObjects,
				probe.queries, probe.paints, result.glyphs, result.unsupportedElements);
		return 1;
	}
	probe = Probe.init;
	options.scrollY = 40;
	if (!layoutDocument(doc, sheet, surface, regular, result, options, &mono,
			provider) || result.contentHeight != 115 || result.objects != 3
			|| result.visibleObjects != 1 || probe.queries != 3
			|| probe.paints != 1 || probe.first.y != -2
			|| probe.first.height != 50 || probe.first.visibleTop != 0
			|| probe.first.visibleHeight != 40 || pixel(surface, 14, 0) != 120
			|| pixel(surface, 83, 39) != 120 || pixel(surface, 84, 39) != 255
			|| !surface.writePng(argv[3])) {
		puts("FAIL object scroll/clip");
		return 1;
	}
	probe = Probe.init;
	options.scrollY = 200;
	if (!layoutDocument(doc, sheet, surface, regular, result, options, &mono,
			provider) || result.visibleObjects || probe.paints
			|| probe.queries != 3 || result.objects != 3) {
		puts("FAIL offscreen objects must not paint");
		return 1;
	}
	probe = Probe.init;
	probe.rejectQuery = true;
	if (layoutDocument(doc, sheet, surface, regular, result, options, &mono,
			provider) || result.error != LayoutError.objectProvider || !result.errorNode) {
		puts("FAIL object query error");
		return 1;
	}
	probe = Probe.init;
	probe.rejectPaint = true;
	options.scrollY = 0;
	if (layoutDocument(doc, sheet, surface, regular, result, options, &mono,
			provider) || result.error != LayoutError.objectProvider
			|| probe.paints != 1 || !result.errorNode) {
		puts("FAIL object paint error");
		return 1;
	}
	LayoutObjectProvider invalid;
	invalid.inlineFallbacks = new LoneFallbackObserver;
	if (layoutDocument(doc, sheet, surface, regular, result, options, &mono,
			invalid) || result.error != LayoutError.invalid) {
		puts("FAIL invalid provider");
		return 1;
	}
	puts(
			"PASS block replacement queries, visible-only paint, exact pixel clip, scroll, error handling");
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
