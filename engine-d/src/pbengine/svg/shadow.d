// CSS `filter: drop-shadow()` for SVG elements: the element's alpha mask,
// blurred (three box passes approximate the Gaussian with sigma = radius/2),
// offset and tinted, painted under the element. Only a single drop-shadow
// function is supported; other filters stay diagnosed as unsupported.
module pbengine.svg.shadow;

import pbengine.surface : GraySurface;
import pbengine.svg.colors : Paint, color;
import pbengine.svg.numbers : lengthValue, trimmed;
import core.stdc.math : sqrt, floor;
import std.algorithm.comparison : min, max;

package:
nothrow:

struct DropShadow {
	bool present;
	double x = 0, y = 0, blur = 0; // user units
	Paint paint;
}

/// `drop-shadow(<length>{2,3} <color>?)` with the color before or after the
/// lengths (currentColor when absent). False for anything else.
bool parseDropShadow(const(char)[] value, Paint currentColor, double fontSize, out DropShadow shadow)
{
	value = trimmed(value);
	enum head = "drop-shadow(";
	if (value.length <= head.length || value[0 .. head.length] != head || value[$ - 1] != ')')
		return false;
	auto inner = value[head.length .. $ - 1];
	double[3] lengths;
	size_t count;
	bool hasColor;
	Paint paint = currentColor;
	// Tokens at parenthesis depth zero; a color function keeps its spaces.
	size_t i;
	while (i < inner.length) {
		while (i < inner.length && (inner[i] == ' ' || inner[i] == '\t' || inner[i] == '\n'))
			++i;
		if (i == inner.length)
			break;
		const start = i;
		int depth;
		while (i < inner.length && (depth > 0 || (inner[i] != ' '
				&& inner[i] != '\t' && inner[i] != '\n'))) {
			if (inner[i] == '(')
				++depth;
			else if (inner[i] == ')' && --depth < 0)
				return false;
			++i;
		}
		const token = inner[start .. i];
		double n;
		if (lengthValue(token, fontSize, -1, n)) {
			if (count == lengths.length)
				return false;
			lengths[count++] = n;
		} else {
			if (hasColor || !color(token, currentColor, paint) || !paint.visible)
				return false;
			hasColor = true;
		}
	}
	if (count < 2 || (count == 3 && lengths[2] < 0))
		return false;
	shadow = DropShadow(true, lengths[0], lengths[1], count == 3 ? lengths[2] : 0, paint);
	return true;
}

/// Three horizontal and vertical box passes over an 8-bit coverage mask.
void blurMask(ubyte[] mask, uint width, uint height, double sigma)
{
	if (!(sigma > 0.35) || !width || !height)
		return;
	const ideal = sqrt(12 * sigma * sigma / 3 + 1);
	const radius = cast(int) floor((ideal - 1) / 2 + 0.5);
	if (radius < 1)
		return;
	auto line = new uint[max(width, height)];
	void pass(size_t first, size_t step, uint length)
	{
		foreach (k; 0 .. length)
			line[k] = mask[first + k * step];
		uint sum;
		foreach (k; 0 .. min(cast(uint) radius, length))
			sum += line[k];
		foreach (k; 0 .. length) {
			if (k + radius < length)
				sum += line[k + radius];
			if (k > radius)
				sum -= line[k - radius - 1];
			mask[first + k * step] = cast(ubyte)((sum + radius) / (2 * radius + 1));
		}
	}

	foreach (round; 0 .. 3) {
		foreach (y; 0 .. height)
			pass(cast(size_t) y * width, 1, width);
		foreach (x; 0 .. width)
			pass(x, width, height);
	}
}

/// Paints `coverage` (w×h, canvas origin `left`/`top`) as the shadow color
/// into `target`, honoring its integer origin and an optional clip mask.
void compositeShadow(ref GraySurface target, const(ubyte)[] coverage, uint width,
		uint height, long left, long top, Paint paint, const(ubyte)[] clip)
{
	foreach (y; 0 .. height) {
		const ty = top + y - target.originY;
		if (ty < 0 || ty >= target.height)
			continue;
		foreach (x; 0 .. width) {
			const tx = left + x - target.originX;
			if (tx < 0 || tx >= target.width)
				continue;
			uint a = (coverage[cast(size_t) y * width + x] * cast(uint) paint.alpha + 127) / 255;
			if (clip.length)
				a = (a * clip[cast(size_t) ty * target.width + cast(size_t) tx] + 127) / 255;
			if (a)
				target.blend(cast(int) tx, cast(int) ty, paint.shade, cast(ubyte) a);
		}
	}
}

unittest {
	DropShadow s;
	Paint black;
	assert(parseDropShadow("drop-shadow(1px 2px 2px rgba(185,185,185,1))", black, 16, s));
	assert(s.present && s.x == 1 && s.y == 2 && s.blur == 2 && s.paint.shade > 150);
	assert(parseDropShadow("drop-shadow(rgb(0 0 0 / 0.4) 3px 5px 2px)", black,
			16, s) && s.paint.alpha == 102);
	assert(parseDropShadow("drop-shadow(0 0)", black, 16, s) && s.blur == 0);
	assert(!parseDropShadow("blur(2px)", black, 16, s)
			&& !parseDropShadow("drop-shadow(1px)", black, 16, s));
	assert(!parseDropShadow("drop-shadow(1px 2px) blur(1px)", black, 16, s));
	ubyte[25] mask;
	mask[12] = 255;
	blurMask(mask[], 5, 5, 1.0);
	assert(mask[12] < 255 && mask[12] > mask[11] && mask[11] > 0 && mask[0] <= mask[11]);
}
