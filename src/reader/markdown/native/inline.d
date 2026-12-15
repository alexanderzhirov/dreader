/// Native CommonMark-style inline token scanner. Code/math/links are atomic;
/// delimiter pairing consumes runs in-place, then emits the shared model.
module reader.markdown.native.inline;

import reader.markdown.native.sink : Sink, asciiPunctuation;
import reader.markdown.text : entityLength;
import reader.markdown.html_allowlist : allowedTagLength, htmlCommentLength;
import reader.markdown.native.footnotes : footnoteReference;
import reader.markdown.native.references : ReferenceStore;
import reader.markdown.native.inline_storage : InlineArray, Work;
import reader.markdown.native.inline_unicode : punctuation, space, pointAt, pointBefore, word;
import reader.markdown.native.inline_links : Target, AutoPrefix, angleTarget,
	linkTarget, bareTarget;
import reader.markdown.events : Span, Text;
import reader.markdown.buffer : TextBuffer;
import reader.markdown.diagnostics : abort;

package(reader.markdown):
nothrow:

private enum Kind : ubyte {
	plain,
	mark,
	code,
	math,
	mathDisplay,
	link,
	image,
	autolink,
	beginSpan,
	endSpan,
	html,
	footnote,
	comment
}

private enum ubyte opens = 1, closes = 2;
private struct Node {
	uint begin, end, prev, next;
	uint stackPrev, samePrev, aux;
	Kind kind;
	ubyte flags, marker;
}

private struct Pair {
	uint first, last, parent;
}

private struct Boundary {
	uint start, end;
	bool emphasis;
}

private bool horizontal(char c) pure @safe
{
	return c == ' ' || c == '\t';
}

private size_t runOf(const(char)[] s, size_t pos)
{
	const char c = s[pos];
	size_t i = pos + 1;
	while (i < s.length && s[i] == c)
		++i;
	return i - pos;
}

private bool escapedPunctuation(const(char)[] s, size_t i)
{
	return s[i] == '\\' && i + 1 < s.length && asciiPunctuation(s[i + 1]);
}

/// Backticks ignore all inline syntax after the opener. Exact-length
/// closing runs only, so unequal runs remain part of the code text.
private bool codeClose(const(char)[] s, size_t start, size_t count, ref Work work, out size_t close)
{
	size_t i = start + count;
	while (i < s.length) {
		if (!work.spend())
			return false;
		if (s[i] != '`') {
			++i;
			continue;
		}
		const n = runOf(s, i);
		if (n == count) {
			close = i;
			return true;
		}
		if (!work.spend(n))
			return false;
		i += n;
	}
	return false;
}

/// Math uses single/double dollar delimiters bounded by non-word characters
/// on the outer sides; a newer eligible opener supersedes the old opener.
private bool mathClose(const(char)[] s, size_t start, size_t count, ref Work work, out size_t close)
{
	if (count > 2 || word(pointBefore(s, start)))
		return false;
	size_t i = start + count;
	while (i < s.length) {
		if (!work.spend())
			return false;
		if (escapedPunctuation(s, i)) {
			i += 2;
			continue;
		}
		if (s[i] != '$') {
			++i;
			continue;
		}
		const n = runOf(s, i);
		if (n <= 2) {
			if (n == count && i > start + count && !word(pointAt(s, i + n))) {
				close = i;
				return true;
			}
			if (!word(pointBefore(s, i)))
				return false;
		}
		if (!work.spend(n))
			return false;
		i += n;
	}
	return false;
}

private bool rawClose(const(char)[] s, size_t i, size_t n, ref Work work, out size_t closing)
{
	return s[i] == '`' ? codeClose(s, i, n, work, closing) : mathClose(s, i, n, work, closing);
}

