/// Unicode label case folding, including multi-codepoint expansions.
module reader.markdown.native.casefold;

import reader.markdown.native.casefold_data : foldRanges, foldExpansions;

package(reader.markdown):
@nogc nothrow:

size_t foldCodepoint(uint cp, ref uint[3] output) pure @safe
{
	size_t lo, hi = foldRanges.length;
	while (lo < hi) {
		const mid = lo + (hi - lo) / 2;
		const r = foldRanges[mid];
		if (cp < r.first)
			hi = mid;
		else if (cp > r.last)
			lo = mid + 1;
		else {
			output[0] = cast(uint)(cast(int) cp + r.delta);
			return 1;
		}
	}
	lo = 0;
	hi = foldExpansions.length;
	while (lo < hi) {
		const mid = lo + (hi - lo) / 2;
		const r = foldExpansions[mid];
		if (cp < r.codepoint)
			hi = mid;
		else if (cp > r.codepoint)
			lo = mid + 1;
		else {
			output[] = r.result[];
			return r.result[2] ? 3 : 2;
		}
	}
	output[0] = cp;
	return 1;
}
