/// Error-recovering inline declaration consumption for local rendering.
/// CSS Syntax declaration lists discard each invalid declaration rather
/// than letting one bad declaration invalidate every later declaration.
module pbengine.css.inline;
import pbengine.css.model;
import pbengine.css.parser : parseInlineDeclarations;
import pbengine.css.syntax : whitespace;
import pbengine.dom : byteEqual;
import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcpy;

struct LocalInlineReport {
	size_t acceptedDeclarations, invalidDeclarations, unsupportedDeclarations;
	size_t firstSkippedOffset;
	CssProblem firstSkippedProblem;
}

private void skipped(ref LocalInlineReport report, CssProblem problem, size_t offset) nothrow
{
	if (!report.invalidDeclarations && !report.unsupportedDeclarations) {
		report.firstSkippedOffset = offset;
		report.firstSkippedProblem = problem;
	}
	if (problem == CssProblem.unsupported)
		++report.unsupportedDeclarations;
	else
		++report.invalidDeclarations;
}

private bool startsComment(const(char)[] text, size_t at) pure nothrow @safe
{
	return at + 1 < text.length && text[at] == '/' && text[at + 1] == '*';
}

private void comment(const(char)[] text, ref size_t at) pure nothrow @safe
{
	at += 2;
	while (at + 1 < text.length) {
		if (text[at] == '*' && text[at + 1] == '/') {
			at += 2;
			return;
		}
		++at;
	}
	at = text.length;
}

private void trivia(const(char)[] text, ref size_t at) pure nothrow @safe
{
	while (at < text.length) {
		if (whitespace(text[at]) || text[at] == ';') {
			++at;
			continue;
		}
		if (startsComment(text, at)) {
			comment(text, at);
			continue;
		}
		break;
	}
}

private bool nextDeclaration(const(char)[] source, ref size_t at, out CssDiagnostic issue) nothrow
{
	char[128] stack;
	size_t depth;
	char quote = 0;
	while (at < source.length) {
		const c = source[at++];
		if (quote) {
			if (c == '\\' && at < source.length) {
				++at;
				continue;
			}
			if (c == quote || c == '\n' || c == '\r' || c == '\f')
				quote = 0; // CSS bad-string token ends at newline
			continue;
		}
		if (c == '"' || c == '\'') {
			quote = c;
			continue;
		}
		if (c == '\\' && at < source.length) {
			++at;
			continue;
		}
		if (c == '/' && at < source.length && source[at] == '*') {
			--at;
			comment(source, at);
			continue;
		}
		if (c == '(' || c == '[' || c == '{') {
			if (depth == stack.length)
				return fail(issue, CssProblem.limit, at, "Inline declaration nesting limit");
			stack[depth++] = c;
			continue;
		}
		if (c == ')' || c == ']' || c == '}') {
			const expected = c == ')' ? '(' : c == ']' ? '[' : '{';
			if (depth && stack[depth - 1] == expected)
				--depth;
			continue; // Unmatched close is a token; strict parser diagnoses it.
		}
		if (c == ';' && !depth)
			return true;
	}
	// Unclosed components consume the remaining input; the strict parser
	// validates (and rejects, if malformed) this final declaration.
	return true;
}

bool parseLocalInlineDeclarations(const(char)[] source, ref StyleSheet destination,
		out CssDiagnostic issue, out LocalInlineReport report, CssLimits limits = CssLimits.init) nothrow
{
	report = LocalInlineReport.init;
	// Fast path for well-formed style attributes (the common case).
	if (parseInlineDeclarations(source, destination, issue, limits)) {
		report.acceptedDeclarations = destination.declarations.length;
		return true;
	}
	if (issue.problem != CssProblem.syntax && issue.problem != CssProblem.unsupported)
		return false;
	if (source.length > 1024 * 1024 || source.length > limits.maxSourceBytes)
		return fail(issue, CssProblem.limit, 0, "Inline declaration source limit");
	// A temporary filtered byte buffer remains bounded by the original
	// source. Accepted declarations retain their exact source values/order.
	auto filtered = cast(char*) malloc(source.length ? source.length : 1);
	if (filtered is null)
		return fail(issue, CssProblem.allocation, 0, "Inline declaration recovery allocation");
	scope (exit)
		free(filtered);
	size_t at, used, visited;
	if (source.length >= 3 && byteEqual(source[0 .. 3], "\xEF\xBB\xBF"))
		at = 3;
	while (at < source.length) {
		trivia(source, at);
		if (at == source.length)
			break;
		if (++visited > 65536)
			return fail(issue, CssProblem.limit, at, "Inline declaration recovery work limit");
		const begin = at;
		if (!nextDeclaration(source, at, issue))
			return false;
		StyleSheet single;
		scope (exit)
			single = null;
		CssDiagnostic part;
		if (!parseInlineDeclarations(source[begin .. at], single, part, limits)) {
			if (part.problem != CssProblem.syntax && part.problem != CssProblem.unsupported) {
				issue = part;
				issue.byteOffset += begin;
				return false;
			}
			skipped(report, part.problem, begin + part.byteOffset);
			continue;
		}
		if (single.declarations.length) {
			memcpy(filtered + used, source.ptr + begin, at - begin);
			used += at - begin;
			report.acceptedDeclarations += single.declarations.length;
		}
	}
	return parseInlineDeclarations(filtered[0 .. used], destination, issue, limits);
}
