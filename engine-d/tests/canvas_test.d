module canvas_test;

import pbengine.canvas;
import pbengine.vector : Path, Point, fillPath, strokePath;
import pbengine.surface : GraySurface;
import pbengine.font : Font;
import core.stdc.stdio : printf, puts;
import std.algorithm.searching : count;

private enum double pi = 3.14159265358979323846;
private ubyte pixel(ref GraySurface s, uint x, uint y) nothrow @nogc
{
	return s.pixels[cast(size_t) y * s.width + x];
}

private bool check(bool condition, const(char)* message) nothrow @nogc
{
	if (!condition)
		printf("FAIL Canvas2D %s\n", message);
	return condition;
}

private bool pixels(ref GraySurface s, ref Canvas2D c) nothrow @nogc
{
	const double[2] dash = [6.0, 4.0];
	const double[3] odd = [2.0, 3.0, 4.0];
	const double[1] invalid = [-1.0];
	if (!check(c.fillRect(10, 10, 20, 15) && pixel(s, 10, 10) == 0 && pixel(s, 29,
			24) == 0 && pixel(s, 30, 24) == 255 && pixel(s, 9, 10) == 255, "integer rect"))
		return false;
	if (!check(c.setGlobalAlpha(0.5) && c.fillRect(40, 10, 10, 10) && pixel(s,
			41, 11) == 127 && c.clearRect(10, 10, 2, 2) && pixel(s, 10,
			10) == 255 && pixel(s, 12, 10) == 0 && c.setGlobalAlpha(1), "alpha and clear"))
		return false;

	s.clear();
	if (!check(c.beginPath() && c.rect(5, 5, 70, 70) && c.rect(20, 20, 40, 40)
			&& c.fill(FillRule.evenOdd) && pixel(s, 10, 10) == 0 && pixel(s, 40,
			40) == 255, "evenodd"))
		return false;
	if (!check(c.fill() && pixel(s, 40, 40) == 0, "nonzero"))
		return false;

	s.clear();
	if (!check(c.save() && c.beginPath() && c.rect(10, 10, 20, 20) && c.clip()
			&& c.save() && c.beginPath() && c.rect(20, 20, 20, 20) && c.clip()
			&& c.fillRect(0, 0, 80, 80) && pixel(s, 25, 25) == 0 && pixel(s, 15,
			15) == 255 && c.restore() && c.fillRect(10, 10, 10, 10) && pixel(s,
			15, 15) == 0 && pixel(s, 35, 35) == 255 && c.restore()
			&& c.fillRect(35, 35, 5, 5) && pixel(s, 35, 35) == 0 && c.restore(),
			"clip intersection and stack"))
		return false;

	s.clear();
	if (!check(c.save() && c.translate(10, 20) && c.scale(2, 3)
			&& c.beginPath() && c.rect(2, 3, 4, 5) && c.restore() && c.fill()
			&& pixel(s, 14, 29) == 0 && pixel(s, 21, 43) == 0 && pixel(s, 22,
			43) == 255 && pixel(s, 13, 29) == 255,
			"transform at path construction; path not on save stack"))
		return false;

	s.clear();
	if (!check(c.beginPath() && c.moveTo(10, 20) && c.lineTo(60, 20)
			&& c.setLineWidth(6) && c.stroke() && pixel(s, 10, 17) == 0 && pixel(s,
			59, 22) == 0 && pixel(s, 9, 20) == 255 && pixel(s, 60, 20) == 255
			&& pixel(s, 20, 16) == 255, "butt stroke"))
		return false;
	if (!check(c.setLineCap(LineCap.square) && c.stroke() && pixel(s, 7,
			20) == 0 && pixel(s, 62, 20) == 0 && pixel(s, 6, 20) == 255, "square cap"))
		return false;
	s.clear();
	if (!check(c.setLineCap(LineCap.round) && c.stroke() && pixel(s, 8, 20) == 0
			&& pixel(s, 6, 20) == 255, "round cap"))
		return false;
	s.clear();
	if (!check(c.setLineCap(LineCap.butt) && c.setLineWidth(2)
			&& c.setLineDash(dash[]) && c.stroke() && pixel(s, 12, 20) == 0
			&& pixel(s, 17, 20) == 255 && pixel(s, 22, 20) == 0
			&& c.setLineDashOffset(6) && c.stroke() && pixel(s, 11, 20) == 0
			&& pixel(s, 18, 20) == 0, "stroke dash and offset"))
		return false;
	if (!check(c.setLineDash(odd[]) && c.lineDash.length == 6
			&& c.lineDash[3] == 2 && c.setLineDash(null), "odd dash repeated"))
		return false;

	// Nonuniform transforms apply correctly to stroke widths.
	s.clear();
	if (!check(c.setLineWidth(6) && c.save() && c.scale(2, 1) && c.beginPath()
			&& c.moveTo(20, 10) && c.lineTo(20, 60) && c.stroke() && c.restore()
			&& pixel(s, 34, 30) == 0 && pixel(s, 45, 30) == 0 && pixel(s, 33,
			30) == 255 && pixel(s, 46, 30) == 255, "transformed stroke width"))
		return false;

	s.clear();
	if (!check(c.beginPath() && c.arc(40, 40, 20, 0, 2 * pi) && c.fill()
			&& pixel(s, 40, 40) == 0 && pixel(s, 40, 23) == 0 && pixel(s, 10,
			40) == 255 && pixel(s, 21, 21) == 255, "arc fill"))
		return false;
	s.clear();
	if (!check(c.beginPath() && c.moveTo(10, 10) && c.arcTo(60, 10, 60, 60,
			10) && c.lineTo(60, 60) && c.setLineWidth(4) && c.stroke() && pixel(s,
			20, 10) == 0 && pixel(s, 60, 30) == 0 && pixel(s, 60, 10) == 255, "arcTo tangent"))
		return false;

	s.clear();
	if (!check(c.beginPath() && c.moveTo(5, 40) && c.quadraticCurveTo(30, 0, 55,
			40) && c.bezierCurveTo(55, 65, 5, 65, 5, 40) && c.closePath()
			&& c.fill() && pixel(s, 30, 40) == 0 && pixel(s, 3, 3) == 255, "quadratic/cubic fill"))
		return false;

	// Invalid requests cannot be mistaken for successful drawing.
	return check(!c.setLineWidth(-1)
			&& c.lastError == CanvasError.invalidArgument && !c.arc(10, 10, -4,
				0, 2) && c.lastError == CanvasError.geometry && !c.setLineDash(invalid[])
			&& c.lastError == CanvasError.invalidArgument && c.setLineWidth(1)
			&& c.lastError == CanvasError.none, "explicit failures");
}

