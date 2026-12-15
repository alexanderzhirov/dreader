// Stroke dash lengths are measured in local SVG user units, before transforms.
module pbengine.svg.dashes;
import pbengine.vector : Path, Point, length;
import pbengine.svg.style : Style;
import core.stdc.math : fmod;
import std.algorithm.comparison : min;

package bool dashedPath(const ref Path source, const ref Style s, ref Path destination) nothrow @nogc
{
	if (!s.dashCount)
		return false;
	double total = 0;
	foreach (v; s.dash[0 .. s.dashCount])
		total += v;
	if (!(total > 0))
		return false;
	foreach (c; source.contours) {
		auto ps = source.points[c.first .. c.first + c.count];
		if (ps.length < 2)
			continue;
		auto offset = fmod(s.dashOffset, total);
		if (offset < 0)
			offset += total;
		size_t dashIndex;
		double remaining = s.dash[0];
		while (remaining <= offset) {
			offset -= remaining;
			dashIndex = (dashIndex + 1) % s.dashCount;
			remaining = s.dash[dashIndex];
		}
		remaining -= offset;
		bool active;
		auto segmentCount = ps.length - 1 + (c.closed ? 1 : 0);
		size_t operations;
		foreach (i; 0 .. segmentCount) {
			auto p = ps[i], q = ps[(i + 1) % ps.length], direction = q - p;
			auto len = length(direction);
			if (len <= 1e-12)
				continue;
			direction = direction / len;
			double position = 0;
			while (position < len) {
				if (++operations > 262144)
					return false;
				const take = min(remaining, len - position);
				if (dashIndex % 2 == 0 && take > 1e-12) {
					if (!active && !destination.moveTo(p + direction * position))
						return false;
					if (!destination.lineTo(p + direction * (position + take)))
						return false;
					active = true;
				}
				position += take;
				remaining -= take;
				if (remaining <= 1e-12) {
					do {
						dashIndex = (dashIndex + 1) % s.dashCount;
						remaining = s.dash[dashIndex];
					}
					while (remaining <= 0);
					if (dashIndex % 2 != 0)
						active = false;
				}
			}
		}
	}
	return true;
}
