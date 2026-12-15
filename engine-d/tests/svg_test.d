module svg_test;
import pbengine.dom;
import pbengine.html;
import pbengine.css;
import pbengine.svg;
import pbengine.vector : Matrix, Path, Point;
import pbengine.surface;
import pbengine.font;
import core.stdc.stdio : printf, puts, fopen, fclose, fseek, ftell, fread;
import core.stdc.stdlib : malloc, free;
import core.stdc.math : fabs;
import std.algorithm.searching : count;
import std.algorithm.comparison : equal;

private bool near(double a, double b, double eps = 0.3)
{
	return fabs(a - b) < eps;
}

private bool renderFile(const(char)* file, const(char)* output, ref Font font,
		ref GraySurface surface)
{
	auto f = fopen(file, "rb");
	if (f is null)
		return false;
	scope (exit)
		fclose(f);
	if (fseek(f, 0, 2))
		return false;
	auto size = ftell(f);
	if (size < 0 || size > 4 * 1024 * 1024 || fseek(f, 0, 0))
		return false;
	auto bytes = cast(char*) malloc(cast(size_t) size + 1);
	if (bytes is null)
		return false;
	scope (exit)
		free(bytes);
	if (fread(bytes, 1, cast(size_t) size, f) != size)
		return false;
	Document doc;
	scope (exit)
		doc = null;
	HtmlDiagnostic html;
	if (!parseHtml(bytes[0 .. size], doc, html)) {
		printf("FAIL real SVG HTML %u at %zu\n", cast(uint) html.error, html.offset);
		return false;
	}
	auto root = doc.firstElementByTag("svg");
	if (!root)
		return false;
	SvgBounds view;
	bool has;
	if (!readSvgViewBox(doc, root, view, has) || !has)
		return false;
	auto h = cast(uint)(900 * view.height / view.width);
	if (h > 3500)
		h = 3500;
	if (h < 400)
		h = 400;
	if (!surface.create(900, h))
		return false;
	StyleSheet empty;
	scope (exit)
		empty = null;
	SvgResult result;
	if (!renderSvg(doc, root, empty, surface, font, SvgViewport.init, result)) {
		printf("FAIL real SVG render error=%u node=%u css=%u\n",
				cast(uint) result.error, result.errorNode, cast(uint) result.css.problem);
		return false;
	}
	auto ink = surface.pixels.count!((p) => p < 128);
	printf("Real SVG painted geometry=%zu markers=%zu glyphs=%zu CSS skips=%zu unsupported elements=%zu properties=%zu values=%zu ink=%zu\n",
			result.geometry, result.markers, result.glyphs, result.skippedCssRules,
			result.unsupportedElements, result.unsupportedProperties,
			result.unsupportedValues, ink);
	return ink > 100 && result.geometry > 0 && result.glyphs > 0 && surface.writePng(output);
}