private bool gradients(ref GraySurface s, ref Canvas2D c) nothrow @nogc
{
	CanvasGradient linear, radial, blank;
	s.clear();
	if (!check(c.createLinearGradient(10, 0, 30, 0, linear)
			&& c.setFillGradient(linear) && linear.addColorStop(1, 255)
			&& linear.addColorStop(0, 0) && c.fillRect(0, 0, 40, 10) && pixel(s,
			0, 5) == 0 && pixel(s, 19, 5) == 121 && pixel(s, 39, 5) == 255,
			"linear gradient clamps and interpolates out-of-order stops"))
		return false;
	// Saved states retain the same live gradient object. Editing a stop
	// after assignment affects future draws; clearing the handle is safe.
	if (!check(c.save() && c.setFillStyle(10) && linear.addColorStop(0.5, 200)
			&& c.restore() && c.fillGradientIdentity is linear.identity
			&& c.fillRect(0, 10, 40, 10) && pixel(s, 19, 15) == 190 && pixel(s,
			20, 15) == 203, "gradient live identity and state restore"))
		return false;
	linear.clear();
	if (!check(c.fillRect(0, 20, 40, 10) && pixel(s, 19, 25) == 190,
			"gradient retained after handle disposal"))
		return false;
	if (!check(c.createLinearGradient(0, 0, 10, 0, linear)
			&& linear.addColorStop(0, 0, 0) && linear.addColorStop(1, 0, 255)
			&& c.setFillGradient(linear) && c.save() && c.translate(40, 0)
			&& c.scale(2, 1) && c.fillRect(0, 0, 10, 10) && c.restore()
			&& pixel(s, 40, 5) == 249 && pixel(s, 50, 5) == 121 && pixel(s, 59,
			5) == 6, "gradient drawing transform and alpha interpolation"))
		return false;
	s.clear();
	if (!check(c.createRadialGradient(40, 40, 0, 40, 40, 20, radial)
			&& radial.addColorStop(0, 0) && radial.addColorStop(1, 255)
			&& c.setFillGradient(radial) && c.fillRect(0, 0, 90, 90) && pixel(s,
			40, 40) == 9 && pixel(s, 50, 40) == 134 && pixel(s, 80, 80) == 255,
			"radial concentric interpolation"))
		return false;
	s.clear(77);
	if (!check(c.createLinearGradient(0, 0, 50, 0, blank)
			&& c.setFillGradient(blank) && c.fillRect(0, 0, 80, 80) && pixel(s,
			20, 20) == 77 && !blank.addColorStop(-1, 0),
			"empty gradient transparent and invalid stop rejected"))
		return false;
	s.clear();
	if (!check(c.createLinearGradient(0, 0, 40, 0, linear)
			&& linear.addColorStop(0, 0) && linear.addColorStop(0.5, 0)
			&& linear.addColorStop(0.5, 255) && linear.addColorStop(1, 255)
			&& c.setStrokeGradient(linear) && c.setLineWidth(4) && c.save()
			&& c.beginPath() && c.rect(0, 0, 30, 40) && c.clip()
			&& c.beginPath() && c.moveTo(0, 20) && c.lineTo(80, 20)
			&& c.stroke() && c.restore() && pixel(s, 10, 20) == 0 && pixel(s, 25,
			20) == 255 && pixel(s, 10, 17) == 255, "hard stops, gradient stroke and clipping"))
		return false;
	return check(c.setFillStyle(0) && c.setStrokeStyle(0), "release gradient state");
}
// Differential comparison against the existing scan converter: add one
// collinear horizontal corner to the reference path (five points), forcing
// the generic path while preserving the exact rectangle and winding.
private bool rectangleCoverageEquivalence() nothrow @nogc
{
	GraySurface fast, reference;
	if (!fast.create(53, 47) || !reference.create(53, 47))
		return false;
	ubyte[53 * 47] coverage;
	foreach (i, ref v; coverage)
		v = cast(ubyte)((i * 37 + 11) & 255);
	double[6] origin = [-20.125, -0.1, 0, 2.125, 10.5, 50.25];
	double[6] sizes = [0, 0.1, 0.6, 1, 10.25, 80.75];
	foreach (x; origin)
		foreach (y; origin)
			foreach (w; sizes)
				foreach (h; sizes) {
					Path a, b;
					if (!a.moveTo(Point(x, y)) || !a.lineTo(Point(x + w, y))
							|| !a.lineTo(Point(x + w, y + h)) || !a.lineTo(Point(x,
								y + h)) || !a.close() || !b.moveTo(Point(x,
								y)) || !b.lineTo(Point(x + w * 0.5, y))
							|| !b.lineTo(Point(x + w, y)) || !b.lineTo(Point(x + w,
								y + h)) || !b.lineTo(Point(x, y + h)) || !b.close())
						return false;
					foreach (alpha; [cast(ubyte) 127, cast(ubyte) 255])
						foreach (clipped; [false, true]) {
							fast.clear(131);
							reference.clear(131);
							auto clip = clipped ? coverage[] : null;
							if (!fillPath(fast, a, 37, alpha, FillRule.nonzero,
									clip) || !fillPath(reference, b, 37, alpha, FillRule.nonzero,
									clip) || fast.pixels() != reference.pixels())
								return check(false, "rectangle scanline equivalence");
						}
				}
	return true;
}

