// CSS attribute selector operators. Comparisons are byte-exact by default
// or ASCII-insensitive with 'i'; 's' is explicitly byte-exact. Substring
// scans and token scans charge the same cascade work budget as selectors.
module pbengine.css.attribute;
import pbengine.css.model : MatchStatus, SelectorTestKind;
import pbengine.css.syntax : whitespace;
import pbengine.dom : asciiLower;

private MatchStatus compareValues(const(char)[] a, const(char)[] b, bool insensitive, ref size_t work) pure nothrow @nogc @safe
{
	if (a.length != b.length)
		return MatchStatus.noMatch;
	foreach (i, c; a) {
		if (!work)
			return MatchStatus.limit;
		--work;
		if (insensitive ? asciiLower(c) != asciiLower(b[i]) : c != b[i])
			return MatchStatus.noMatch;
	}
	return MatchStatus.matched;
}

package MatchStatus matchAttribute(SelectorTestKind kind, const(char)[] value,
		const(char)[] expected, bool insensitive, ref size_t work) pure nothrow @nogc @safe
{
	if (kind == SelectorTestKind.attributeEquals)
		return compareValues(value, expected, insensitive, work);
	if (kind == SelectorTestKind.attributeDashMatch) {
		if (value.length == expected.length)
			return compareValues(value, expected, insensitive, work);
		if (value.length <= expected.length || value[expected.length] != '-')
			return MatchStatus.noMatch;
		return compareValues(value[0 .. expected.length], expected, insensitive, work);
	}
	// Empty needles never match whitespace-list or substring operators.
	if (!expected.length || expected.length > value.length)
		return MatchStatus.noMatch;
	if (kind == SelectorTestKind.attributePrefix)
		return compareValues(value[0 .. expected.length], expected, insensitive, work);
	if (kind == SelectorTestKind.attributeSuffix)
		return compareValues(value[$ - expected.length .. $], expected, insensitive, work);
	if (kind == SelectorTestKind.attributeSubstring) {
		foreach (i; 0 .. value.length - expected.length + 1) {
			const result = compareValues(value[i .. i + expected.length],
					expected, insensitive, work);
			if (result != MatchStatus.noMatch)
				return result;
		}
		return MatchStatus.noMatch;
	}
	if (kind == SelectorTestKind.attributeIncludes) {
		size_t begin;
		while (begin < value.length) {
			while (begin < value.length && whitespace(value[begin])) {
				if (!work)
					return MatchStatus.limit;
				--work;
				++begin;
			}
			size_t end = begin;
			while (end < value.length && !whitespace(value[end])) {
				if (!work)
					return MatchStatus.limit;
				--work;
				++end;
			}
			if (end > begin) {
				const result = compareValues(value[begin .. end], expected, insensitive, work);
				if (result != MatchStatus.noMatch)
					return result;
			}
			begin = end;
		}
		return MatchStatus.noMatch;
	}
	return MatchStatus.invalid;
}
