/// Link destination/title and literal autolink recognition. The shared sink
/// decodes attributes and applies all local URL restrictions at emission.
module reader.markdown.native.inline_links;

import reader.markdown.native.sink : asciiSpace, asciiPunctuation;
import reader.markdown.native.references : ReferenceStore;
import reader.markdown.native.inline_storage : Work;

package(reader.markdown):
nothrow:

enum AutoPrefix : ubyte {
	none,
	web,
	mail
}

struct Target {
	const(char)[] destination, title;
	size_t end;
	AutoPrefix prefix;
}

private bool horizontal(char c) pure @safe
{
	return c == ' ' || c == '\t';
}

private bool alpha(char c) pure @safe
{
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
}

private bool digit(char c) pure @safe
{
	return c >= '0' && c <= '9';
}

private bool alnum(char c) pure @safe
{
	return alpha(c) || digit(c);
}

private bool skipEscape(const(char)[] s, ref size_t i)
{
	if (s[i] == '\\' && i + 1 < s.length && asciiPunctuation(s[i + 1])) {
		i += 2;
		return true;
	}
	return false;
}

private bool skipSpace(const(char)[] s, ref size_t i, ref Work work)
{
	while (i < s.length && asciiSpace(s[i])) {
		if (!work.spend())
			return false;
		++i;
	}
	return true;
}

/// Parse the destination/title after a closing label bracket (opening '('
/// at i). Destination may contain up to 32 nested parenthesis pairs.
private bool inlineTarget(const(char)[] s, size_t i, ref Work work, out Target target)
{
	if (i >= s.length || s[i] != '(')
		return false;
	++i;
	if (!skipSpace(s, i, work))
		return false;
	const first = i;
	if (i < s.length && s[i] == '<') {
		++i;
		const begin = i;
		while (i < s.length) {
			if (!work.spend())
				return false;
			if (skipEscape(s, i))
				continue;
			if (s[i] == '>')
				break;
			if (s[i] == '<' || s[i] == '\n' || s[i] == '\r' || s[i] == '\0')
				return false;
			++i;
		}
		if (i >= s.length)
			return false;
		target.destination = s[begin .. i++]; // angle brackets not part of path
	} else {
		uint depth;
		while (i < s.length) {
			if (!work.spend())
				return false;
			if (skipEscape(s, i))
				continue;
			const c = s[i];
			if (asciiSpace(c))
				break;
			if (c == '\0')
				return false;
			if (c == '(') {
				if (++depth > 32)
					return false;
			} else if (c == ')') {
				if (!depth)
					break;
				--depth;
			}
			++i;
		}
		if (depth)
			return false;
		target.destination = s[first .. i];
	}
	const afterDestination = i;
	if (!skipSpace(s, i, work))
		return false;
	if (i < s.length && s[i] == ')') {
		target.end = i + 1;
		return true;
	}
	if (i == afterDestination || i >= s.length)
		return false;
	char close = s[i];
	if (close == '(')
		close = ')';
	else if (close != '"' && close != '\'')
		return false;
	const begin = ++i;
	while (i < s.length) {
		if (!work.spend())
			return false;
		if (skipEscape(s, i))
			continue;
		if (s[i] == close)
			break;
		if (close == ')' && s[i] == '(')
			return false;
		++i;
	}
	if (i >= s.length)
		return false;
	target.title = s[begin .. i++];
	if (!skipSpace(s, i, work))
		return false;
	if (i >= s.length || s[i] != ')')
		return false;
	target.end = i + 1;
	return true;
}

