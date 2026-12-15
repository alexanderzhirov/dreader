/// Integrated independent upstream Mermaid -> native D DOM/SVG raster.
module mermaid_test;
import pbengine.mermaid;
import pbengine.dom : Document, NodeId, NodeKind, asciiEqual;
import pbengine.html : parseHtml, HtmlDiagnostic, htmlErrorMessage;
import pbengine.svg : SvgViewport, SvgBounds, SvgResult, renderSvg, readSvgViewBox, measureSvg;
import pbengine.css : StyleSheet;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import pbengine.js_result : JsResult;
import core.stdc.stdio : FILE, fopen, fclose, fread, fwrite, printf, fprintf, stderr, fgetc, EOF;
import core.stdc.stdlib : malloc, free;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC;
import core.sys.posix.sys.resource : rusage, getrusage, RUSAGE_SELF;
import std.algorithm.comparison : min, max;

private double now() @nogc nothrow
{
	timespec t;
	if (clock_gettime(CLOCK_MONOTONIC, &t) != 0)
		return 0;
	return cast(double) t.tv_sec * 1000 + t.tv_nsec / 1_000_000.0;
}

private int fail(const(char)* stage, const(char)* detail) @nogc nothrow
{
	fprintf(stderr, "FAIL stage=%s detail=%s\n", stage, detail);
	return 1;
}

private bool writeFile(const(char)* path, const(char)[] content) @nogc nothrow
{
	auto f = fopen(path, "wb");
	if (f is null)
		return false;
	const wrote = fwrite(content.ptr, 1, content.length, f);
	return fclose(f) == 0 && wrote == content.length;
}

private int run(int argc, char** argv)
{

	if (argc != 6)
		return fail("arguments", "Usage: mermaid-test PACK FONT SOURCE.mmd OUTPUT.svg OUTPUT.png");
	enum limit = 256 * 1024;
	auto input = fopen(argv[3], "rb");
	if (input is null)
		return fail("source", "cannot open diagram");
	auto bytes = cast(char*) malloc(limit + 1);
	if (bytes is null) {
		fclose(input);
		return fail("source", "allocation");
	}
	scope (exit)
		free(bytes);
	const length = fread(bytes, 1, limit + 1, input);
	fclose(input);
	if (!length || length > limit)
		return fail("source", "diagram size limit");
	Font font;
	if (!font.open(argv[2], 20))
		return fail("font", "cannot open JetBrains Mono");
	auto session = new MermaidSession;
	scope (exit)
		session.close();
	const start = now();
	if (!session.prepare(argv[1], font, SvgViewport(0, 0, 1296, 1872))) {
		fprintf(stderr, "FAIL prepare stage=%u pack=%u offset=%zu error=%s\n", cast(uint) session.stage,
				cast(uint) session.packError.problem,
				session.packError.byteOffset, session.errorCString);
		return 1;
	}
	const prepared = now();
	printf("TIMING stage=prepare ms=%.3f modules=%u bytes=%zu\n",
			prepared - start, session.pack.modules, session.pack.sourceBytes);
	if (!session.loadLibrary()) {
		fprintf(stderr, "FAIL load stage=%u error=%s\n",
				cast(uint) session.stage, session.errorCString);
		return 1;
	}
	const loaded = now();
	printf("TIMING stage=module_import_initialize ms=%.3f\n", loaded - prepared);
	JsResult svg;
	if (!session.render(bytes[0 .. length], svg)) {
		fprintf(stderr, "FAIL render stage=%u queries=%zu transforms=%zu failures=%zu css_updates=%zu error=%s\n",
				cast(uint) session.stage, session.geometryQueries,
				session.geometryTransforms, session.geometryFailures,
				session.cssUpdates, session.errorCString);
		return 1;
	}
	const generated = now();
	printf("TIMING stage=mermaid_render ms=%.3f bytes=%zu queries=%zu transforms=%zu failures=%zu css_updates=%zu jobs=%u\n",
			generated - loaded, svg.text.length, session.geometryQueries, session.geometryTransforms,
			session.geometryFailures, session.cssUpdates, session.lastJsJobs);
	if (!writeFile(argv[4], svg.text))
		return fail("svg", "cannot save upstream SVG");
	Document output;
	scope (exit)
		output = null;
	HtmlDiagnostic issue;
	if (!parseHtml(svg.text, output, issue)) {
		auto message = htmlErrorMessage(issue.error);
		fprintf(stderr, "FAIL parse SVG code=%u byte=%zu %.*s\n",
				cast(uint) issue.error, issue.offset, cast(int) message.length, message.ptr);
		return 1;
	}
	const root = output.firstElementByTag("svg");
	if (!root)
		return fail("svg", "upstream result has no SVG");
	SvgBounds box;
	bool hasViewBox;
	if (!readSvgViewBox(output, root, box, hasViewBox) || !hasViewBox)
		return fail("svg", "missing valid upstream viewBox");
	printf("SVG nodes=%zu viewBox=%.3f %.3f %.3f %.3f warnings=%zu\n",
			output.nodeCount, box.x, box.y, box.width, box.height, issue.warnings);
	StyleSheet sheet;
	scope (exit)
		sheet = null;
	GraySurface surface;
	if (!surface.create(1404, 1872))
		return fail("surface", "allocation");
	const scale = min(1296.0 / box.width, 1764.0 / box.height);
	const w = box.width * scale, h = box.height * scale;
	SvgResult report;
	if (!renderSvg(output, root, sheet, surface, font,
			SvgViewport((1404 - w) / 2, 54, w, h), report)) {
		fprintf(stderr, "FAIL SVG raster error=%u node=%u unsupported=%zu/%zu/%zu\n",
				cast(uint) report.error, report.errorNode,
				report.unsupportedElements, report.unsupportedProperties,
				report.unsupportedValues);
		return 1;
	}
	size_t ink;
	foreach (px; surface.pixels)
		if (px < 245)
			++ink;
	const rasterized = now();
	if (!ink || !report.geometry || !report.glyphs)
		return fail("svg", "empty geometry or text output");
	if (!surface.writePng(argv[5]))
		return fail("png", "cannot save native raster");
	printf("TIMING stage=svg_raster ms=%.3f png_ms=%.3f\n",
			rasterized - generated, now() - rasterized);
	rusage usage;
	getrusage(RUSAGE_SELF, &usage);
	printf("RESULT status=OK native_mermaid=1 geometry=%zu glyphs=%zu markers=%zu ink=%zu unsupported_elements=%zu unsupported_properties=%zu unsupported_values=%zu skipped_css=%zu skipped_inline=%zu peak_rss_kib=%ld total_ms=%.3f first_unsupported=%s\n",
			report.geometry, report.glyphs, report.markers, ink, report.unsupportedElements,
			report.unsupportedProperties, report.unsupportedValues, report.skippedCssRules,
			report.skippedInlineDeclarations, usage.ru_maxrss, now() - start,
			report.firstUnsupported.ptr);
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
