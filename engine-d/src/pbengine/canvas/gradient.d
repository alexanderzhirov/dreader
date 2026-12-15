// Mutable, reference-counted native CanvasGradient and its per-paint sampler.
// Gradient coordinates are user-space; the drawing CTM is applied at paint
// time (including nonuniform scale/rotation), not at creation.
module pbengine.canvas.gradient;

import pbengine.vector : Point, Matrix, bounded;
import core.stdc.stdlib : malloc, free;
import core.stdc.math : sqrt, fabs, fmod, atan2, isfinite;
import std.algorithm.comparison : min, max;

enum GradientKind : ubyte {
	linear,
	radial,
	conic
}

enum size_t maxGradientStops = 128;
private enum double turn = 6.28318530717958647692;

private struct Stop {
	double offset = 0;
	ubyte shade, alpha;
}

package struct GradientData {
	size_t references;
	GradientKind kind;
	Point start, end;
	double r0 = 0, r1 = 0, angle = 0;
	Stop[maxGradientStops] stops;
	size_t count;

nothrow @nogc:
	void retain()
	{
		++references;
	}

	void release()
	{
		if (!--references)
			free(&this);
	}

	void color(double t, out ubyte shade, out ubyte alpha) const
	{
		shade = alpha = 0;
		if (!count || !isfinite(t))
			return;
		if (t < stops[0].offset) {
			shade = stops[0].shade;
			alpha = stops[0].alpha;
			return;
		}
		if (t >= stops[count - 1].offset) {
			shade = stops[count - 1].shade;
			alpha = stops[count - 1].alpha;
			return;
		}
		// Upper bound selects the last of identical-offset stops at that
		// point, preserving the specified hard-stop order.
		size_t low = 0, high = count;
		while (low < high) {
			const middle = low + (high - low) / 2;
			if (stops[middle].offset <= t)
				low = middle + 1;
			else
				high = middle;
		}
		const a = stops[low - 1], b = stops[low];
		const k = (t - a.offset) / (b.offset - a.offset);
		shade = cast(ubyte)(a.shade + (cast(double) b.shade - a.shade) * k + 0.5);
		alpha = cast(ubyte)(a.alpha + (cast(double) b.alpha - a.alpha) * k + 0.5);
	}
}

// The handle may be cleared at any time: contexts and saved drawing states
// retain the actual gradient object independently. Stops remain mutable.
struct CanvasGradient {
	package GradientData* data;
	@disable this(this);
	~this() nothrow @nogc
	{
		clear();
	}

nothrow @nogc:
	@property bool valid() const
	{
		return data !is null;
	}

	@property const(void)* identity() const
	{
		return cast(const(void)*) data;
	}

	@property size_t stopCount() const
	{
		return data is null ? 0 : data.count;
	}

	void clear()
	{
		if (data !is null) {
			data.release();
			data = null;
		}
	}

	bool createLinear(double x0, double y0, double x1, double y1)
	{
		return create(GradientKind.linear, Point(x0, y0), Point(x1, y1), 0, 0, 0);
	}

	bool createRadial(double x0, double y0, double r0, double x1, double y1, double r1)
	{
		return create(GradientKind.radial, Point(x0, y0), Point(x1, y1), r0, r1, 0);
	}

	bool createConic(double startAngle, double x, double y)
	{
		return create(GradientKind.conic, Point(x, y), Point.init, 0, 0, startAngle);
	}

	private bool create(GradientKind kind, Point a, Point b, double r0, double r1, double angle)
	{
		if (!a.valid || !b.valid || !(r0 >= 0 && bounded(r0)) || !(r1 >= 0
				&& bounded(r1)) || !bounded(angle))
			return false;
		auto replacement = cast(GradientData*) malloc(GradientData.sizeof);
		if (replacement is null)
			return false;
		*replacement = GradientData.init;
		replacement.references = 1;
		replacement.kind = kind;
		replacement.start = a;
		replacement.end = b;
		replacement.r0 = r0;
		replacement.r1 = r1;
		replacement.angle = angle;
		clear();
		data = replacement;
		return true;
	}

