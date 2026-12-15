/// Word and line assembly: collapsed spaces, atomic shaping clusters,
/// forced wraps and the bounded per-line/per-document glyph limits.
module pbengine.layout.line_packing;

import pbengine.layout.tokens : GlyphToken;
import pbengine.layout.text : white;

/// Characters a wrapped line may end after inside a long path, URL or
/// command, when no space is near: `/usr/share/initramfs-tools/init`.
private bool breakPunctuation(dchar cp) pure nothrow @safe @nogc
{
	switch (cp) {
	case '/', '\\', '-', '.', '_', ',', ';', ':', '=', '&', '|', '?', '+':
		return true;
	default:
		return false;
	}
}

/// Whether a wrapped line may end after `tokens[i]` (a later token exists).
/// After a space (the last of a run, preformatted text), or after path or
/// command punctuation that ends its run and does not open a word: no
/// break in " -l" or " /usr", none inside "//" or "--".
package(pbengine.layout) bool breakAfter(const(GlyphToken)[] tokens, size_t i) pure nothrow @safe @nogc
{
	const next = tokens[i + 1];
	if (next.clusterContinue || tokens[i].isInline || next.isInline)
		return false;
	const cp = tokens[i].cp;
	if (white(cp))
		return !white(next.cp);
	if (!breakPunctuation(cp) || breakPunctuation(next.cp) || white(next.cp))
		return false;
	return i > 0 && !white(tokens[i - 1].cp);
}

unittest {
	static GlyphToken[] tokens(string text)
	{
		GlyphToken[] result;
		foreach (dchar c; text)
			result ~= GlyphToken(c);
		return result;
	}

	static size_t[] breaks(string text)
	{
		auto t = tokens(text);
		size_t[] at;
		foreach (i; 0 .. t.length - 1)
			if (breakAfter(t, i))
				at ~= i + 1;
		return at;
	}

	assert(breaks("/usr/share/init") == [5, 11]);
	assert(breaks("wc -l /usr/a") == [3, 6, 11]);
	assert(breaks("a//b--c") == [3, 6]);
	assert(breaks("x.y z") == [2, 4]);
}

package(pbengine.layout):

mixin template LinePacking() {
	import pbengine.layout.types : LayoutError;
	import pbengine.layout.style : Style;
	import pbengine.layout.tokens : GlyphToken, InlineFallback;
	import pbengine.layout.line_packing : breakAfter;
	import std.algorithm.comparison : max;

nothrow:
	bool storeWord(GlyphToken token)
	{
		const next = cast(long) wordWidth64 + token.advance64;
		if (word.full || next > int.max || next < -int.max)
			return fail(LayoutError.limit);
		word.put(token);
		wordWidth64 = cast(int) next;
		return true;
	}

	private GlyphToken[] carried; // reused tail of a line ended early

	/// Index after the last break opportunity of the line when ending the
	/// line there keeps at least a third of its width in place; 0 if none.
	size_t lineBreakOpportunity()
	{
		auto tokens = line[];
		long width;
		size_t best;
		foreach (i; 0 .. tokens.length) {
			width += tokens[i].advance64;
			if (i + 1 < tokens.length && width * 3 >= available64 && breakAfter(tokens, i))
				best = i + 1;
		}
		return best;
	}

	/// Ends the full line at its last break opportunity and carries the
	/// rest to the next line, or ends it where it is (`carriedTail` false).
	bool wrapLine(Style fallback, out bool carriedTail)
	{
		const cut = lineBreakOpportunity();
		if (!cut)
			return paintLine(false, fallback);
		const tail = line.length - cut;
		if (carried.length < tail)
			carried.length = tail;
		carried[0 .. tail] = line[cut .. line.length];
		foreach (ref token; carried[0 .. tail]) {
			--tokenCount;
			if (token.inlineNode)
				--result.inlineObjects;
			else
				--result.glyphs;
		}
		line.shrink(cut);
		lineWidth64 = ascent = descent = 0;
		foreach (ref token; line[]) {
			lineWidth64 += token.advance64;
			ascent = max(ascent, token.ascent);
			descent = max(descent, token.descent);
		}
		if (!paintLine(false, fallback))
			return false;
		++result.opportunityBreaks;
		carriedTail = true;
		foreach (token; carried[0 .. tail])
			if (!appendToken(token, false, fallback))
				return false;
		return true;
	}

	bool appendToken(GlyphToken token, bool wrap, Style fallback)
	{
		while (wrap && !line.empty && cast(long) lineWidth64 + token.advance64 > available64) {
			bool carriedTail;
			if (!wrapLine(fallback, carriedTail))
				return false;
		}
		const next = cast(long) lineWidth64 + token.advance64;
		if (line.full || tokenCount >= options.maxGlyphs || next > int.max || next < -int.max)
			return fail(LayoutError.limit);
		line.put(token);
		lineWidth64 = cast(int) next;
		ascent = max(ascent, token.ascent);
		descent = max(descent, token.descent);
		++tokenCount;
		if (token.inlineNode)
			++result.inlineObjects;
		else
			++result.glyphs;
		return true;
	}

	bool appendCluster(GlyphToken[] cluster, bool wrap, Style fallback)
	{
		long advance;
		foreach (ref token; cluster)
			advance += token.advance64;
		while (wrap && !line.empty && cast(long) lineWidth64 + advance > available64) {
			// Forced word wrap never splits a shaping cluster. Contextual
			// kerning across a forced break is diagnosed; full line-level
			// reshaping/Unicode line breaking is not yet implemented.
			bool carriedTail;
			if (!wrapLine(fallback, carriedTail))
				return false;
			if (!carriedTail && cluster[0].unsafeBreak)
				++result.unsafeClusterWraps;
		}
		foreach (token; cluster)
			if (!appendToken(token, false, fallback))
				return false;
		return true;
	}

	bool appendStored(bool wrap, Style fallback)
	{
		auto stored = word[];
		for (size_t first = 0; first < stored.length;) {
			size_t end = first + 1;
			while (end < stored.length && stored[end].clusterContinue)
				++end;
			if (!appendCluster(stored[first .. end], wrap, fallback))
				return false;
			first = end;
		}
		word.clear();
		wordWidth64 = 0;
		return true;
	}

	bool commitWord(Style fallback)
	{
		if (word.empty)
			return true;
		GlyphToken gap;
		bool gapNeeded = pending && !line.empty;
		if (gapNeeded && !measure(' ', spaceStyle, gap))
			return false;
		gap.fallback = InlineFallback.init; // collapsed separator is not visible source ink
		gap.linkNode = spaceLink;
		if (!line.empty && (cast(long) lineWidth64 + (gapNeeded ? gap.advance64
				: 0) + wordWidth64 > available64)) {
			if (!paintLine(false, fallback))
				return false;
			gapNeeded = false;
		}
		if (gapNeeded && !appendToken(gap, false, fallback))
			return false;
		pending = false;
		if (wordWidth64 > available64)
			++result.forcedWordSplits;
		return appendStored(true, fallback);
	}

	bool flush(Style style, bool force = false)
	{
		if (!commitWord(style))
			return false;
		pending = false;
		return paintLine(force, style);
	}
}