private int run(int argc, char** argv)
{

	if (argc != 3 && argc != 5) {
		puts("usage: svg_test FONT.ttf OUTPUT.png [REAL.svg REAL.png]");
		return 2;
	}
	Font font;
	if (!font.open(argv[1], 24))
		return 1;
	GraySurface surface;
	if (!surface.create(320, 240))
		return 1;
	Document doc;
	scope (exit)
		doc = null;
	HtmlDiagnostic html;
	StyleSheet author;
	scope (exit)
		author = null;
	CssDiagnostic css;
	enum fixture = "<svg xmlns='http://www.w3.org/2000/svg' id='chart' viewBox='0 0 160 120'><style>" ~ "#chart {font-size:10px;} @keyframes spin{to{opacity:0;}} @media print{#chart{opacity:0;}} " ~ ".node rect {fill:#eee; stroke:#111; stroke-width:1.5;} .node text{fill:#000;text-anchor:middle;} " ~ ".edge {fill:none;stroke:#000;stroke-width:1; marker-end:url(#arrow);} .dash {stroke-dasharray:4,3;} " ~ ".curve{stroke:hsl(0,0%,20%);fill:none;stroke-linejoin:round;}" ~ "</style><defs><marker id='arrow' viewBox='0 0 10 10' refX='10' refY='5' markerWidth='6' markerHeight='6' orient='auto'>" ~ "<path d='M0 0 L10 5 L0 10 Z' fill='#000'/></marker></defs>" ~ "<g class='node' id='box' transform='translate(20 15)'><rect id='r' x='0' y='0' width='50' height='30' rx='3'/>" ~ "<text id='label' x='25' y='12'><tspan id='part' x='25'>Локально</tspan><tspan x='25' dy='11'>SVG</tspan></text></g>" ~ "<path class='edge dash' d='M70 30 H84 Q90 30 90 36 V48 H110'/>" ~ "<g class='node' transform='translate(110 40)'><rect x='0' y='0' width='40' height='22'/><text x='20' y='14'>PNG</text></g>" ~ "<circle cx='20' cy='78' r='9' fill='#aaa'/><ellipse cx='50' cy='78' rx='12' ry='6' fill='rgba(0,0,0,.5)'/>" ~ "<polygon points='70,69 80,86 60,86' fill='black'/><polyline points='93,69 105,85 115,69' fill='none' stroke='black'/>" ~ "<path id='curve' class='curve' d='M10 100 c5 -5 10 -5 15 0 s10 5 15 0 q5 -5 10 0 t10 0 a8 8 0 0 1 16 0 v8 h10 l8 -8 z'/>" ~ "<path id='arc' d='M120 100 A10 10 0 0 1 140 100' fill='none' stroke='black'/><image href='not-loaded.png'/>" ~ "</svg>";
	if (!parseHtml(fixture, doc, html)) {
		printf("FAIL SVG parsing %u offset=%zu\n", cast(uint) html.error, html.offset);
		return 1;
	}
	auto root = doc.findById("chart");
	if (!parseStylesheet(".node{color:#333;}", author, css))
		return 1;
	SvgBounds rect, group, label, arc;
	SvgResult result;
	if (!measureSvg(doc, doc.findById("r"), author, font, rect, result,
			true) || !near(rect.width, 50) || !near(rect.height, 30)
			|| !measureSvg(doc, doc.findById("box"), author, font, group, result, true)
			|| !near(group.x, 0) || !near(group.y, 0) || !near(group.width,
				50) || !near(group.height, 30) || !measureSvg(doc,
				doc.findById("label"), author, font, label, result, true) || label.width < 36 || label.height < 12
			|| !measureSvg(doc, doc.findById("arc"), author, font, arc, result, true)
			|| !near(arc.width, 20) || !near(arc.height, 10)) {
		printf("FAIL bounds rect=%f,%f group=(%f,%f %f,%f) label=%f,%f arc=%f,%f err=%u\n", rect.width,
				rect.height, group.x, group.y, group.width, group.height,
				label.width, label.height, arc.width, arc.height, cast(uint) result.error);
		return 1;
	}
	Matrix transform;
	if (!parseSvgTransform("translate(10,20) rotate(90) scale(2)", transform)) {
		puts("FAIL transform syntax");
		return 1;
	}
	auto mapped = transform.apply(Point(2, 3));
	if (!near(mapped.x, 4) || !near(mapped.y, 24) || parseSvgTransform("skewZ(2)", transform)) {
		puts("FAIL affine transform");
		return 1;
	}
	Path path;
	if (parseSvgPath("L 1 2", Matrix.init, path)
			|| parseSvgPath("M 1,2 A 3 4 0 2 0 5 6", Matrix.init, path)) {
		puts("FAIL malformed path accepted");
		return 1;
	}
	if (!renderSvg(doc, root, author, surface, font, SvgViewport.init, result)) {
		printf("FAIL SVG paint error=%u node=%u css=%u\n",
				cast(uint) result.error, result.errorNode, cast(uint) result.css.problem);
		return 1;
	}
	auto ink = surface.pixels.count!((p) => p < 128);
	auto pixel = surface.pixels[70 * surface.width + 55];
	if (result.geometry < 10 || result.markers != 1 || result.glyphs != 14
			|| result.skippedCssRules != 1 || result.unsupportedElements != 1
			|| ink < 500 || pixel != 238 || !surface.writePng(argv[2]) || font.pixelSize != 24) {
		printf("FAIL pixels/diagnostics geometry=%zu markers=%zu glyphs=%zu skipped=%zu unsupported=%zu ink=%zu fill=%u\n",
				result.geometry, result.markers, result.glyphs,
				result.skippedCssRules, result.unsupportedElements, ink, pixel);
		return 1;
	}
	// Real Mermaid emits an outer positioned tspan in em units and nested
	// styled runs with a separating space. Anchor the entire line, not each
	// inner tspan. Compare both bitmap and bounds to a single equivalent run.
	enum nested = "<svg viewBox='0 0 160 120'><g font-size='20px'><text id='nested' text-anchor='middle'>"
		~ "<tspan x='50%' y='-0.1em' dy='1.1em'><tspan>АБ</tspan><tspan> ВГ</tspan></tspan></text></g></svg>";
	enum flat = "<svg viewBox='0 0 160 120'><g font-size='20px'><text id='nested' text-anchor='middle' x='80' y='20'>АБ ВГ</text></g></svg>";
	GraySurface equivalent;
	if (!equivalent.create(320, 240))
		return 1;
	SvgBounds nestedBounds, flatBounds;
	if (!parseHtml(nested, doc, html))
		return 1;
	surface.clear();
	root = doc.firstElementByTag("svg");
	if (!measureSvg(doc, doc.findById("nested"), author, font, nestedBounds,
			result) || result.unsupportedValues || !renderSvg(doc, root, author,
			surface, font, SvgViewport.init, result) || result.glyphs != 4
			|| result.unsupportedValues)
		return 1;
	if (!parseHtml(flat, doc, html))
		return 1;
	root = doc.firstElementByTag("svg");
	if (!measureSvg(doc, doc.findById("nested"), author, font, flatBounds,
			result) || !renderSvg(doc, root, author, equivalent, font,
			SvgViewport.init, result) || !near(nestedBounds.x, 50)
			|| !near(nestedBounds.width, 60) || !near(nestedBounds.y, flatBounds.y)
			|| !near(nestedBounds.height, flatBounds.height)
			|| !equal(surface.pixels, equivalent.pixels)) {
		printf("FAIL nested em/anchor bounds nested=(%f,%f %f,%f) flat=(%f,%f %f,%f)\n",
				nestedBounds.x, nestedBounds.y,
				nestedBounds.width, nestedBounds.height, flatBounds.x,
				flatBounds.y, flatBounds.width, flatBounds.height);
		return 1;
	}
	// Logical SVG text cells measure the actual current FreeType size,
	// independent of ink height, and SVG middle differs from central.
	FontMetrics metrics;
	if (!font.setSize(20) || !font.metrics(metrics) || metrics.ascent <= 0
			|| metrics.descent <= 0 || metrics.lineHeight <= 0
			|| metrics.xHeight <= 0 || !font.setSize(24))
		return 1;
	enum baselines = q"SVG
<svg viewBox="0 0 160 120" font-size="20px">
<text id="alpha" x="20" y="50">x</text>
<text id="tall" x="20" y="50">Ág</text>
<text id="middle" x="20" y="50" dominant-baseline="middle">x</text>
<text id="central" x="20" y="50" dominant-baseline="central">x</text>
<text id="before" x="20" y="50" alignment-baseline="text-before-edge">x</text>
<text id="after" x="20" y="50" alignment-baseline="text-after-edge">x</text>
</svg>
SVG";
	if (!parseHtml(baselines, doc, html))
		return 1;
	SvgBounds alpha, tall, middle, central, before, after;
	if (!measureSvg(doc, doc.findById("alpha"), author, font, alpha, result)
			|| !measureSvg(doc, doc.findById("tall"), author, font, tall, result)
			|| !measureSvg(doc, doc.findById("middle"),
				author, font, middle, result) || !measureSvg(doc, doc.findById("central"), author,
				font, central, result) || !measureSvg(doc, doc.findById("before"), author,
				font, before, result) || !measureSvg(doc, doc.findById("after"),
				author, font, after, result) || !near(alpha.height,
				metrics.ascent + metrics.descent) || tall.height < alpha.height
			|| !near(middle.y, 50 - metrics.ascent + metrics.xHeight / 2) || !near(central.y,
				50 - (metrics.ascent + metrics.descent) / 2) || !near(before.y,
				50) || !near(after.y + after.height, 50) || font.pixelSize != 24) {
		puts("FAIL FreeType logical text cells/baselines");
		return 1;
	}
	// Local linear-gradient interpolation and explicit foreignObject nowrap.
	if (!parseHtml("<svg viewBox='0 0 320 240'><defs><linearGradient id='g'>"
			~ "<stop offset='0%' stop-color='#000'/><stop offset='100%' stop-color='#fff'/></linearGradient></defs>"
			~ "<rect width='200' height='20' fill='url(#g)'/>"
			~ "<foreignObject x='30' y='50' width='100' height='30'><div xmlns='http://www.w3.org/1999/xhtml'"
			~ " style='white-space:nowrap;line-height:1.5;text-align:center'>Русский</div></foreignObject></svg>",
			doc, html))
		return 1;
	surface.clear();
	root = doc.firstElementByTag("svg");
	if (!renderSvg(doc, root, author, surface, font, SvgViewport.init,
			result) || surface.pixels[10 * surface.width + 20] < 20
			|| surface.pixels[10 * surface.width + 20] > 35
			|| surface.pixels[10 * surface.width + 180] < 220
			|| surface.pixels[10 * surface.width + 180] > 240
			|| result.glyphs != 7 || result.unsupportedValues) {
		printf("FAIL linear-gradient/foreign label shades=%u,%u glyphs=%zu values=%zu\n",
				surface.pixels[10 * surface.width + 20], surface.pixels[10 * surface.width + 180],
				result.glyphs, result.unsupportedValues);
		return 1;
	}
	// Subviewport clipping with an opaque oversized path.
	if (!parseHtml("<svg viewBox='0 0 10 10'><rect x='-100' y='-100' width='200' height='200'/></svg>",
			doc, html))
		return 1;
	surface.clear();
	root = doc.firstElementByTag("svg");
	if (!renderSvg(doc, root, author, surface, font, SvgViewport(100, 60, 80,
			80), result) || surface.pixels[0] != 255
			|| surface.pixels[80 * surface.width + 120] != 0
			|| surface.pixels[80 * surface.width + 95] != 255) {
		puts("FAIL viewport clipping");
		return 1;
	}
	// CSS drop-shadow: a white rect casts a half-black shadow at its offset;
	// the rect itself stays white on top, nothing is reported unsupported.
	if (!parseHtml("<svg viewBox='0 0 100 100'><rect x='10' y='10' width='40' height='40' fill='white'"
			~ " style='filter: drop-shadow(10px 10px 0 rgb(0 0 0 / 0.5))'/></svg>", doc, html))
		return 1;
	surface.clear();
	root = doc.firstElementByTag("svg");
	{
		const shadowPixel = surface.width > 60 ? 55 * surface.width + 55 : 0;
		if (!renderSvg(doc, root, author, surface, font, SvgViewport(0, 0,
				100, 100), result) || result.shadows != 1 || result.unsupportedValues || result.unsupportedProperties
				|| surface.pixels[shadowPixel] < 120 || surface.pixels[shadowPixel] > 135
				|| surface.pixels[30 * surface.width + 30] != 255
				|| surface.pixels[5 * surface.width + 5] != 255) {
			printf("FAIL drop-shadow shadows=%zu values=%zu shadow=%u rect=%u outside=%u\n",
					result.shadows, result.unsupportedValues,
					surface.pixels[shadowPixel], surface.pixels[30 * surface.width + 30],
					surface.pixels[5 * surface.width + 5]);
			return 1;
		}
	}
	// Synthetic bold: the same text with more ink and no unsupported value.
	size_t textInk(string weight)
	{
		if (!parseHtml(
				"<svg viewBox='0 0 160 60'><text x='5' y='40' font-size='30' font-weight='" ~ weight ~ "'>Жм</text></svg>",
				doc, html))
			return 0;
		surface.clear();
		if (!renderSvg(doc, doc.firstElementByTag("svg"), author, surface,
				font, SvgViewport(0, 0, 160, 60), result) || result.unsupportedValues)
			return 0;
		return surface.pixels.count!((p) => p < 128);
	}

	{
		const regular = textInk("400"), bold = textInk("bold"), heavy = textInk("700");
		if (!regular || bold < regular + regular / 10 || heavy != bold) {
			printf("FAIL synthetic bold regular=%zu bold=%zu 700=%zu\n", regular, bold, heavy);
			return 1;
		}
	}
	puts("PASS D SVG path/arc/primitive geometry, affine and viewBox mapping, inherited styling, marker, linear gradient, tspan/foreign label and full logical font metrics, raster and explicit unsupported diagnostics");
	if (argc == 5 && !renderFile(argv[3], argv[4], font, surface))
		return 1;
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