private int run(int argc, char** argv)
{
	if (argc != 4) {
		puts("usage: canvas_test REGULAR.ttf JETBRAINS.ttf OUTPUT.png");
		return 2;
	}
	if (!rectangleCoverageEquivalence())
		return 1;
	GraySurface s;
	Canvas2D c;
	if (!s.create(90, 90) || !c.initialize(s) || !pixels(s, c) || !gradients(s, c))
		return 1;
	c.dispose();
	if (!s.create(650, 420))
		return 1;
	Font regular, mono;
	if (!regular.open(argv[1], 34) || !mono.open(argv[2], 24)
			|| !c.initialize(s, &regular, &mono))
		return 1;
	CanvasTextMetrics m;
	if (!check(c.setFontSize(34) && c.measureText("Схема / Canvas2D", m)
			&& m.width > 200 && m.glyphs == 16 && c.fillText("Схема / Canvas2D",
			20, 45), "Cyrillic glyph metrics and paint")) {
		printf("width=%.2f glyphs=%zu\n", m.width, m.glyphs);
		return 1;
	}
	if (!check(s.pixels[0 .. 650 * 60].count!((p) => p < 128) > 500, "actual font ink"))
		return 1;
	CanvasTextMetrics styled;
	if (!check(c.setFont(34.5, 700, FontSlant.italic, false)
			&& c.measureText("Схема / Canvas2D", styled) && styled.width > m.width
			&& styled.fontBoundingBoxAscent > 0 && c.setFont(34, 400, FontSlant.normal,
			false), "fractional pixels and actual synthetic font metrics"))
		return 1;
	const double[2] connector = [9.0, 5.0];
	// Real primitive composition: transformed ellipse, dashed connector,
	// clipped fill and labeled box, not a copied image or rendered HTML.
	if (!c.setFillStyle(220) || !c.fillRect(20, 90, 250, 130)
			|| !c.setStrokeStyle(0) || !c.setLineWidth(3) || !c.strokeRect(20,
				90, 250, 130) || !c.setFillStyle(0) || !c.setFontSize(27)
			|| !c.setMonospace(true) || !c.fillText("PATH → PNG", 42, 158)
			|| !c.save() || !c.translate(470, 152) || !c.rotate(0.1)
			|| !c.beginPath() || !c.ellipse(0, 0, 130, 62, 0, 0, 2 * pi)
			|| !c.setFillStyle(195) || !c.fill() || !c.stroke()
			|| !c.restore() || !c.setStrokeStyle(0)
			|| !c.setLineDash(connector[]) || !c.beginPath() || !c.moveTo(270,
				152) || !c.lineTo(338, 152) || !c.stroke()
			|| !c.setLineDash(null) || !c.setFontSize(25)
			|| !c.setMonospace(false) || !c.setFillStyle(0)
			|| !c.setTextAlign(TextAlign.center) || !c.fillText("Контур",
				470, 158) || !c.setTextAlign(TextAlign.start) || !c.save()
			|| !c.beginPath() || !c.arc(100, 320, 65, 0, 2 * pi) || !c.clip()
			|| !c.setFillStyle(130) || !c.fillRect(0, 270, 200, 100)
			|| !c.restore() || !c.beginPath() || !c.arc(100, 320, 65, 0,
				2 * pi) || !c.stroke() || !c.setFontSize(27) || !c.setFillStyle(0)
			|| !c.fillText("Клипирование, кривые, текст",
				192, 320) || !s.writePng(argv[3])) {
		printf("FAIL Canvas demonstration error=%u\n", cast(uint) c.lastError);
		return 1;
	}
	puts("PASS Canvas2D rect/path/alpha/transform/stroke/dash/clip/arcs/gradient/text PNG");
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
