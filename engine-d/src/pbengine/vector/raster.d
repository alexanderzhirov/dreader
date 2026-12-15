// Scanline path filling, fractional horizontal coverage and four subrows.
module pbengine.vector.raster;

import pbengine.vector.path : Path;
import pbengine.vector.geometry : Point;
import pbengine.surface : GraySurface;
import pbengine.vector.raster_rect : fillAxisRect, rasterSubRows;
import core.stdc.math : floor, ceil;
import core.stdc.stdlib : malloc, free, qsort;
import std.algorithm.comparison : min, max;

enum FillRule : ubyte {
	nonzero,
	evenOdd
}

private alias subRows = rasterSubRows;
private enum ulong maxEdgeTests = 150_000_000;
private struct Edge {
	double x, y0, y1, slope;
	int winding;
}

private struct Crossing {
	double x;
	int winding;
}

private extern (C) int compareEdgeTop(const(void)* a, const(void)* b) nothrow @nogc
{
	const x = cast(const(Edge)*) a, y = cast(const(Edge)*) b;
	return x.y0 < y.y0 ? -1 : x.y0 > y.y0 ? 1 : 0;
}

private extern (C) int compareCrossing(const(void)* a, const(void)* b) nothrow @nogc
{
	const x = cast(const(Crossing)*) a, y = cast(const(Crossing)*) b;
	return x.x < y.x ? -1 : x.x > y.x ? 1 : 0;
}

private nothrow @nogc void cover(double[] row, double begin, double end)
{
	begin = max(0.0, begin);
	end = min(cast(double) row.length, end);
	if (end <= begin)
		return;
	const left = cast(size_t) floor(begin), right = cast(size_t) ceil(end);
	foreach (x; left .. right)
		row[x] += min(end, cast(double)(x + 1)) - max(begin, cast(double) x);
}