/// A full/collapsed reference suffix, or shorthand label. If a visible
/// suffix '[' exists but is unresolved, don't silently resolve shorthand.
private bool referenceTarget(const(char)[] s, size_t after, const(char)[] label,
		ReferenceStore refs, ref Work work, out Target target)
{
	if (!refs.length)
		return false;
	if (after < s.length && s[after] == '[') {
		size_t i = after + 1;
		while (i < s.length && i - after <= 4 * 1000) {
			if (!work.spend())
				return false;
			if (skipEscape(s, i))
				continue;
			if (s[i] == ']')
				break;
			if (s[i] == '[')
				return false;
			++i;
		}
		if (i >= s.length || s[i] != ']')
			return false;
		const id = i == after + 1 ? label : s[after + 1 .. i];
		if (!work.spend(id.length) || !refs.lookup(id, target.destination, target.title))
			return false;
		target.end = i + 1;
		return true;
	}
	if (!work.spend(label.length) || !refs.lookup(label, target.destination, target.title))
		return false;
	target.end = after;
	return true;
}

bool linkTarget(const(char)[] s, size_t after, const(char)[] label,
		ReferenceStore refs, ref Work work, out Target target)
{
	if (inlineTarget(s, after, work, target))
		return true;
	return !work.failed && referenceTarget(s, after, label, refs, work, target);
}

private bool emailLocal(char c, bool angle)
{
	if (alnum(c) || c == '.' || c == '-' || c == '_' || c == '+')
		return true;
	if (!angle)
		return false;
	switch (c) {
	case '!':
	case '#':
	case '$':
	case '%':
	case '&':
	case '\'':
	case '*':
	case '/':
	case '=':
	case '?':
	case '^':
	case '`':
	case '{':
	case '|':
	case '}':
	case '~':
		return true;
	default:
		return false;
	}
}

private bool domain(const(char)[] s, bool dotRequired, bool angle = false)
{
	if (!s.length)
		return false;
	bool dot;
	size_t start;
	foreach (i, c; s) {
		if (c == '.') {
			if (i == start || s[start] == '-' || s[i - 1] == '-' || (angle && i - start > 63))
				return false;
			start = i + 1;
			dot = true;
		} else if (!alnum(c) && c != '-' && (angle || c != '_'))
			return false;
	}
	return start < s.length && s[start] != '-' && s[$ - 1] != '-' && (!angle
			|| s.length - start <= 63) && (!dotRequired || dot);
}

private bool email(const(char)[] value, bool angle)
{
	size_t at;
	while (at < value.length && emailLocal(value[at], angle))
		++at;
	return at && at < value.length && value[at] == '@' && domain(value[at + 1 .. $], !angle, angle);
}

/// CommonMark URI/email autolinks delimited with '<' and '>'. URI scheme
/// length is 2–32 ASCII characters; otherwise the angle text is literal.
bool angleTarget(const(char)[] s, size_t i, ref Work work, out Target target)
{
	if (i >= s.length || s[i] != '<')
		return false;
	size_t end = i + 1;
	// The caller bounds repeated angle scans; whitespace and nested '<'
	// terminate the candidate immediately.
	while (end < s.length && s[end] != '>') {
		if (!work.spend())
			return false;
		if (s[end] == '<' || asciiSpace(s[end]) || cast(ubyte) s[end] < 32 || s[end] == 127)
			return false;
		++end;
	}
	if (end >= s.length)
		return false;
	const value = s[i + 1 .. end];
	if (!value.length || !work.spend(value.length))
		return false;
	size_t colon;
	if (alpha(value[0])) {
		colon = 1;
		while (colon < value.length && colon < 32 && (alnum(value[colon])
				|| value[colon] == '+' || value[colon] == '-' || value[colon] == '.'))
			++colon;
	}
	if (colon >= 2 && colon < value.length && value[colon] == ':')
		target.prefix = AutoPrefix.none;
	else if (email(value, true))
		target.prefix = AutoPrefix.mail;
	else
		return false;
	target.destination = value;
	target.end = end + 1;
	return true;
}

/// Current Markdown profile's permissive MD4C-compatible bare-link subset:
/// a simple ASCII domain requiring at least one dot, lowercase prefixes,
/// no embedded brackets or URL percent escapes (explicit links still accept
/// those). Surrounding punctuation and semicolons are not part of the link.
private bool isBoundary(char c)
{
	return asciiSpace(c) || c == '(' || c == '[' || c == '{';
}