/// Precompute balanced bracket pairs once per inline sequence. Code
/// spans and escapes do not participate; math is resolved against the
/// already discovered link boundaries, so a bracket inside math cannot
/// incorrectly extend a label to a later closing bracket.
private bool brackets(const(char)[] s, ref InlineArray!Pair pairs, ref Work work)
{
	uint top;
	for (size_t i = 0; i < s.length;) {
		if (!work.spend())
			return false;
		if (escapedPunctuation(s, i)) {
			i += 2;
			continue;
		}
		const c = s[i];
		if (c == '`') {
			const n = runOf(s, i);
			size_t end;
			if (rawClose(s, i, n, work, end)) {
				i = end + n;
				continue;
			}
			if (work.failed)
				return false;
			i += n;
			continue;
		}
		Target angle;
		if (c == '<' && angleTarget(s, i, work, angle)) {
			i = angle.end;
			continue;
		}
		if (c == '[') {
			if (!pairs.push(Pair(cast(uint) i, uint.max, top), work))
				return false;
			top = cast(uint) pairs.length;
		} else if (c == ']' && top) {
			ref p = pairs[top - 1];
			p.last = cast(uint) i;
			top = p.parent;
		}
		++i;
	}
	return !work.failed;
}

private size_t findBracket(ref InlineArray!Pair pairs, size_t pos)
{
	size_t lo, hi = pairs.length;
	while (lo < hi) {
		const mid = lo + (hi - lo) / 2;
		if (pairs[mid].first < pos)
			lo = mid + 1;
		else
			hi = mid;
	}
	return lo < pairs.length && pairs[lo].first == pos ? lo : size_t.max;
}

private bool isImageOpen(const(char)[] s, size_t pos)
{
	if (!pos || s[pos - 1] != '!')
		return false;
	size_t n = pos - 1;
	while (n && s[n - 1] == '\\')
		--n;
	return ((pos - 1 - n) & 1) == 0;
}

private bool nestedLink(const(char)[] s, size_t pair, size_t close,
		ref InlineArray!Pair pairs, ReferenceStore refs, ref Work work)
{
	// A link cannot enclose another Markdown link. Images may contain
	// links in their alt text (the sink serializes only the text).
	for (size_t i = pair + 1; i < pairs.length && pairs[i].first < close; ++i) {
		if (!work.spend())
			return true;
		const p = pairs[i];
		if (p.last == uint.max || p.last >= close || isImageOpen(s, p.first))
			continue;
		Target target;
		if (linkTarget(s[0 .. close], p.last + 1, s[p.first + 1 .. p.last], refs, work, target))
			return true;
	}
	return false;
}

private ubyte flank(const(char)[] s, size_t start, size_t n)
{
	const a = pointBefore(s, start), b = pointAt(s, start + n);
	const c = s[start];
	if (c == '~') {
		if (n > 2)
			return 0;
		return cast(ubyte)((!word(a) ? opens : 0) | (!word(b) ? closes : 0));
	}
	const bool left = !space(b) && (!punctuation(b) || space(a) || punctuation(a));
	const bool right = !space(a) && (!punctuation(a) || space(b) || punctuation(b));
	const bool canOpen = c == '*' ? left : left && (!right || punctuation(a));
	const bool canClose = c == '*' ? right : right && (!left || punctuation(b));
	return cast(ubyte)((canOpen ? opens : 0) | (canClose ? closes : 0));
}

private struct Tokens {
nothrow:
	InlineArray!Node nodes;
	InlineArray!Target targets;
	uint tail;
	@disable this(this);
	bool init(ref Work work)
	{
		return nodes.push(Node.init, work);
	}

	void dispose(ref Work work)
	{
		nodes.dispose(work);
		targets.dispose(work);
	}

	bool add(Kind kind, size_t begin, size_t end, ref Work work, ubyte marker = 0,
			ubyte flags = 0, uint aux = 0)
	{
		if (kind == Kind.plain && begin == end)
			return true;
		Node n = Node(cast(uint) begin, cast(uint) end, tail, 0, 0, 0, aux, kind, flags, marker);
		const index = cast(uint) nodes.length;
		if (!nodes.push(n, work))
			return false;
		nodes[tail].next = index;
		tail = index;
		return true;
	}

	bool addTarget(Kind kind, size_t begin, size_t end, Target target, ref Work work)
	{
		const index = cast(uint) targets.length;
		return targets.push(target, work) && add(kind, begin, end, work, 0, 0, index);
	}

	void syntax(size_t start, size_t end)
	{
		// For non-delimiter atoms these fields identify the full syntax
		// interval, rather than active opener links.
		nodes[tail].stackPrev = cast(uint) start;
		nodes[tail].samePrev = cast(uint) end;
	}