// The clip slice, if present, contains per-pixel coverage (0..255) in
// target order. All contours are implicitly closed for fill. The path is in
// canvas coordinates: scan rows and crossings are computed there and the
// target's integer origin is subtracted last, so a window paints exactly
// the pixels of the same canvas area in any other window.
bool fillPath(ref GraySurface target, const ref Path path, ubyte shade = 0,
		ubyte alpha = 255, FillRule rule = FillRule.nonzero, const(ubyte)[] clip = null) nothrow @nogc
{
	if (!target.valid || rule > FillRule.evenOdd || (clip.length
			&& clip.length != target.pixels.length))
		return false;
	const ox = target.originX, oy = target.originY;
	if (!alpha || !path.points.length)
		return true;
	if (fillAxisRect(target, path, shade, alpha, clip))
		return true;
	auto edges = cast(Edge*) malloc(path.points.length * Edge.sizeof);
	auto crossings = cast(Crossing*) malloc(path.points.length * Crossing.sizeof);
	auto row = cast(double*) malloc(target.width * double.sizeof);
	auto active = cast(size_t*) malloc(path.points.length * size_t.sizeof);
	scope (exit) {
		free(edges);
		free(crossings);
		free(row);
		free(active);
	}
	if (edges is null || crossings is null || row is null || active is null)
		return false;
	size_t edgeCount;
	double yMin = double.infinity, yMax = -double.infinity;
	double xMin = double.infinity, xMax = -double.infinity;
	foreach (c; path.contours) {
		if (c.count < 3)
			continue;
		auto ps = path.points[c.first .. c.first + c.count];
		Point last = ps[$ - 1];
		foreach (p; ps) {
			if (last.y != p.y) {
				const up = last.y < p.y;
				const a = up ? last : p, b = up ? p : last;
				if (a.y < cast(double) oy + target.height && b.y > oy) {
					edges[edgeCount++] = Edge(a.x, a.y, b.y, (b.x - a.x) / (b.y - a.y), up ? 1 : -1);
					yMin = min(yMin, a.y);
					yMax = max(yMax, b.y);
					xMin = min(xMin, min(a.x, b.x));
					xMax = max(xMax, max(a.x, b.x));
				}
			}
			last = p;
		}
	}
	if (!edgeCount)
		return true;
	// Canvas rows of the target.
	const first = cast(long) max(cast(double) oy, floor(yMin)),
		end = cast(long) min(cast(double) oy + target.height, ceil(yMax));
	if (first >= end)
		return true;
	// Every crossing lies within the edges' horizontal extent; one spare
	// pixel each side absorbs interpolation rounding. Only these columns
	// are cleared and blended, and a path beside the target costs nothing.
	// Clamp in floating point first: a path left of the target has a
	// negative extent, which must never be converted to an index.
	const width = cast(double) target.width;
	const lo = cast(size_t) min(width, max(0.0, floor(xMin) - 1 - ox)),
		hi = cast(size_t) min(width, max(0.0, ceil(xMax) + 1 - ox));
	if (lo >= hi)
		return true;
	if (cast(ulong)(end - first) * subRows * edgeCount > maxEdgeTests)
		return false;
	// Active edge list: sample rows only test edges spanning them. The
	// crossings are the same set from the same formula; their order before
	// the x sort only differs for equal x, which forms zero-width spans, so
	// coverage is bit-identical to testing every edge on every sample row.
	qsort(edges, edgeCount, Edge.sizeof, &compareEdgeTop);
	size_t nextEdge, activeCount;
	foreach (canvasY; first .. end) {
		const y = cast(uint)(canvasY - oy);
		row[lo .. hi] = 0;
		foreach (sample; 0 .. subRows) {
			const scanY = canvasY + (sample + 0.5) / subRows;
			size_t kept;
			foreach (k; active[0 .. activeCount])
				if (scanY < edges[k].y1)
					active[kept++] = k;
			activeCount = kept;
			for (; nextEdge < edgeCount && edges[nextEdge].y0 <= scanY; ++nextEdge)
				if (scanY < edges[nextEdge].y1)
					active[activeCount++] = nextEdge;
			size_t n;
			foreach (k; active[0 .. activeCount]) {
				const e = edges[k];
				crossings[n++] = Crossing(e.x + (scanY - e.y0) * e.slope, e.winding);
			}
			if (n < 2)
				continue;
			qsort(crossings, n, Crossing.sizeof, &compareCrossing);
			int winding = 0;
			double previous = crossings[0].x;
			foreach (c; crossings[0 .. n]) {
				if ((rule == FillRule.nonzero ? winding != 0 : (winding % 2) != 0))
					cover(row[0 .. target.width], previous - ox, c.x - ox);
				winding += c.winding;
				previous = c.x;
			}
		}
		auto pixels = target.pixels[cast(size_t) y * target.width .. cast(
					size_t)(y + 1) * target.width];
		foreach (x; lo .. hi) {
			const coverage = row[x];
			if (coverage <= 0)
				continue;
			uint opacity = cast(uint)(min(1.0, coverage / subRows) * alpha + 0.5);
			if (clip.length)
				opacity = (opacity * clip[cast(size_t) y * target.width + x] + 127) / 255;
			pixels[x] = cast(ubyte)((shade * opacity + pixels[x] * (255 - opacity) + 127) / 255);
		}
	}
	return true;
}

unittest {
	import pbengine.vector.path : Path;
	import pbengine.vector.geometry : Point;

	static void polygon(ref Path p, const Point[] points)
	{
		p.clear();
		foreach (i, q; points) {
			if (i)
				p.lineTo(q);
			else
				p.moveTo(q);
		}
		p.close();
	}

	GraySurface s;
	assert(s.create(40, 20));
	Path p;
	// Entirely left or right of the target: nothing changes, no index
	// is formed from the negative extent.
	foreach (shape; [
			[Point(-90, 1), Point(-30, 3), Point(-60, 18)],
			[Point(45, 1), Point(90, 9), Point(60, 18)]
		]) {
		s.clear();
		polygon(p, shape);
		assert(fillPath(s, p));
		foreach (px; s.pixels)
			assert(px == 255);
	}
	// Straddling the left edge: only the covered columns are inked.
	s.clear();
	polygon(p, [Point(-50, 2), Point(10, 2), Point(10, 12), Point(-50, 12)]);
	assert(fillPath(s, p));
	assert(s.pixels[5 * 40 + 0] == 0 && s.pixels[5 * 40 + 9] == 0 && s.pixels[5 * 40 + 10] == 255);
	// A slanted shape is pixel-identical on a wider target: the column
	// window never changes coverage.
	GraySurface wide;
	assert(wide.create(400, 20));
	const tri = [Point(3.3, 0.5), Point(37.7, 7.25), Point(11.1, 19.6)];
	s.clear();
	wide.clear();
	polygon(p, tri);
	assert(fillPath(s, p, 30, 200) && fillPath(wide, p, 30, 200));
	foreach (y; 0 .. 20)
		assert(s.pixels[y * 40 .. y * 40 + 40] == wide.pixels[y * 400 .. y * 400 + 40]);
}