private bool trailing(char c)
{
	return c == '.' || c == ',' || c == '?' || c == '!' || c == ';' || c == ')' || c == ']'
		|| c == '}';
}

private bool webPathCharacter(char c)
{
	return alnum(c) || c == '.' || c == '-' || c == '_' || c == '+';
}

private bool starts(const(char)[] s, const(char)[] prefix)
{
	return s.length >= prefix.length && s[0 .. prefix.length] == prefix;
}

/// Returns a candidate at an actual word boundary in plain inline text.
/// The outer parser invokes only once per boundary, so rejected long words
/// do not result in repeated suffix walks.
bool bareTarget(const(char)[] s, size_t start, ref Work work, out Target target)
{
	if (start >= s.length || (start && !isBoundary(s[start - 1])))
		return false;
	const tail = s[start .. $];
	size_t prefix;
	if (starts(tail, "https://"))
		prefix = 8;
	else if (starts(tail, "http://"))
		prefix = 7;
	else if (starts(tail, "ftp://"))
		prefix = 6;
	else if (starts(tail, "www.")) {
		prefix = 4;
		target.prefix = AutoPrefix.web;
	}
	if (prefix) {
		size_t end = prefix;
		while (end < tail.length && !asciiSpace(tail[end]) && tail[end] != ';'
				&& tail[end] != ',' && tail[end] != '!') {
			if (!work.spend())
				return false;
			++end;
		}
		while (end > prefix && trailing(tail[end - 1]))
			--end;
		if (!work.spend(end))
			return false;
		if (end <= prefix)
			return false;
		size_t hostEnd = prefix;
		while (hostEnd < end && (alnum(tail[hostEnd]) || tail[hostEnd] == '-'
				|| tail[hostEnd] == '_' || tail[hostEnd] == '.'))
			++hostEnd;
		const domainStart = prefix;
		if (!domain(tail[domainStart .. hostEnd], true))
			return false;
		// A terminal ';' preceded by an entity is not a URL terminator.
		if (end < tail.length && tail[end] == ';') {
			size_t j = end;
			while (j > prefix && alnum(tail[j - 1]))
				--j;
			if (j > prefix && tail[j - 1] == '&')
				return false;
		}
		enum Component : ubyte {
			path,
			query,
			fragment
		}

		Component component;
		for (size_t j = hostEnd; j < end; ++j) {
			const c = tail[j];
			if (c == '?' && component == Component.fragment) {
				end = j;
				break;
			}
			if (c == '?' && component == Component.path) {
				component = Component.query;
				continue;
			}
			if (c == '#' && component != Component.fragment) {
				component = Component.fragment;
				continue;
			}
			if (webPathCharacter(c))
				continue;
			if (c == '/' && component != Component.fragment)
				continue;
			if (component == Component.query && (c == '=' || c == '&'))
				continue;
			return false;
		}
		if (end > hostEnd && (tail[end - 1] == '=' || tail[end - 1] == '&'
				|| tail[end - 1] == '#' || tail[end - 1] == '_'))
			return false;
		target.destination = tail[0 .. end];
		target.end = start + end;
		return true;
	}
	size_t end;
	// Check a potential local-part first; typical words stop here.
	while (end < tail.length && emailLocal(tail[end], false)) {
		if (!work.spend())
			return false;
		++end;
	}
	if (!end || end >= tail.length || tail[end] != '@')
		return false;
	size_t finish = end + 1;
	while (finish < tail.length && !asciiSpace(tail[finish])
			&& tail[finish] != ';' && tail[finish] != ',' && tail[finish] != '!') {
		if (!work.spend())
			return false;
		++finish;
	}
	while (finish > end + 1 && trailing(tail[finish - 1]))
		--finish;
	if (!work.spend(finish) || !email(tail[0 .. finish], false))
		return false;
	target.destination = tail[0 .. finish];
	target.prefix = AutoPrefix.mail;
	target.end = start + finish;
	return true;
}