	bool insertAfter(uint at, Kind kind, Span span, ref Work work, uint start = 0, uint end = 0)
	{
		const next = nodes[at].next, index = cast(uint) nodes.length;
		Node event;
		event.kind = kind;
		event.marker = cast(ubyte) span;
		event.prev = at;
		event.next = next;
		event.stackPrev = start;
		event.samePrev = end;
		if (!nodes.push(event, work))
			return false;
		nodes[at].next = index;
		if (next)
			nodes[next].prev = index;
		else
			tail = index;
		return true;
	}
}

private bool mathCrosses(size_t start, size_t end, ref InlineArray!Boundary boundaries, ref Work work)
{
	foreach (i; 0 .. boundaries.length) {
		if (!work.spend())
			return true;
		const b = boundaries[i];
		if (b.start >= end)
			break;
		// A previously opened emphasis/strike span wins if its closer
		// is inside the math. Code and link spans win on the other side
		// of a crossing boundary; wholly contained syntax remains math text.
		if (b.emphasis) {
			if (b.start < start && b.end > start && b.end < end)
				return true;
		} else if (b.start > start && b.start < end && b.end > end)
			return true;
	}
	return false;
}

private bool tokenize(const(char)[] s, ref Tokens tokens, ReferenceStore refs,
		ref Work work, bool allowLinks, bool enableMath,
		ref InlineArray!Boundary boundaries, bool html = false)
{
	InlineArray!Pair pairs;
	scope (exit)
		pairs.dispose(work);
	if (!tokens.init(work))
		return false;
	// Only look for links in a label when image syntax is possible; pairs
	// are also needed for nested image alt text.
	bool hasBracket;
	foreach (c; s) {
		if (c == '[') {
			hasBracket = true;
			break;
		}
	}
	if (hasBracket && !brackets(s, pairs, work))
		return false;
	size_t plain, i;
	while (i < s.length) {
		if (!work.spend())
			return false;
		const c = s[i];
		if (escapedPunctuation(s, i)) {
			i += 2;
			continue;
		}
		if (c == '`' || (c == '$' && enableMath)) {
			const n = runOf(s, i);
			size_t closing;
			if (rawClose(s, i, n, work, closing) && (c != '$' || !mathCrosses(i,
					closing + n, boundaries, work))) {
				const kind = c == '`' ? Kind.code : n == 1 ? Kind.math : Kind.mathDisplay;
				if (!tokens.add(Kind.plain, plain, i, work)
						|| !tokens.add(kind, i + n, closing, work))
					return false;
				tokens.syntax(i, closing + n);
				i = closing + n;
				plain = i;
				continue;
			}
			if (work.failed)
				return false;
			i += n;
			continue;
		}
		// Reader dialect: a reference to a defined GitHub footnote.
		if (c == '[' && html && refs !is null && refs.footnotes !is null) {
			const(char)[] label;
			const n = footnoteReference(s[i .. $], label);
			if (n && refs.footnotes.defined(label)) {
				if (!tokens.add(Kind.plain, plain, i, work)
						|| !tokens.add(Kind.footnote, i + 2, i + n - 1, work))
					return false;
				tokens.syntax(i, i + n);
				i += n;
				plain = i;
				continue;
			}
		}
		if (c == '[' || (c == '!' && i + 1 < s.length && s[i + 1] == '[')) {
			const bool image = c == '!';
			const opening = i + (image ? 1 : 0);
			const pair = findBracket(pairs, opening);
			if (pair != size_t.max && pairs[pair].last != uint.max && (image || allowLinks)) {
				const close = cast(size_t) pairs[pair].last;
				const label = s[opening + 1 .. close];
				Target target;
				if (linkTarget(s, close + 1, label, refs, work, target)
						&& (image || !nestedLink(s, pair, close, pairs, refs, work))) {
					if (!tokens.add(Kind.plain, plain, i, work)
							|| !tokens.addTarget(image ? Kind.image : Kind.link,
								opening + 1, close, target, work))
						return false;
					tokens.syntax(i, target.end);
					i = target.end;
					plain = i;
					continue;
				}
				if (work.failed)
					return false;
			}
		}
		if (c == '<') {
			Target target;
			if (angleTarget(s, i, work, target)) {
				if (!tokens.add(Kind.plain, plain, i, work)
						|| !tokens.addTarget(Kind.autolink, i + 1, target.end - 1, target, work))
					return false;
				tokens.syntax(i, target.end);
				i = target.end;
				plain = i;
				continue;
			}
			// Reader dialect: an HTML comment is not shown.
			const hidden = html ? htmlCommentLength(s[i .. $]) : 0;
			if (hidden) {
				if (!work.spend(hidden) || !tokens.add(Kind.plain, plain, i,
						work) || !tokens.add(Kind.comment, i, i + hidden, work))
					return false;
				tokens.syntax(i, i + hidden);
				i += hidden;
				plain = i;
				continue;
			}
			// Only the reader allowlist; every other tag stays literal text.
			const tag = html ? allowedTagLength(s[i .. $]) : 0;
			if (tag) {
				if (!work.spend(tag) || !tokens.add(Kind.plain, plain, i,
						work) || !tokens.add(Kind.html, i, i + tag, work))
					return false;
				tokens.syntax(i, i + tag);
				i += tag;
				plain = i;
				continue;
			}
		}
		if (c == '*' || c == '_' || c == '~') {
			const n = runOf(s, i), flags = flank(s, i, n);
			if (flags) {
				if (!tokens.add(Kind.plain, plain, i, work)
						|| !tokens.add(Kind.mark, i, i + n, work,
							cast(ubyte) c, flags, cast(uint) n))
					return false;
				i += n;
				plain = i;
				continue;
			}
			i += n;
			continue;
		}
		++i;
	}
	return tokens.add(Kind.plain, plain, s.length, work);
}