unittest {
	// The active edge list is bit-identical to the original scan converter
	// that tested every edge on every sample row (kept here as reference).
	import pbengine.vector.path : Path;
	import pbengine.vector.geometry : Point;
	import core.stdc.math : sin, cos;

	static void reference(ref GraySurface target, const ref Path path, ubyte shade,
			ubyte alpha, FillRule rule)
	{
		Edge[] edges;
		foreach (c; path.contours) {
			if (c.count < 3)
				continue;
			auto ps = path.points[c.first .. c.first + c.count];
			Point last = ps[$ - 1];
			foreach (p; ps) {
				if (last.y != p.y) {
					const up = last.y < p.y;
					const a = up ? last : p, b = up ? p : last;
					edges ~= Edge(a.x, a.y, b.y, (b.x - a.x) / (b.y - a.y), up ? 1 : -1);
				}
				last = p;
			}
		}
		auto row = new double[target.width];
		foreach (y; 0 .. target.height) {
			row[] = 0;
			foreach (sample; 0 .. subRows) {
				const scanY = y + (sample + 0.5) / subRows;
				Crossing[] crossings;
				foreach (e; edges)
					if (scanY >= e.y0 && scanY < e.y1)
						crossings ~= Crossing(e.x + (scanY - e.y0) * e.slope, e.winding);
				if (crossings.length < 2)
					continue;
				qsort(crossings.ptr, crossings.length, Crossing.sizeof, &compareCrossing);
				int winding = 0;
				double previous = crossings[0].x;
				foreach (c; crossings) {
					if (rule == FillRule.nonzero ? winding != 0 : (winding % 2) != 0)
						cover(row, previous, c.x);
					winding += c.winding;
					previous = c.x;
				}
			}
			auto pixels = target.pixels[cast(size_t) y * target.width .. cast(
						size_t)(y + 1) * target.width];
			foreach (x; 0 .. target.width) {
				if (row[x] <= 0)
					continue;
				const opacity = cast(uint)(min(1.0, row[x] / subRows) * alpha + 0.5);
				pixels[x] = cast(ubyte)((shade * opacity + pixels[x] * (255 - opacity) + 127) / 255);
			}
		}
	}

	GraySurface fast, slow;
	assert(fast.create(97, 83) && slow.create(97, 83));
	Path p;
	foreach (shape; 0 .. 6) {
		p.clear();
		// Self-intersecting stars, a ring of two contours and shapes that
		// leave the surface: many edges start and end between sample rows.
		const n = 5 + shape * 7, turns = 1 + shape % 3;
		foreach (i; 0 .. n) {
			const angle = i * turns * 2 * 3.14159265358979 / n + shape * 0.37;
			const radius = (i % 2 ? 17.3 : 41.9) + shape * 3.1;
			const q = Point(48.6 + radius * cos(angle) - shape * 9, 40.2 + radius * sin(angle) * 1.3);
			if (i)
				p.lineTo(q);
			else
				p.moveTo(q);
		}
		p.close();
		if (shape % 2) {
			foreach (i; 0 .. 13) {
				const angle = -i * 2 * 3.14159265358979 / 13;
				const q = Point(50 + 11.7 * cos(angle), 41 + 9.4 * sin(angle));
				if (i)
					p.lineTo(q);
				else
					p.moveTo(q);
			}
			p.close();
		}
		foreach (rule; [FillRule.nonzero, FillRule.evenOdd]) {
			fast.clear(200);
			slow.clear(200);
			assert(fillPath(fast, p, 17, 211, rule));
			reference(slow, p, 17, 211, rule);
			assert(fast.pixels == slow.pixels);
		}
	}
}
