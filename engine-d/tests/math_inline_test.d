// Actual displayMode=false KaTeX output -> tight baseline-aware MathML box.
module math_inline_test;

import pbengine.katex : KatexSession;
import pbengine.mathml : MathFonts, MathInlineReport, MathError, renderInlineMathMl;
import pbengine.surface : GraySurface;
import pbengine.js_result : JsResult;
import core.stdc.stdio : printf, puts;
import core.stdc.string : memcpy;
import std.algorithm.comparison : max;

private struct Ink {
	size_t count, belowBaseline;
	bool border;
}

private Ink statistics(const ref GraySurface surface, uint baseline) nothrow
{
	Ink stats;
	foreach (y; 0 .. surface.height)
		foreach (x; 0 .. surface.width) {
			if (surface.pixels[cast(size_t) y * surface.width + x] != 255) {
				++stats.count;
				if (y >= baseline)
					++stats.belowBaseline;
				if (!x || x == surface.width - 1 || !y || y == surface.height - 1)
					stats.border = true;
			}
		}
	return stats;
}

private bool formula(KatexSession katex, const(char)[] tex, ref MathFonts fonts,
		uint size, uint maxWidth, ref GraySurface part, out MathInlineReport report) nothrow
{
	JsResult markup;
	if (!katex.render(tex, false, markup) || !renderInlineMathMl(markup.text,
			fonts, part, size, maxWidth, report)) {
		printf("FAIL inline %.*s stage=%u math=%u node=%u error=%s\n", cast(int) tex.length,
				tex.ptr, cast(uint) katex.stage, cast(uint) report.error,
				report.math.errorNode, katex.errorCString);
		if (markup.text.length)
			printf("markup %.*s\n", cast(int) markup.text.length, markup.text.ptr);
		return false;
	}
	const ink = statistics(part, report.ascent);
	printf("INLINE %.*s width=%u ascent=%u descent=%u size=%u natural_width=%.2f ink=%zu below=%zu border=%u\n",
			cast(int) tex.length,
			tex.ptr, report.width, report.ascent, report.descent,
			report.math.pixelSize, report.math.width, ink.count,
			ink.belowBaseline, cast(uint) ink.border);
	return part.valid && report.width == part.width
		&& report.ascent + report.descent == part.height && report.width <= maxWidth
		&& report.ascent > 0 && report.descent > 0
		&& report.math.pixelSize <= size && ink.count > 0 && !ink.border;
}

private bool place(const ref GraySurface part, const ref MathInlineReport report,
		ref GraySurface page, uint left, uint baseline) nothrow
{
	if (report.ascent > baseline || left + part.width > page.width
			|| baseline - report.ascent + part.height > page.height)
		return false;
	const top = baseline - report.ascent;
	foreach (row; 0 .. part.height)
		memcpy(page.pixels.ptr + cast(size_t)(top + row) * page.width + left,
				part.pixels.ptr + cast(size_t) row * part.width, part.width);
	// Light guide outside the formula illustrates the common text baseline.
	page.fillRect(8, cast(int) baseline, cast(int) left - 12, 1, 190);
	page.fillRect(cast(int)(left + part.width + 4), cast(int) baseline,
			cast(int)(page.width - left - part.width - 12), 1, 190);
	return true;
}