	bool addColorStop(double offset, ubyte shade, ubyte alpha = 255)
	{
		if (data is null || !(offset >= 0 && offset <= 1) || data.count == data.stops.length)
			return false;
		size_t index = data.count;
		while (index && data.stops[index - 1].offset > offset) {
			data.stops[index] = data.stops[index - 1];
			--index;
		}
		data.stops[index] = Stop(offset, shade, alpha);
		++data.count;
		return true;
	}
}

// Geometry coefficients are built once per draw. For radial gradients the
// quadratic solves the two-circle cone at the pixel and chooses the largest
// valid root, i.e. the last parametrized circle covering that point.
package struct GradientSampler {
	const(GradientData)* data;
	Matrix inverse;
	Point start, axis;
	double denominator = 0, deltaR = 0, radialA = 0;
	bool usable, deviceLinear;

nothrow @nogc:
	bool initialize(const(GradientData)* source, Matrix matrix)
	{
		data = source;
		usable = false;
		deviceLinear = false;
		if (source is null || !matrix.valid)
			return false;
		start = data.start;
		axis = data.end - data.start;
		if (!matrix.inverse(inverse)) {
			if (data.kind != GradientKind.linear)
				return true; // collapsed radial/conic
			start = matrix.apply(data.start);
			axis = matrix.apply(data.end) - start;
			if (!start.valid || !axis.valid)
				return false;
			deviceLinear = true;
		}
		denominator = axis.dot(axis);
		deltaR = data.r1 - data.r0;
		radialA = denominator - deltaR * deltaR;
		if (data.kind == GradientKind.linear)
			usable = denominator > 0;
		else if (data.kind == GradientKind.radial)
			usable = denominator > 0 || deltaR != 0;
		else
			usable = true;
		return true;
	}

	void sample(Point device, out ubyte shade, out ubyte alpha) const
	{
		shade = alpha = 0;
		if (!usable || !data.count)
			return;
		const p = (deviceLinear ? device : inverse.apply(device)) - start;
		double t = 0;
		final switch (data.kind) {
		case GradientKind.linear:
			t = p.dot(axis) / denominator;
			break;
		case GradientKind.conic:
			t = fmod(atan2(p.y, p.x) - data.angle, turn) / turn;
			if (t < 0)
				t += 1;
			break;
		case GradientKind.radial:
			if (!radialPosition(p, t))
				return;
			break;
		}
		data.color(t, shade, alpha);
	}

	private bool radialPosition(Point p, out double t) const
	{
		const a = radialA, b = -2 * (p.dot(axis) + data.r0 * deltaR), c = p.dot(
				p) - data.r0 * data.r0;
		// Scale the near-linear criterion to the coefficient magnitude.
		const epsilon = 1e-12 * max(1.0, max(denominator, deltaR * deltaR));
		if (fabs(a) <= epsilon) {
			if (b == 0)
				return false;
			t = -c / b;
			return validRoot(t);
		}
		double discriminant = b * b - 4 * a * c;
		const tolerance = 1e-12 * max(1.0, max(b * b, fabs(4 * a * c)));
		if (discriminant < 0) {
			if (discriminant < -tolerance)
				return false;
			discriminant = 0;
		}
		const root = sqrt(discriminant);
		// Avoid catastrophic cancellation on the smaller root.
		const q = -0.5 * (b + (b >= 0 ? root : -root));
		const u = q / a, v = q != 0 ? c / q : -b / (2 * a);
		const hi = max(u, v), lo = min(u, v);
		if (validRoot(hi)) {
			t = hi;
			return true;
		}
		if (validRoot(lo)) {
			t = lo;
			return true;
		}
		return false;
	}

	private bool validRoot(double t) const
	{
		return isfinite(t) && data.r0 + t * deltaR >= 0;
	}
}
