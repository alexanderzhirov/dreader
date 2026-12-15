module paint_test;
import pbengine.surface;
import pbengine.font;
import core.stdc.stdio : printf, puts;
import std.algorithm.searching : count;

private int run(int argc, char** argv)
{
	if (argc != 3) {
		puts("usage: paint_test FONT.TTF OUTPUT.png");
		return 2;
	}
	GraySurface surface;
	Font font;
	if (!surface.create(600, 320) || !font.open(argv[1], 28))
		return 1;
	surface.fillRect(16, 16, 568, 288, 220);
	surface.fillRect(20, 20, 560, 280, 255);
	TextMetrics metrics;
	if (!surface.drawText(font,
			"D BetterC · локальный рендер\nJetBrains Mono: кириллица\nHTML / CSS / SVG",
			40, 72, 560, 0, metrics))
		return 1;
	const ink = surface.pixels.count!((p) => p < 100);
	if (ink < 1000 || metrics.lines != 3 || metrics.glyphs < 30 || !surface.writePng(argv[2]))
		return 1;
	printf("PASS native D grayscale paint lines=%u glyphs=%u ink=%zu\n",
			metrics.lines, metrics.glyphs, ink);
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