private uint markerSlot(ubyte marker)
{
	return marker == '*' ? 0 : marker == '_' ? 1 : 2;
}

private bool compatible(const ref Node open, const ref Node close)
{
	if (open.marker == '~')
		return open.end - open.begin == close.end - close.begin;
	// Rule of three uses the lengths of the original delimiter runs.
	return !((open.flags & closes) || (close.flags & opens))
		|| (open.aux + close.aux) % 3 != 0 || (open.aux % 3 == 0 && close.aux % 3 == 0);
}

private void pop(ref Tokens t, ref uint top, ref uint[3] same)
{
	const node = t.nodes[top];
	same[markerSlot(node.marker)] = node.samePrev;
	top = node.stackPrev;
}

private bool pairDelimiters(ref Tokens t, ref Work work)
{
	uint top;
	uint[3] same;
	for (uint j = t.nodes[0].next; j; j = t.nodes[j].next) {
		if (!work.spend())
			return false;
		if (t.nodes[j].kind != Kind.mark)
			continue;
		const slot = markerSlot(t.nodes[j].marker);
		if (t.nodes[j].flags & closes) {
			while (t.nodes[j].begin < t.nodes[j].end) {
				auto open = same[slot];
				while (open && !compatible(t.nodes[open], t.nodes[j])) {
					if (!work.spend())
						return false;
					open = t.nodes[open].samePrev;
				}
				if (!open)
					break;
				while (top != open) {
					if (!work.spend())
						return false;
					pop(t, top, same);
				}
				const left = t.nodes[open].end - t.nodes[open].begin;
				const right = t.nodes[j].end - t.nodes[j].begin;
				const uint used = t.nodes[j].marker == '~' ? left : (left >= 2 && right >= 2 ? 2 : 1);
				const Span span = t.nodes[j].marker == '~' ? Span.del
					: used == 2 ? Span.strong : Span.em;
				t.nodes[open].end -= used;
				t.nodes[j].begin += used;
				if (!t.insertAfter(open, Kind.beginSpan, span, work,
						t.nodes[open].end, t.nodes[j].begin)
						|| !t.insertAfter(t.nodes[j].prev, Kind.endSpan, span, work))
					return false;
				// If tokens were adjacent before insertion, put closing
				// after opening. Adjacent runs of the same marker cannot
				// normally occur without intervening source; keep invariant.
				if (t.nodes[open].begin == t.nodes[open].end)
					pop(t, top, same);
			}
		}
		if ((t.nodes[j].flags & opens) && t.nodes[j].begin < t.nodes[j].end) {
			t.nodes[j].stackPrev = top;
			t.nodes[j].samePrev = same[slot];
			top = j;
			same[slot] = j;
		}
	}
	return !work.failed;
}