private int run(int argc, char** argv)
{

	if (argc != 4 && argc != 5) {
		puts("usage: math-inline-test PACK MATH_FONTS_DIR PNG [MONO.ttf]");
		return 2;
	}
	auto katex = new KatexSession;
	scope (exit)
		katex.close();
	MathFonts fonts;
	if (!katex.prepare(argv[1]) || !fonts.open(argv[2], argc == 5 ? argv[4] : null))
		return 3;
	GraySurface part, page;
	if (!page.create(760, 2250))
		return 4;
	enum uint size = 40;
	MathInlineReport x, g, fraction, root, script, integral, sum, fit;
	if (!formula(katex, "x", fonts, size, 600, part, x) || !place(part, x,
			page, 60, 80) || x.width > size * 2 || x.math.pixelSize != size || x.descent > 5)
		return 5;
	if (!formula(katex, "g", fonts, size, 600, part, g) || !place(part, g,
			page, 60, 185) || g.descent <= x.descent || statistics(part, g.ascent).belowBaseline
			== 0)
		return 6;
	if (!formula(katex, "\\frac{a+b}{c}", fonts, size, 600, part, fraction)
			|| !place(part, fraction, page, 60, 310) || fraction.ascent <= x.ascent
			|| fraction.descent <= x.descent || fraction.math.pixelSize != size)
		return 7;
	if (!formula(katex, "\\sqrt{f^2+\\frac{a}{b}}", fonts, size, 600, part,
			root) || !place(part, root, page, 60, 475) || root.ascent <= fraction.ascent)
		return 8;
	if (!formula(katex, "f_{i,j}^{2}", fonts, size, 600, part, script)
			|| !place(part, script, page, 60, 610) || script.ascent <= x.ascent
			|| script.descent <= x.descent)
		return 9;
	if (!formula(katex, "\\int_{0}^{1}x", fonts, size, 600, part, integral)
			|| !place(part, integral, page, 60, 755) || integral.descent <= x.descent)
		return 10;
	if (!formula(katex, "\\sum_{i=1}^{n}i", fonts, size, 600, part, sum)
			|| !place(part, sum, page, 60, 900) || sum.ascent <= x.ascent)
		return 11;
	if (!formula(katex, "x+x+x+x+x+x+x+x+x+x+x+x", fonts, size, 180, part,
			fit) || !place(part, fit, page, 60, 1030) || fit.math.pixelSize >= size
			|| fit.width > 180)
		return 12;

	MathInlineReport matrix, cube, absolute, spacing, accents, variants, braces;
	if (!formula(katex, `\begin{pmatrix}a&b\\c&d\end{pmatrix}`, fonts, size,
			600, part, matrix) || !place(part, matrix, page, 60, 1180)
			|| matrix.ascent + matrix.descent <= x.ascent + x.descent)
		return 17;
	if (!formula(katex, `\sqrt[3]{x^2+1}`, fonts, size, 600, part, cube)
			|| !place(part, cube, page, 60, 1320) || cube.ascent <= x.ascent)
		return 18;
	if (!formula(katex, `\left|\frac{a}{b}\right|+\left\langle x,y\right\rangle`,
			fonts, size, 600, part, absolute) || !place(part, absolute, page,
			60, 1460) || absolute.ascent <= x.ascent)
		return 19;
	if (!formula(katex, `a\quad b\,c\!d\;e`, fonts, size, 600, part,
			spacing) || !place(part, spacing, page, 60, 1600))
		return 20;
	if (!formula(katex, `\widehat{xy}+\overline{a+b}+\vec{x}+\dot{x}`, fonts,
			size, 600, part, accents) || !place(part, accents, page, 60,
			1740) || accents.ascent <= x.ascent)
		return 21;
	if (!formula(katex, `\mathbf{A}+\mathbb{R}+\mathcal{F}+\mathfrak{g}`, fonts,
			size, 600, part, variants) || !place(part, variants, page, 60, 1880))
		return 22;
	if (!formula(katex, `\begin{Bmatrix}1&\frac{a}{b}\\x&y\end{Bmatrix}`,
			fonts, size, 600, part, braces) || !place(part, braces, page, 60,
			2080) || braces.ascent + braces.descent <= matrix.ascent + matrix.descent)
		return 23;
	MathInlineReport mono;
	if (argc == 5 && (!formula(katex, `\mathtt{PB740}`, fonts, size, 600, part,
			mono) || !place(part, mono, page, 60, 2200)))
		return 24;

	MathInlineReport rejected;
	if (renderInlineMathMl("<math><mtable/></math>", fonts, part, size, 600,
			rejected) || part.valid || rejected.error != MathError.unsupported)
		return 13;
	if (renderInlineMathMl("<div>x</div>", fonts, part, size, 600, rejected)
			|| part.valid || rejected.error != MathError.invalid)
		return 14;
	if (renderInlineMathMl("<math><mi>x</mi></math>", fonts, part, size, 1,
			rejected) || part.valid || rejected.error != MathError.doesNotFit)
		return 15;

	if (!page.writePng(argv[3]))
		return 16;
	puts("INLINE_MATH_TEST PASS (real KaTeX textstyle, bearings, baseline, scripts, fractions, roots, matrices, fences, spacing, variants, accents, fit, invalid input)");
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
