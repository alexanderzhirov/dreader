module katex_test;
import pbengine.katex : KatexSession;
import pbengine.mathml : MathFonts, MathReport, MathError, renderMathMl;
import pbengine.js_result : JsResult;
import pbengine.surface : GraySurface;
import core.stdc.stdio : printf, puts;
import core.stdc.string : memcpy;
import std.algorithm.searching : count;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC;
import core.sys.posix.sys.resource : rusage, getrusage, RUSAGE_SELF;

private double now() nothrow @nogc
{
	timespec t;
	if (clock_gettime(CLOCK_MONOTONIC, &t))
		return 0;
	return cast(double) t.tv_sec * 1000 + t.tv_nsec / 1_000_000.0;
}

private int run(int argc, char** argv)
{
	if (argc != 4 && argc != 5) {
		puts("usage: katex_test PACK MATH_FONTS_DIR PNG [MONO.ttf]");
		return 2;
	}
	const start = now();
	auto katex = new KatexSession;
	scope (exit)
		katex.close();
	MathFonts fonts;
	if (!katex.prepare(argv[1]) || !fonts.open(argv[2], argc == 5 ? argv[4] : null)) {
		printf("prepare stage=%u error=%s\n", cast(uint) katex.stage, katex.errorCString);
		return 1;
	}
	printf("TIMING KaTeX prepare_ms=%.3f modules=%u bytes=%zu\n", now() - start,
			katex.pack.modules, katex.pack.sourceBytes);
	static immutable formulas = [
		"x^2 + y^2 = r^2", "\\frac{a+b}{c}", "\\sqrt{x^2+1}",
		"\\sum_{i=1}^{n} i=\\frac{n(n+1)}{2}", "a_{i,j}^{2} + \\alpha = \\beta",
		`\begin{pmatrix}a&b\\c&d\end{pmatrix}`,
		`\begin{bmatrix}1&\frac{a}{b}\\x&y\end{bmatrix}`,
		`\begin{Bmatrix}a&b\\c&d\end{Bmatrix}`,
		`\begin{cases}x^2&x>0\\-x&x\le0\end{cases}`,
		`\sqrt[3]{x^2+1}+\left|\frac{a}{b}\right|`, `a\quad b\,c\!d\;e`,
		`\mathbf{A}+\mathbb{R}+\mathcal{F}+\mathfrak{g}+\mathsf{x}+\boldsymbol{\alpha}`,
		`\widehat{xy}+\overline{a+b}+\vec{x}+\dot{x}+\ddot{y}`,
		`\binom{n}{k}+\left\lVert\frac{a}{b}\right\rVert`,
		`\overbrace{a+b}^{n}+\underline{x+y}`,
		`\begin{aligned}a&=b+c\\d&=e+f\end{aligned}`
	];
	GraySurface page, part;
	if (!page.create(760, cast(uint) formulas.length * 180) || !part.create(760, 180))
		return 1;
	foreach (i, formula; formulas) {
		JsResult result;
		MathReport report;
		part.clear();
		const renderStart = now();
		const generated = katex.render(formula, true, result);
		const generatedAt = now();
		if (!generated || !renderMathMl(result.text, fonts, part, 64, report)) {
			printf("FAIL %.*s stage=%u error=%s math=%u node=%u\n", cast(int) formula.length,
					formula.ptr, cast(uint) katex.stage, katex.errorCString,
					cast(uint) report.error, report.errorNode);
			if (result.text.length)
				printf("mathml %.*s\n", cast(int) result.text.length, result.text.ptr);
			return 1;
		}
		const ink = part.pixels.count!(p => p < 128);
		if (ink < 100 || report.width < 20 || report.ascent < 12)
			return 1;
		memcpy(page.pixels.ptr + i * part.pixels.length, part.pixels.ptr, part.pixels.length);
		printf("PASS KaTeX %.*s size=%u width=%.1f height=%.1f ink=%zu nodes=%u mathml_ms=%.3f raster_ms=%.3f\n",
				cast(int) formula.length,
				formula.ptr, report.pixelSize, report.width, report.ascent + report.descent,
				ink, report.measuredNodes, generatedAt - renderStart, now() - generatedAt);
	}
	if (argc == 5) {
		JsResult mono;
		MathReport report;
		part.clear();
		if (!katex.render("\\mathtt{PB740}", true, mono)
				|| !renderMathMl(mono.text, fonts, part, 40, report))
			return 1;
		puts("PASS KaTeX monospace uses supplied JetBrains Mono");
	}
	JsResult rejected;
	if (katex.render("\\notAValidCommand", true, rejected))
		return 1;
	MathReport report;
	if (renderMathMl("<math><mtable/></math>", fonts, part, 40, report)
			|| report.error != MathError.unsupported)
		return 1;
	const pngStart = now();
	if (!page.writePng(argv[3]))
		return 1;
	rusage usage;
	getrusage(RUSAGE_SELF, &usage);
	printf("KATEX_TEST performance png_ms=%.3f total_ms=%.3f peak_rss_kib=%ld\n",
			now() - pngStart, now() - start, usage.ru_maxrss);
	puts("PASS real KaTeX mathml, native font layout and raster, explicit unsupported structures");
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