private bool previewMathBoundaries(const(char)[] text, ReferenceStore refs,
		ref Work work, bool allowLinks, ref InlineArray!Boundary boundaries, bool html)
{
	bool dollar, other;
	foreach (c; text) {
		if (c == '$')
			dollar = true;
		else if (c == '*' || c == '_' || c == '~' || c == '[' || c == '<' || c == '`')
			other = true;
		if (dollar && other)
			break;
	}
	if (!dollar || !other)
		return true;
	Tokens preview;
	scope (exit)
		preview.dispose(work);
	InlineArray!Boundary none; // math is disabled in this preview
	if (!tokenize(text, preview, refs, work, allowLinks, false, none, html)
			|| !pairDelimiters(preview, work))
		return false;
	for (uint i = preview.nodes[0].next; i; i = preview.nodes[i].next) {
		const n = preview.nodes[i];
		if (n.kind == Kind.beginSpan || n.kind == Kind.code || n.kind == Kind.link
				|| n.kind == Kind.image || n.kind == Kind.autolink) {
			if (!boundaries.push(Boundary(n.stackPrev, n.samePrev, n.kind == Kind.beginSpan), work))
				return false;
		}
	}
	return !work.failed;
}

private bool emitAuto(Sink sink, const(char)[] text, Target target)
{
	TextBuffer destination;
	scope (exit)
		destination.dispose();
	const(char)[] url = target.destination;
	if (target.prefix != AutoPrefix.none) {
		destination.put(target.prefix == AutoPrefix.mail ? "mailto:" : "http://");
		destination.put(target.destination);
		if (destination.failed)
			return false;
		url = destination.bytes;
	}
	return sink.openSpan(Span.link, url, null, true) && sink.text(Text.normal,
			text) && sink.closeSpan(Span.link, url, null, true);
}

private bool emitPlain(const(char)[] s, Sink sink, bool allowBare, ref Work work)
{
	// Most literal spans need neither unescaping nor permissive autolinks.
	// Walk raw UTF-8 bytes once and hand the whole borrowed slice to the
	// model; only the exceptional spans need token-by-token processing.
	bool special;
	foreach (i, c; s) {
		if (c == '\\' || c == '&' || c == '\n' || c == '\0' || (allowBare
				&& (c == '@' || (c == ':' && i + 2 < s.length && s[i + 1 .. i + 3] == "//")
				|| (c == 'w' && i + 3 < s.length && s[i .. i + 4] == "www.")))) {
			special = true;
			break;
		}
	}
	if (!special)
		return work.spend(s.length) && sink.text(Text.normal, s);
	size_t plain, i;
	while (i < s.length) {
		if (!work.spend())
			return false;
		const c = s[i];
		if (c == '\\' && i + 1 < s.length) {
			if (s[i + 1] == '\n') {
				if (!sink.text(Text.normal, s[plain .. i]) || !sink.text(Text.lineBreak))
					return false;
				i += 2;
				while (i < s.length && horizontal(s[i]))
					++i;
				plain = i;
				continue;
			}
			if (asciiPunctuation(s[i + 1])) {
				if (!sink.text(Text.normal, s[plain .. i])
						|| !sink.text(Text.normal, s[i + 1 .. i + 2]))
					return false;
				i += 2;
				plain = i;
				continue;
			}
		}
		if (c == '\n') {
			size_t end = i;
			while (end > plain && horizontal(s[end - 1]))
				--end;
			const hard = i >= 2 && s[i - 1] == ' ' && s[i - 2] == ' ';
			if (!sink.text(Text.normal, s[plain .. end]) || !sink.text(hard
					? Text.lineBreak : Text.softBreak))
				return false;
			++i;
			while (i < s.length && horizontal(s[i]))
				++i;
			plain = i;
			continue;
		}
		if (c == '\0') {
			if (!sink.text(Text.normal, s[plain .. i]) || !sink.text(Text.nullChar, s[i .. i + 1]))
				return false;
			plain = ++i;
			continue;
		}
		if (c == '&') {
			const n = entityLength(s[i .. $]);
			if (n) {
				if (!sink.text(Text.normal, s[plain .. i]) || !sink.text(Text.entity, s[i .. i + n]))
					return false;
				i += n;
				plain = i;
				continue;
			}
		}
		if (allowBare) {
			Target target;
			if (bareTarget(s, i, work, target)) {
				if (!sink.text(Text.normal, s[plain .. i]) || !emitAuto(sink,
						s[i .. target.end], target))
					return false;
				i = target.end;
				plain = i;
				continue;
			}
		}
		++i;
	}
	return sink.text(Text.normal, s[plain .. $]);
}

