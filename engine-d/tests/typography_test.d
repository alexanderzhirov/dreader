module typography_test;

import pbengine.dom;
import pbengine.html;
import pbengine.css;
import pbengine.font;
import pbengine.surface;
import pbengine.layout;
import pbengine.typography;
import core.stdc.stdio : printf, puts;

private bool require(bool condition, const(char)* message)
{
	if (!condition)
		printf("FAIL typography %s\n", message);
	return condition;
}
/// Code-overlay shades for one text node.
private final class ColorProbe : TextColorProvider {
	NodeId node;
	ubyte[6] shades;
	size_t length;
	const(ubyte)[] textColors(const Document doc, NodeId text) nothrow
	{
		return text == node ? shades[0 .. length] : null;
	}
}

private int advance(ShapedRun run)
{
	int result;
	foreach (i; 0 .. run.length)
		result += run[i].advanceX64;
	return result;
}

private NodeId textBelow(const Document doc, const(char)[] elementId)
{
	return doc.node(doc.findById(elementId)).firstChild;
}

private int run(int argc, char** argv)
{

	if (argc != 4 && argc != 5) {
		puts("usage: typography_test REGULAR.ttf MONO.ttf OUTPUT.png [KERNING-FIXTURE.ttf]");
		return 2;
	}
	Font regular, mono;
	if (!regular.open(argv[1], 32) || !mono.open(argv[2], 32))
		return 1;
	TextShaper shaper;
	ShapedRun run;
	GlyphView a, v;
	if (!require(regular.glyph('A', a) && regular.glyph('V', v), "FreeType scalar glyphs"))
		return 1;
	const scalarAdvance = a.advance64 + v.advance64;
	if (!require(shaper.shapeUtf8(regular, "AV", scriptLatin, run)
			&& run.length == 2 && advance(run) <= scalarAdvance
			&& run[0].cluster == 0 && run[1].cluster == 1
			&& run[0].glyph == regular.glyphIndex('A'), "font-provided OpenType AV pair"))
		return 1;
	const pairAdvance = advance(run);
	// The shipped Open Sans variable face has GPOS mark/mkmk, but no
	// kern feature. A font with a real kerning table verifies that
	// capability without asserting fictitious kerning for Open Sans.
	if (argc == 5) {
		Font fixture;
		if (!fixture.open(argv[4], 32) || !fixture.glyph('A', a)
				|| !fixture.glyph('V', v) || !require(shaper.shapeUtf8(fixture,
					"AV", scriptLatin, run) && run.length == 2
					&& advance(run) < a.advance64 + v.advance64, "real kern-enabled font pair"))
			return 1;
		printf("PASS fixture AV kern %d instead of %d (26.6)\n", advance(run),
				a.advance64 + v.advance64);
		shaper.dispose(); // drop its referenced FT_Face before fixture disposal
	}
	if (!require(shaper.shapeUtf8(regular, "office", scriptLatin, run)
			&& run.length == 4 && run[0].cluster == 0 && run[1].cluster == 1
			&& run[2].cluster == 4 && run[3].cluster == 5
			&& run[1].glyph != regular.glyphIndex('f')
			&& regular.glyphByIndex(run[1].glyph, a) && a.width && a.rows,
			"ffi glyph + logical UTF-8 clusters"))
		return 1;
	const ligatureWidth = run[1].advanceX64;
	if (!require(shaper.shapeUtf8(regular, "Текст", scriptCyrillic,
			run) && run.length == 5 && run[0].cluster == 0 && run[1].cluster == 2
			&& run[2].cluster == 4 && run[3].cluster == 6 && run[4].cluster == 8,
			"Cyrillic source offsets"))
		return 1;
	if (!require(shaper.shapeUtf8(regular, "e\u0301", scriptLatin, run)
			&& run.length == 1 && run[0].cluster == 0,
			"combining acute mark forms one grapheme cluster"))
		return 1;
	if (!require(rightToLeftScript(scriptOf('א')) && !shaper.shapeUtf8(regular,
			"שלום", scriptOf('א'), run), "RTL explicitly outside the LTR shaper contract"))
		return 1;

	Document doc;
	scope (exit)
		doc = null;
	StyleSheet sheet;
	scope (exit)
		sheet = null;
	HtmlDiagnostic hd;
	CssDiagnostic cd;
	GraySurface surface, raw;
	if (!surface.create(420, 300) || !raw.create(420, 300) || !parseStylesheet("", sheet, cd))
		return 1;
	LayoutOptions options;
	options.baseFontSize = 32;
	options.margin = 8;
	LayoutResult shaped, scalar;
	if (!parseHtml("<p id='line'>office AV affliction e&#x301; Текст</p><pre><code>office AV</code></pre>",
			doc, hd))
		return 1;
	auto source = textBelow(doc, "line");
	options.targetAnchor = LayoutAnchor(source, 2, 0); // middle f in ffi ligature
	if (!require(layoutDocument(doc, sheet, surface, regular, shaped, options,
			&mono) && shaped.shapedRuns >= 5 && shaped.shapedGlyphs < shaped.shapedScalars && shaped.targetAnchorFound
			&& shaped.firstVisibleAnchor.node == source && shaped.firstVisibleAnchor.byteOffset == 0,
			"native layout shapes proportional text and maps anchor inside ffi"))
		return 1;
	options.shapeText = false;
	if (!require(layoutDocument(doc, sheet, raw, regular, scalar, options,
			&mono) && !scalar.shapedRuns && scalar.glyphs > shaped.glyphs
			&& raw.pixels != surface.pixels, "real shaped raster differs from scalar reference"))
		return 1;
	if (!surface.writePng(argv[3]))
		return 1;
	options.shapeText = true;

	// Narrower than the ffi ligature: a forced word wrap may place the
	// cluster on an overflowing line, but never bisects its UTF-8 source.
	GraySurface narrow;
	const width = cast(uint)((ligatureWidth + 63) / 64) + 8;
	if (!narrow.create(width, 300) || !parseHtml("<p id='line'>office</p>", doc, hd))
		return 1;
	source = textBelow(doc, "line");
	options.margin = 5;
	uint ffiY;
	foreach (offset; 1 .. 4) {
		options.targetAnchor = LayoutAnchor(source, offset, 0);
		if (!require(layoutDocument(doc, sheet, narrow, regular, shaped, options,
				&mono) && shaped.targetAnchorFound && shaped.forcedWordSplits
				&& shaped.lines > 1, "forced wrapping with atomic ligature cluster"))
			return 1;
		if (offset == 1)
			ffiY = shaped.targetAnchorDocumentY;
		else if (!require(ffiY == shaped.targetAnchorDocumentY,
				"all ligature bytes map to one line"))
			return 1;
	}
	options.scrollY = ffiY - 10;
	if (!require(layoutDocument(doc, sheet, narrow, regular, shaped, options,
			&mono) && shaped.targetAnchorFound && shaped.targetAnchorDocumentY == ffiY,
			"scroll anchor retains logical baseline"))
		return 1;
	options.scrollY = 0;
	options.margin = 8;

	// Distinct shade runs cannot form a cross-token ligature. A code
	// overlay remains geometry-neutral regardless of color boundaries.
	if (!parseHtml("<p id='line'>office</p>", doc, hd))
		return 1;
	source = textBelow(doc, "line");
	auto probe = new ColorProbe;
	probe.node = source;
	probe.shades = [0, 64, 128, 128, 0, 0];
	probe.length = 6;
	auto provider = LayoutObjectProvider.of(probe);
	options.targetAnchor = LayoutAnchor.init;
	if (!require(layoutDocument(doc, sheet, surface, regular, shaped, options,
			&mono) && layoutDocument(doc, sheet, raw, regular, scalar, options, &mono,
			provider) && scalar.shapedRuns > shaped.shapedRuns && scalar.shapedGlyphs > shaped.shapedGlyphs
			&& raw.pixels != surface.pixels, "no shaping across different shade runs"))
		return 1;
	if (!parseHtml("<pre id='code'>office</pre>", doc, hd))
		return 1;
	probe.node = textBelow(doc, "code");
	if (!require(layoutDocument(doc, sheet, surface, regular, shaped, options,
			&mono) && layoutDocument(doc, sheet, raw, regular, scalar, options,
			&mono, provider) && !scalar.shapedRuns && !shaped.shapedRuns
			&& scalar.contentHeight == shaped.contentHeight
			&& scalar.glyphs == shaped.glyphs && scalar.lines == shaped.lines
			&& raw.pixels != surface.pixels, "JetBrains Mono overlay stays color-only"))
		return 1;
	if (!parseHtml("<p>שלום</p>", doc, hd))
		return 1;
	if (!require(layoutDocument(doc, sheet, surface, regular, shaped, options,
			&mono) && shaped.unsupportedBidiRuns > 0 && shaped.glyphs == 4,
			"unsupported full bidi is diagnosed rather than claimed"))
		return 1;
	printf("PASS HarfBuzz LTR shaping: AV advance=%d instead of %d (26.6), ffi cluster, Cyrillic, marks, wrap/anchors/shades/mono, bidi diagnostic\n",
			pairAdvance, scalarAdvance);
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
