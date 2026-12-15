/// Error-recovering stylesheet ingestion for static local documents.
/// The strict parser is still exposed independently; an unsupported CSS
/// rule is discarded in its entirety and counted, never silently matched.
module pbengine.css.local;

import pbengine.css.model;
import pbengine.css.parser : parseStylesheet;
import pbengine.css.syntax : whitespace;
import pbengine.dom : byteEqual;
import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcpy;

struct LocalCssReport {
	size_t acceptedRules, unsupportedRules, invalidRules, atRules;
	/// The `@keyframes` subset of `atRules`: animation only, nothing a
	/// static picture would show.
	size_t animationRules;
	size_t firstSkippedOffset;
	CssProblem firstSkippedProblem;
}

private void skipped(ref LocalCssReport report, size_t offset, CssProblem problem) nothrow
{
	if (!report.unsupportedRules && !report.invalidRules && !report.atRules) {
		report.firstSkippedOffset = offset;
		report.firstSkippedProblem = problem;
	}
}

private bool skipComment(const(char)[] s, ref size_t p) nothrow
{
	if (p + 1 >= s.length || s[p] != '/' || s[p + 1] != '*')
		return false;
	p += 2;
	while (p + 1 < s.length && !(s[p] == '*' && s[p + 1] == '/'))
		++p;
	if (p + 1 >= s.length) {
		p = s.length;
		return false;
	}
	p += 2;
	return true;
}

private bool leading(const(char)[] s, ref size_t p, out CssDiagnostic issue) nothrow
{
	while (p < s.length) {
		if (whitespace(s[p])) {
			++p;
			continue;
		}
		if (p + 1 < s.length && s[p] == '/' && s[p + 1] == '*') {
			if (!skipComment(s, p))
				return fail(issue, CssProblem.syntax, p, "Unclosed stylesheet comment");
			continue;
		}
		break;
	}
	return true;
}

/// Consume one qualified rule or at-rule, respecting nested braces, comments,
/// quoted strings, escapes and parenthesized values. No CSS is executed.
private bool nextRule(const(char)[] s, ref size_t p, bool atRule, out CssDiagnostic issue) nothrow
{
	size_t opens;
	char[128] nesting;
	char quote = 0;
	bool block;
	while (p < s.length) {
		const c = s[p++];
		if (quote) {
			if (c == '\\') {
				if (p == s.length)
					return fail(issue, CssProblem.syntax, p, "Unclosed CSS string escape");
				++p;
			} else if (c == quote)
				quote = 0;
			continue;
		}
		if (c == '"' || c == '\'') {
			quote = c;
			continue;
		}
		if (c == '\\') {
			if (p < s.length)
				++p;
			continue;
		}
		if (c == '/' && p < s.length && s[p] == '*') {
			--p;
			if (!skipComment(s, p))
				return fail(issue, CssProblem.syntax, p, "Unclosed stylesheet comment");
			continue;
		}
		if (c == '{' || c == '(' || c == '[') {
			if (opens == nesting.length)
				return fail(issue, CssProblem.limit, p, "CSS nesting limit");
			if (!opens && c == '{')
				block = true;
			nesting[opens++] = c;
			continue;
		}
		if (c == '}' || c == ')' || c == ']') {
			if (!opens || nesting[opens - 1] != (c == '}' ? '{' : c == ')' ? '(' : '['))
				return fail(issue, CssProblem.syntax, p - 1, "Unbalanced stylesheet rule");
			--opens;
			if (!opens && c == '}' && block)
				return true;
			continue;
		}
		if (!opens && c == ';' && !block && atRule)
			return true;
	}
	if (quote || opens || !atRule)
		return fail(issue, CssProblem.syntax, p, "Incomplete stylesheet rule");
	// At-rule without trailing semicolon at EOF: ignored static feature.
	return true;
}