private bool emitRawText(Sink sink, Text kind, const(char)[] raw)
{
	size_t previous;
	foreach (i, c; raw)
		if (c == '\0') {
			if (!sink.text(kind, raw[previous .. i]) || !sink.text(Text.nullChar, raw[i .. i + 1]))
				return false;
			previous = i + 1;
		}
	return sink.text(kind, raw[previous .. $]);
}

private bool emitRaw(const(char)[] raw, Kind kind, Sink sink)
{
	// Strip one outer source space/line ending from code spans before
	// folding multiline content. A trailing space immediately before a
	// closing-line newline must survive ("``\nfoo \n``").
	if (kind == Kind.code && raw.length >= 2 && (raw[0] == ' ' || raw[0] == '\n')
			&& (raw[$ - 1] == ' ' || raw[$ - 1] == '\n')) {
		bool nonspace;
		foreach (c; raw)
			if (c != ' ' && c != '\n') {
				nonspace = true;
				break;
			}
		if (nonspace) {
			const bool startsLine = raw[0] == '\n';
			raw = raw[1 .. $ - 1];
			if (startsLine)
				while (raw.length && horizontal(raw[0]))
					raw = raw[1 .. $];
		}
	}
	TextBuffer normalized;
	scope (exit)
		normalized.dispose();
	bool multiline;
	foreach (c; raw)
		if (c == '\n') {
			multiline = true;
			break;
		}
	if (multiline) {
		size_t start;
		for (size_t i = 0; i < raw.length; ++i) {
			if (raw[i] != '\n')
				continue;
			normalized.put(raw[start .. i]);
			if (i == 0 || !horizontal(raw[i - 1]))
				normalized.put(' ');
			while (i + 1 < raw.length && horizontal(raw[i + 1]))
				++i;
			start = i + 1;
		}
		normalized.put(raw[start .. $]);
		if (normalized.failed)
			return false;
		raw = normalized.bytes;
	}
	const span = kind == Kind.code ? Span.code : kind == Kind.math ? Span.math : Span.mathDisplay;
	const type = kind == Kind.code ? Text.code : Text.math;
	return sink.openSpan(span) && emitRawText(sink, type, raw) && sink.closeSpan(span);
}

