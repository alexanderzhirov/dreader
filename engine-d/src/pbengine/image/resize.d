// Grayscale area resampling. Integer rational overlap weights average all
// contributing source pixels; no thin-line nearest-neighbor alias dropout.
module pbengine.image.resize;

import pbengine.surface : GraySurface;
import std.algorithm.comparison : min, max;

package bool resizeGray(const ref GraySurface source, ref GraySurface output, uint width,
		uint height) nothrow @nogc
{
	if (!source.valid || &source is &output || !output.create(width, height))
		return false;
	const sw = source.width, sh = source.height;
	const ulong denominator = cast(ulong) sw * sh;
	foreach (y; 0 .. height) {
		const y0 = cast(ulong) y * sh, y1 = cast(ulong)(y + 1) * sh;
		const sy0 = cast(uint)(y0 / height), sy1 = cast(uint)((y1 + height - 1) / height);
		foreach (x; 0 .. width) {
			const x0 = cast(ulong) x * sw, x1 = cast(ulong)(x + 1) * sw;
			const sx0 = cast(uint)(x0 / width), sx1 = cast(uint)((x1 + width - 1) / width);
			ulong sum;
			foreach (sy; sy0 .. sy1) {
				const wy = min(y1, cast(ulong)(sy + 1) * height) - max(y0, cast(ulong) sy * height);
				foreach (sx; sx0 .. sx1) {
					const wx = min(x1, cast(ulong)(sx + 1) * width) - max(x0, cast(ulong) sx * width);
					sum += source.pixels[cast(size_t) sy * sw + sx] * wx * wy;
				}
			}
			output.pixels[cast(size_t) y * width + x] = cast(ubyte)(
					(sum + denominator / 2) / denominator);
		}
	}
	return true;
}
