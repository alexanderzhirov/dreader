// Independent Unicode 16.0 grapheme property lookup.
module pbengine.webplatform.grapheme.properties;
import pbengine.webplatform.grapheme.unicode16 : ranges;

package:
enum Gcb : ubyte {
	other,
	cr,
	lf,
	control,
	extend,
	zwj,
	regionalIndicator,
	prepend,
	spacingMark,
	l,
	v,
	t,
	lv,
	lvt
}

enum Incb : ubyte {
	none,
	consonant,
	extend,
	linker
}

struct Properties {
	Gcb gcb;
	Incb incb;
	bool pictographic;
}

pure nothrow @nogc @safe:
Properties properties(uint scalar)
{
	ubyte bits;
	size_t lo = 0, hi = ranges.length;
	while (lo < hi) {
		const mid = lo + (hi - lo) / 2;
		const ref range = ranges[mid];
		if (scalar < range.first)
			hi = mid;
		else if (scalar > range.last)
			lo = mid + 1;
		else {
			bits = range.bits;
			break;
		}
	}
	Gcb gcb = cast(Gcb)(bits & 0x0f);
	if (scalar >= 0xAC00 && scalar <= 0xD7A3)
		gcb = (scalar - 0xAC00) % 28 == 0 ? Gcb.lv : Gcb.lvt;
	return Properties(gcb, cast(Incb)((bits >> 5) & 3), (bits & 0x10) != 0);
}