private bool parseNested(const(char)[] text, Sink sink, ReferenceStore refs,
		ref Work work, uint depth, bool allowLinks)
{
	if (depth > 32) {
		work.failed = true;
		return false;
	}
	// Plain paragraphs need no token allocation at all.
	bool structured;
	foreach (c; text)
		if (c == '*' || c == '_' || c == '~' || c == '[' || c == '<' || c == '$' || c == '`') {
			structured = true;
			break;
		}
	if (!structured)
		return emitPlain(text, sink, allowLinks, work);
	const html = sink.context.htmlAllowlist;
	InlineArray!Boundary boundaries;
	scope (exit)
		boundaries.dispose(work);
	if (!previewMathBoundaries(text, refs, work, allowLinks, boundaries, html))
		return false;
	Tokens tokens;
	scope (exit)
		tokens.dispose(work);
	if (!tokenize(text, tokens, refs, work, allowLinks, true, boundaries,
			html) || !pairDelimiters(tokens, work))
		return false;
	uint i = tokens.nodes[0].next;
	while (i) {
		if (!work.spend())
			return false;
		const n = tokens.nodes[i];
		final switch (n.kind) {
		case Kind.plain, Kind.mark:
			// Merge original adjacent literal segments, so autolinks see
			// unresolved punctuation, NOT consumed emphasis delimiters.
			uint begin = n.begin, end = n.end;
			uint next = n.next;
			while (next) {
				const q = tokens.nodes[next];
				if (q.kind != Kind.plain && q.kind != Kind.mark)
					break;
				if (q.begin != end)
					break;
				end = q.end;
				next = q.next;
				if (!work.spend())
					return false;
			}
			if (begin < end && !emitPlain(text[begin .. end], sink, allowLinks, work))
				return false;
			i = next;
			continue;
		case Kind.beginSpan:
			if (!sink.openSpan(cast(Span) n.marker))
				return false;
			break;
		case Kind.endSpan:
			if (!sink.closeSpan(cast(Span) n.marker))
				return false;
			break;
		case Kind.code, Kind.math, Kind.mathDisplay:
			if (!emitRaw(text[n.begin .. n.end], n.kind, sink))
				return false;
			break;
		case Kind.autolink:
			if (!emitAuto(sink, text[n.begin .. n.end],
					tokens.targets[n.aux]))
				return false;
			break;
		case Kind.html:
			if (!sink.text(Text.html, text[n.begin .. n.end]))
				return false;
			break;
		case Kind.comment:
			break;
		case Kind.footnote: {
				bool first;
				const number = refs.footnotes is null
					? 0 : refs.footnotes.reference(text[n.begin .. n.end], first);
				if (number ? !sink.footnoteReference(number,
						first) : !emitPlain(text[n.begin - 2 .. n.end + 1], sink, allowLinks, work))
					return false;
				break;
			}
		case Kind.link, Kind.image:
			const target = tokens.targets[n.aux];
			const span = n.kind == Kind.image ? Span.image : Span.link;
			if (!sink.openSpan(span, target.destination, target.title)
					|| !parseNested(text[n.begin .. n.end], sink, refs, work,
						depth + 1, n.kind == Kind.image) || !sink.closeSpan(span,
						target.destination, target.title))
				return false;
			break;
		}
		i = n.next;
	}
	return !work.failed;
}

bool parseInline(const(char)[] text, Sink sink, ReferenceStore refs)
{
	// Budgets are local to this inline sequence and shared with recursively
	// parsed labels. Very complex pathological input fails explicitly rather
	// than consuming unbounded time or changing the saved model.
	Work work;
	work.steps = text.length * 96 + 4096;
	if (!parseNested(text, sink, refs, work, 0, true)) {
		if (work.failed)
			abort("Markdown inline complexity or memory limit exceeded");
		return false;
	}
	return true;
}

/// Discover GFM table separators using the same atom recognition as inline
/// rendering. Literal pipes inside code/link/image/autolink syntax are
/// protected, but emphasis/strike/math are parsed separately within cells.
/// The caller owns the bounded cut array and its work budget.
bool tablePipeOffsets(const(char)[] text, ReferenceStore refs,
		ref InlineArray!uint cuts, ref Work work)
{
	bool hasPipe, hasAtom;
	foreach (c; text) {
		hasPipe |= c == '|';
		hasAtom |= c == '`' || c == '[' || c == '<';
	}
	if (!hasPipe)
		return true;
	bool scan(size_t begin, size_t end)
	{
		size_t i = begin;
		while (i < end) {
			if (!work.spend())
				return false;
			if (text[i] == '\\' && i + 1 < end && asciiPunctuation(text[i + 1])) {
				i += 2;
				continue;
			}
			if (text[i] == '|' && !cuts.push(cast(uint) i, work))
				return false;
			++i;
		}
		return true;
	}

	if (!hasAtom)
		return scan(0, text.length);

	Tokens tokens;
	scope (exit)
		tokens.dispose(work);
	InlineArray!Boundary unused;
	scope (exit)
		unused.dispose(work);
	if (!tokenize(text, tokens, refs, work, true, false, unused))
		return false;
	size_t cursor;
	for (uint i = tokens.nodes[0].next; i; i = tokens.nodes[i].next) {
		if (!work.spend())
			return false;
		const node = tokens.nodes[i];
		if (node.kind != Kind.code && node.kind != Kind.link
				&& node.kind != Kind.image && node.kind != Kind.autolink)
			continue;
		if (!scan(cursor, node.stackPrev))
			return false;
		cursor = node.samePrev;
	}
	return scan(cursor, text.length);
}
