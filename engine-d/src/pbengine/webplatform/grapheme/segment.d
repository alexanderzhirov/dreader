// UAX #29 (Unicode 16.0), default extended grapheme break rules. A
// streaming cursor needs no allocation and retains only preceding context.
module pbengine.webplatform.grapheme.segment;
import pbengine.webplatform.grapheme.properties : Properties, Gcb, Incb, properties;

private bool scalarAt(const(char)[] text, ref size_t offset, out uint cp) pure nothrow @nogc @safe
{
	if (offset >= text.length)
		return false;
	const a = cast(ubyte) text[offset];
	uint n, minimum;
	if (a < 0x80) {
		n = 1;
		cp = a;
		minimum = 0;
	} else if (a >= 0xC2 && a <= 0xDF) {
		n = 2;
		cp = a & 31;
		minimum = 0x80;
	} else if (a >= 0xE0 && a <= 0xEF) {
		n = 3;
		cp = a & 15;
		minimum = 0x800;
	} else if (a >= 0xF0 && a <= 0xF4) {
		n = 4;
		cp = a & 7;
		minimum = 0x10000;
	} else
		return false;
	if (n > text.length - offset)
		return false;
	foreach (i; 1 .. n) {
		const b = cast(ubyte) text[offset + i];
		if ((b & 0xC0) != 0x80)
			return false;
		cp = (cp << 6) | (b & 63);
	}
	// QuickJS's host bridge uses UTF-8 plus preserved lone JS surrogates
	// (WTF-8). They are GCB Other and one UTF-16 unit; the original JS
	// string is sliced by offsets, so surrogate code units aren't altered.
	if (cp < minimum || cp > 0x10FFFF)
		return false;
	offset += n;
	return true;
}

private enum IndicContext : ubyte {
	none,
	consonant,
	linked
}

private struct Context {
	Properties previous;
	IndicContext indic;
	bool pictographicExtend, pictographicZwj;
	uint regionalCount;

pure nothrow @nogc @safe:
	void append(Properties p)
	{
		// GB11: remember Extended_Pictographic Extend* immediately before ZWJ.
		pictographicZwj = p.gcb == Gcb.zwj && pictographicExtend;
		pictographicExtend = p.pictographic || (p.gcb == Gcb.extend && pictographicExtend);
		// GB9c: Consonant [Extend Linker]* Linker [Extend Linker]*.
		final switch (p.incb) {
		case Incb.none:
			indic = IndicContext.none;
			break;
		case Incb.consonant:
			indic = IndicContext.consonant;
			break;
		case Incb.extend:
			break;
		case Incb.linker:
			if (indic != IndicContext.none)
				indic = IndicContext.linked;
			break;
		}
		regionalCount = p.gcb == Gcb.regionalIndicator ? regionalCount + 1 : 0;
		previous = p;
	}

	bool breaks(Properties next) const
	{
		const a = previous.gcb, b = next.gcb;
		if (a == Gcb.cr && b == Gcb.lf)
			return false; // GB3
		if (control(a) || control(b))
			return true; // GB4, GB5
		if (a == Gcb.l && (b == Gcb.l || b == Gcb.v || b == Gcb.lv || b == Gcb.lvt))
			return false; // GB6
		if ((a == Gcb.lv || a == Gcb.v) && (b == Gcb.v || b == Gcb.t))
			return false; // GB7
		if ((a == Gcb.lvt || a == Gcb.t) && b == Gcb.t)
			return false; // GB8
		if (b == Gcb.extend || b == Gcb.zwj)
			return false; // GB9
		if (b == Gcb.spacingMark)
			return false; // GB9a
		if (a == Gcb.prepend)
			return false; // GB9b
		if (indic == IndicContext.linked && next.incb == Incb.consonant)
			return false; // GB9c
		if (pictographicZwj && next.pictographic)
			return false; // GB11
		if (a == Gcb.regionalIndicator && b == Gcb.regionalIndicator && regionalCount % 2)
			return false; // GB12/13
		return true; // GB999
	}

	private static bool control(Gcb c)
	{
		return c == Gcb.control || c == Gcb.cr || c == Gcb.lf;
	}
}

struct Grapheme {
	size_t byteStart, byteEnd;
	uint utf16Start, utf16End;
}
/// Borrows the source. next() yields one extended grapheme range at a time.
/// failed distinguishes malformed input or UTF-16 index overflow from EOF.
struct GraphemeCursor {
	const(char)[] input;
	private size_t offset;
	private uint utf16;
	bool failed;
pure nothrow @nogc @safe:
	bool next(out Grapheme cluster)
	{
		if (failed || offset >= input.length)
			return false;
		cluster.byteStart = offset;
		cluster.utf16Start = utf16;
		uint cp;
		if (!scalarAt(input, offset, cp) || !advance(cp)) {
			failed = true;
			return false;
		}
		Context context;
		context.append(properties(cp));
		while (offset < input.length) {
			auto lookahead = offset;
			if (!scalarAt(input, lookahead, cp)) {
				failed = true;
				return false;
			}
			const prop = properties(cp);
			if (context.breaks(prop))
				break;
			offset = lookahead;
			if (!advance(cp)) {
				failed = true;
				return false;
			}
			context.append(prop);
		}
		cluster.byteEnd = offset;
		cluster.utf16End = utf16;
		return true;
	}

	private bool advance(uint c)
	{
		const units = c > 0xFFFF ? 2u : 1u;
		if (utf16 > uint.max - units)
			return false;
		utf16 += units;
		return true;
	}
}
