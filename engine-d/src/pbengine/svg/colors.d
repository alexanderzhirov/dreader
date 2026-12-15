// Small static SVG color grammar; color is converted to native grayscale.
module pbengine.svg.colors;
import pbengine.dom : asciiEqual, asciiLower;
import pbengine.svg.numbers;
import std.algorithm.comparison : min, max;
import core.stdc.math : fabs, fmod;

package:
nothrow @nogc:
struct Paint {
	ubyte shade = 0, alpha = 255;
	bool visible = true;
	uint server = 0;
}

private int hex(char c)
{
	c = asciiLower(c);
	return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
}

private double clamp(double value)
{
	return min(1.0, max(0.0, value));
}

private ubyte byteValue(double f)
{
	return cast(ubyte)(clamp(f) * 255 + 0.5);
}

private ubyte gray(double r, double g, double b)
{
	return byteValue(0.299 * r + 0.587 * g + 0.114 * b);
}

bool opacity(const(char)[] text, out double value)
{
	return (scalar(text, value, false) || percent(text, value)) && value >= 0 && value <= 1;
}

bool color(const(char)[] text, Paint fallback, out Paint outPaint)
{
	text = trimmed(text);
	outPaint = Paint.init;
	if (asciiEqual(text, "none")) {
		outPaint.visible = false;
		return true;
	}
	if (asciiEqual(text, "transparent")) {
		outPaint.alpha = 0;
		return true;
	}
	if (asciiEqual(text, "currentColor")) {
		outPaint = fallback;
		return true;
	}
	if (text.length && text[0] == '#') {
		uint[4] rgb = [0, 0, 0, 255];
		if (text.length == 4 || text.length == 5) {
			foreach (i; 1 .. text.length) {
				auto v = hex(text[i]);
				if (v < 0)
					return false;
				rgb[i - 1] = cast(uint)(17 * v);
			}
		} else if (text.length == 7 || text.length == 9) {
			foreach (i; 0 .. (text.length - 1) / 2) {
				auto hi = hex(text[1 + 2 * i]), lo = hex(text[2 + 2 * i]);
				if (hi < 0 || lo < 0)
					return false;
				rgb[i] = cast(uint)(hi * 16 + lo);
			}
		} else
			return false;
		outPaint.shade = gray(rgb[0] / 255.0, rgb[1] / 255.0, rgb[2] / 255.0);
		outPaint.alpha = cast(ubyte) rgb[3];
		return true;
	}
	// Common Mermaid fills and ordinary SVG named colors.
	static immutable names = [
		"black", "white", "grey", "gray", "silver", "red", "green", "blue",
		"yellow", "orange", "purple", "pink", "navy", "aqua", "cyan", "magenta",
		"fuchsia", "lime", "olive", "teal", "maroon", "rebeccapurple",
		"lightgray", "lightgrey", "darkgray", "darkgrey"
	];
	static immutable uint[] values = [
		0x000000, 0xffffff, 0x808080, 0x808080, 0xc0c0c0, 0xff0000, 0x008000,
		0x0000ff, 0xffff00, 0xffa500, 0x800080, 0xffc0cb, 0x000080, 0x00ffff,
		0x00ffff, 0xff00ff, 0xff00ff, 0x00ff00, 0x808000, 0x008080, 0x800000,
		0x663399, 0xd3d3d3, 0xd3d3d3, 0xa9a9a9, 0xa9a9a9
	];
	foreach (i, n; names)
		if (asciiEqual(text, n)) {
			auto v = values[i];
			outPaint.shade = gray((v >> 16) / 255.0, ((v >> 8) & 255) / 255.0, (v & 255) / 255.0);
			return true;
		}
	size_t p;
	while (p < text.length && text[p] != '(')
		++p;
	if (p == text.length || text[$ - 1] != ')')
		return false;
	auto func = trimmed(text[0 .. p]);
	const hsl = asciiEqual(func, "hsl") || asciiEqual(func, "hsla");
	const rgba = asciiEqual(func, "rgba") || asciiEqual(func, "hsla");
	if (!hsl && !asciiEqual(func, "rgb") && !asciiEqual(func, "rgba"))
		return false;
	Cursor c = Cursor(text[p + 1 .. $ - 1]);
	double[4] a = [0, 0, 0, 1];
	bool[4] percentages;
	foreach (i; 0 .. (rgba ? 4 : 3)) {
		if (!c.number(a[i]))
			return false;
		if (c.take('%')) {
			percentages[i] = true;
			a[i] /= 100;
		}
	}
	c.spaces();
	// CSS Color 4 space syntax: rgb(0 0 0 / 0.4), hsl(… / 40%).
	if (!rgba && c.take('/')) {
		c.spaces();
		if (!c.number(a[3]))
			return false;
		if (c.take('%'))
			a[3] /= 100;
		c.spaces();
	}
	if (!c.empty)
		return false;
	if (hsl) {
		if (percentages[0] || !percentages[1] || !percentages[2])
			return false;
		auto hue = fmod(a[0], 360);
		if (hue < 0)
			hue += 360;
		hue /= 60;
		auto s = clamp(a[1]), l = clamp(a[2]), chroma = (1 - fabs(2 * l - 1)) * s;
		double x = chroma * (1 - fabs(fmod(hue, 2) - 1)), m = l - chroma / 2;
		double[3] rgb = [0, 0, 0];
		if (hue < 1)
			rgb = [chroma, x, 0];
		else if (hue < 2)
			rgb = [x, chroma, 0];
		else if (hue < 3)
			rgb = [0, chroma, x];
		else if (hue < 4)
			rgb = [0, x, chroma];
		else if (hue < 5)
			rgb = [x, 0, chroma];
		else
			rgb = [chroma, 0, x];
		outPaint.shade = gray(rgb[0] + m, rgb[1] + m, rgb[2] + m);
	} else {
		foreach (i; 0 .. 3)
			if (!percentages[i])
				a[i] /= 255;
		outPaint.shade = gray(clamp(a[0]), clamp(a[1]), clamp(a[2]));
	}
	outPaint.alpha = byteValue(a[3]);
	return true;
}

ubyte combinedAlpha(Paint paint, double opacity, double shapeOpacity)
{
	return byteValue(paint.alpha / 255.0 * opacity * shapeOpacity);
}

/// Standalone CSS/SVG color parser for other native raster surfaces. A color
/// requiring SVG presentation context (none/currentColor) is not a color
/// literal and is reported unsupported.
public bool parseColor(const(char)[] text, out ubyte shade, out ubyte alpha) nothrow @nogc
{
	Paint paint;
	if (asciiEqual(trimmed(text), "currentColor") || !color(text, Paint.init,
			paint) || !paint.visible)
		return false;
	shade = paint.shade;
	alpha = paint.alpha;
	return true;
}