bool parseLocalStylesheet(const(char)[] source, ref StyleSheet destination,
		out CssDiagnostic issue, out LocalCssReport report, CssLimits limits = CssLimits.init) nothrow
{
	report = LocalCssReport.init;
	issue = CssDiagnostic.init;
	if (source.length > limits.maxSourceBytes || source.length > 1024 * 1024)
		return fail(issue, CssProblem.limit, 0, "Local stylesheet byte limit");
	auto bytes = cast(char*) malloc(source.length ? source.length : 1);
	if (bytes is null)
		return fail(issue, CssProblem.allocation, 0, "Local stylesheet buffer allocation");
	scope (exit)
		free(bytes);
	size_t used, p, ruleCount;
	if (source.length >= 3 && byteEqual(source[0 .. 3], "\xEF\xBB\xBF"))
		p = 3;
	while (p < source.length) {
		if (!leading(source, p, issue))
			return false;
		if (p == source.length)
			break;
		if (++ruleCount > limits.maxRules)
			return fail(issue, CssProblem.limit, p, "Local stylesheet rule limit");
		const begin = p;
		const atRule = source[p] == '@';
		if (!nextRule(source, p, atRule, issue))
			return false;
		if (atRule) {
			skipped(report, begin, CssProblem.unsupported);
			++report.atRules;
			if (keyframesRule(source[begin .. p]))
				++report.animationRules;
			continue;
		}
		StyleSheet single;
		scope (exit)
			single = null;
		CssDiagnostic part;
		if (!parseStylesheet(source[begin .. p], single, part, limits)) {
			if (part.problem != CssProblem.unsupported && part.problem != CssProblem.syntax) {
				issue = part;
				issue.byteOffset += begin;
				return false;
			}
			skipped(report, begin + part.byteOffset, part.problem);
			if (part.problem == CssProblem.unsupported)
				++report.unsupportedRules;
			else
				++report.invalidRules;
			continue;
		}
		memcpy(bytes + used, source.ptr + begin, p - begin);
		used += p - begin;
		++report.acceptedRules;
	}
	return parseStylesheet(bytes[0 .. used], destination, issue, limits);
}

/// `@keyframes` (also with a vendor prefix), ASCII case-insensitive.
private bool keyframesRule(const(char)[] rule) nothrow @nogc pure @safe
{
	if (!rule.length || rule[0] != '@')
		return false;
	auto name = rule[1 .. $];
	foreach (prefix; ["-webkit-", "-moz-", "-o-"])
		if (name.length >= prefix.length && asciiLower(name[0 .. prefix.length], prefix)) {
			name = name[prefix.length .. $];
			break;
		}
	enum word = "keyframes";
	return name.length > word.length && asciiLower(name[0 .. word.length], word)
		&& (name[word.length] == ' ' || name[word.length] == '\t'
				|| name[word.length] == '\n' || name[word.length] == '\r'
				|| name[word.length] == '\f');
}

private bool asciiLower(const(char)[] text, string lower) nothrow @nogc pure @safe
{
	foreach (i, c; text)
		if ((c >= 'A' && c <= 'Z' ? cast(char)(c + 32) : c) != lower[i])
			return false;
	return true;
}

unittest {
	assert(keyframesRule("@keyframes dash{to{x:0}}") && keyframesRule("@-webkit-KEYFRAMES a{}"));
	assert(!keyframesRule("@media print{}")
			&& !keyframesRule("@keyframesx{}") && !keyframesRule("keyframes a{}"));
}

/// Return a malloc-owned NUL-separated list of valid qualified rule sources.
/// This is a local CSSOM subset: unsupported at-rules are not interpreted.
bool collectCssRules(const(char)[] source, bool strictSingle, out char* output,
		out size_t length, out CssDiagnostic issue, out LocalCssReport report) nothrow
{
	output = null;
	length = 0;
	issue = CssDiagnostic.init;
	report = LocalCssReport.init;
	if (source.length > 1024 * 1024)
		return fail(issue, CssProblem.limit, 0, "CSSOM source limit");
	// Each copied rule replaces at least a boundary (or adds one final NUL).
	auto storage = cast(char*) malloc(source.length + 4097);
	if (storage is null)
		return fail(issue, CssProblem.allocation, 0, "CSSOM rule buffer");
	scope (exit)
		if (output is null)
			free(storage);
	size_t p, used, count;
	while (p < source.length) {
		if (!leading(source, p, issue))
			return false;
		if (p == source.length)
			break;
		const begin = p;
		const atRule = source[p] == '@';
		if (++count > 4096)
			return fail(issue, CssProblem.limit, p, "CSSOM rule limit");
		if (!nextRule(source, p, atRule, issue))
			return false;
		if (atRule) {
			if (strictSingle)
				return fail(issue, CssProblem.unsupported, begin, "Unsupported CSSOM at-rule");
			skipped(report, begin, CssProblem.unsupported);
			++report.atRules;
			if (keyframesRule(source[begin .. p]))
				++report.animationRules;
			continue;
		}
		StyleSheet one;
		scope (exit)
			one = null;
		CssDiagnostic d;
		if (!parseStylesheet(source[begin .. p], one, d) || one.rules.length != 1) {
			if (strictSingle || d.problem == CssProblem.limit || d.problem == CssProblem.allocation) {
				issue = d;
				issue.byteOffset += begin;
				return false;
			}
			skipped(report, begin + d.byteOffset, d.problem);
			if (d.problem == CssProblem.unsupported)
				++report.unsupportedRules;
			else
				++report.invalidRules;
			continue;
		}
		memcpy(storage + used, source.ptr + begin, p - begin);
		used += p - begin;
		storage[used++] = 0;
		++report.acceptedRules;
	}
	if (strictSingle && (count != 1 || report.acceptedRules != 1))
		return fail(issue, CssProblem.syntax, p, "Expected exactly one CSS rule");
	output = storage;
	length = used;
	return true;
}
