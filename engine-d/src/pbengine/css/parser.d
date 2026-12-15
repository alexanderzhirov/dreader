module pbengine.css.parser;
import core.exception : OutOfMemoryError;

import pbengine.css.model;
import pbengine.css.syntax;
import pbengine.css.nth : parseAnB, NthResult;
import core.stdc.stdlib : malloc, realloc, free;
import core.stdc.string : memcpy;
import pbengine.dom : asciiEqual, byteEqual, asciiLower;
import std.algorithm.comparison : max, min;
import std.range : empty;

// The syntax parser owns no strings except the target's bounded arenas.
// Comments are consumed as tokens and do not create descendant combinators.
private struct Cursor {
	const(char)[] source;
	size_t pos;
	CssDiagnostic* diagnostic;
nothrow:
	@property bool end() const
	{
		return pos == source.length;
	}

	@property char peek() const
	{
		return end ? '\0' : source[pos];
	}

	bool starts(const(char)[] s) const
	{
		return s.length <= source.length - pos && byteEqual(source[pos .. pos + s.length], s);
	}

	bool error(CssProblem p, const(char)* m)
	{
		return fail(*diagnostic, p, pos, m);
	}

	bool comment()
	{
		assert(starts("/*"));
		pos += 2;
		while (!end && !starts("*/"))
			++pos;
		if (end)
			return error(CssProblem.syntax, "Unclosed CSS comment");
		pos += 2;
		return true;
	}

	bool skipComments()
	{
		while (starts("/*"))
			if (!comment)
				return false;
		return true;
	}

	bool trivia(out bool hadWhitespace)
	{
		hadWhitespace = false;
		while (!end) {
			if (whitespace(peek)) {
				hadWhitespace = true;
				++pos;
			} else if (starts("/*")) {
				if (!comment)
					return false;
			} else
				break;
		}
		return true;
	}

	bool trivia()
	{
		bool ignored;
		return trivia(ignored);
	}

	bool beginsIdentifier() const
	{
		if (nameStart(peek))
			return true;
		return peek == '-' && pos + 1 < source.length
			&& (nameStart(source[pos + 1]) || source[pos + 1] == '-');
	}

	bool identifier(out const(char)[] value)
	{
		value = null;
		if (peek == '\\')
			return error(CssProblem.unsupported, "CSS identifier escapes are not implemented");
		if (!beginsIdentifier)
			return error(CssProblem.syntax, "CSS identifier expected");
		const start = pos++;
		while (!end && nameChar(peek))
			++pos;
		if (peek == '\\')
			return error(CssProblem.unsupported, "CSS identifier escapes are not implemented");
		value = source[start .. pos];
		return true;
	}

	bool expect(char c, const(char)* m)
	{
		if (peek != c)
			return error(CssProblem.syntax, m);
		++pos;
		return true;
	}
}

private struct SheetParser {
	Cursor cursor;
	StyleSheet sheet;
	CssLimits limits;
nothrow:

	bool store(const(char)[] value, out CssTextRef result, bool lowercase = false)
	{
		if (value.length > uint.max)
			return cursor.error(CssProblem.limit, "CSS string is too large");
		const offset = sheet.bytes.length;
		if (!sheet.bytes.append(value, limits.maxStringBytes, *cursor.diagnostic, cursor.pos))
			return false;
		if (lowercase)
			foreach (ref char c; sheet.bytes.data[offset .. sheet.bytes.length])
				c = asciiLower(c);
		result = CssTextRef(offset, cast(uint) value.length);
		return true;
	}
	// CSS attribute presence and all six value operators. ASCII i/s
	// modifiers are supported; namespace/identifier escapes are not.
	bool parseAttribute(out SelectorTest test)
	{
		++cursor.pos; // '['
		if (!cursor.trivia)
			return false;
		const(char)[] name;
		if (!cursor.identifier(name) || !store(name, test.text))
			return false;
		if (!cursor.trivia)
			return false;
		if (cursor.peek == ']') {
			++cursor.pos;
			test.kind = SelectorTestKind.attributePresent;
			return true;
		}
		if (cursor.peek == '=')
			test.kind = SelectorTestKind.attributeEquals;
		else {
			switch (cursor.peek) {
			case '~':
				test.kind = SelectorTestKind.attributeIncludes;
				break;
			case '|':
				test.kind = SelectorTestKind.attributeDashMatch;
				break;
			case '^':
				test.kind = SelectorTestKind.attributePrefix;
				break;
			case '$':
				test.kind = SelectorTestKind.attributeSuffix;
				break;
			case '*':
				test.kind = SelectorTestKind.attributeSubstring;
				break;
			default:
				return cursor.error(CssProblem.unsupported, "Unsupported CSS attribute operator");
			}
			++cursor.pos;
			if (cursor.peek != '=')
				return cursor.error(CssProblem.syntax, "Incomplete CSS attribute operator");
		}
		++cursor.pos;
		if (!cursor.trivia)
			return false;
		const(char)[] value;
		if (cursor.peek == '"' || cursor.peek == '\'') {
			const quote = cursor.peek;
			const start = ++cursor.pos;
			while (!cursor.end && cursor.peek != quote) {
				if (cursor.peek == '\\')
					return cursor.error(CssProblem.unsupported,
							"CSS attribute escapes are not implemented");
				if (cursor.peek == '\n' || cursor.peek == '\r' || cursor.peek == '\f')
					return cursor.error(CssProblem.syntax, "Newline in CSS attribute string");
				++cursor.pos;
			}
			if (cursor.end)
				return cursor.error(CssProblem.syntax, "Unclosed CSS attribute string");
			value = cursor.source[start .. cursor.pos];
			++cursor.pos;
		} else if (!cursor.identifier(value))
			return false;
		if (!store(value, test.value) || !cursor.trivia)
			return false;
		if (cursor.peek != ']') {
			const(char)[] modifier;
			if (!cursor.identifier(modifier))
				return false;
			if (asciiEqual(modifier, "i"))
				test.attributeInsensitive = true;
			else if (!asciiEqual(modifier, "s"))
				return cursor.error(CssProblem.unsupported,
						"Unsupported CSS attribute case modifier");
			if (!cursor.trivia)
				return false;
		}
		if (!cursor.expect(']', "']' expected after CSS attribute selector"))
			return false;
		return true;
	}

	bool parseNth(out SelectorTest test, bool last)
	{
		if (!cursor.expect('(', "'(' expected after CSS nth-child pseudo"))
			return false;
		const start = cursor.pos;
		// Comments can contain arbitrary closing parentheses; skip them
		// while finding the end of the microsyntax, retaining source bytes.
		while (!cursor.end && cursor.peek != ')') {
			if (cursor.starts("/*")) {
				if (!cursor.comment())
					return false;
			} else
				++cursor.pos;
		}
		if (cursor.end)
			return cursor.error(CssProblem.syntax, "Unclosed CSS nth-child pseudo");
		const result = parseAnB(cursor.source[start .. cursor.pos], test.nthA, test.nthB);
		if (result != NthResult.ok)
			return cursor.error(result == NthResult.unsupported ? CssProblem.unsupported : result == NthResult.limit
					? CssProblem.limit : CssProblem.syntax, result == NthResult.unsupported
					? "CSS nth-child 'of' selector list is unsupported" : result == NthResult.limit
					? "CSS An+B coefficient exceeds integer limit" : "Invalid CSS An+B microsyntax");
		++cursor.pos;
		test.kind = last ? SelectorTestKind.nthLastChild : SelectorTestKind.nthChild;
		return true;
	}

	bool parseNegation(out SelectorTest test, ref Specificity score, uint depth)
	{
		if (depth >= 16)
			return cursor.error(CssProblem.limit, "CSS pseudo selector nesting limit");
		if (!cursor.expect('(', "'(' expected after CSS not pseudo") || !cursor.trivia)
			return false;
		CompoundSelector[64] alternatives;
		uint count;
		Specificity highest;
		// CSS4 :not accepts selector lists. This intentionally supports
		// compound alternatives only (no combinators), including nested
		// supported pseudos. Specificity is the maximum argument specificity.
		while (true) {
			if (count >= alternatives.length)
				return cursor.error(CssProblem.limit, "CSS not alternative limit");
			Specificity candidate;
			if (!compoundData(Combinator.none, candidate, alternatives[count], depth + 1))
				return false;
			if (count == 0 || compareSpecificity(candidate, highest) > 0)
				highest = candidate;
			++count;
			if (!cursor.trivia)
				return false;
			if (cursor.peek == ')') {
				++cursor.pos;
				break;
			}
			if (cursor.peek != ',')
				return cursor.error(cursor.end ? CssProblem.syntax : CssProblem.unsupported, cursor.end
						? "Unclosed CSS not pseudo" : "CSS not combinators are unsupported");
			++cursor.pos;
			if (!cursor.trivia)
				return false;
		}
		if (count > limits.maxCompounds - sheet.compounds.length - sheet.negations.length)
			return cursor.error(CssProblem.limit, "CSS compound storage limit exceeded");
		test.kind = SelectorTestKind.negation;
		test.firstNegation = sheet.negations.length;
		test.negationCount = count;
		if (!sheet.negations.append(alternatives[0 .. count],
				limits.maxCompounds, *cursor.diagnostic, cursor.pos))
			return false;
		score.ids += highest.ids;
		score.classes += highest.classes;
		score.tags += highest.tags;
		return true;
	}

	bool compoundData(Combinator relation, ref Specificity score,
			out CompoundSelector compound, uint depth)
	{
		compound.relation = relation;
		// Keep each compound's tests contiguous even when a nested :not()
		// appends its own tests to the shared arena first. Normal small
		// selectors stay on the stack; larger ones grow a limited buffer.
		SelectorTest[8] small;
		SelectorTest* items = small.ptr;
		uint count, capacity = cast(uint) small.length;
		scope (exit)
			if (items != small.ptr)
				free(items);
		bool hasType;
		if (cursor.peek == '*') {
			++cursor.pos;
			hasType = true;
		} else if (cursor.beginsIdentifier) {
			const(char)[] tag;
			if (!cursor.identifier(tag) || !store(tag, compound.tag, true))
				return false;
			hasType = true;
			++score.tags;
		}
		while (true) {
			if (!cursor.skipComments)
				return false;
			const c = cursor.peek;
			SelectorTest test;
			if (c == '[') {
				if (!parseAttribute(test))
					return false;
				++score.classes;
			} else if (c == ':') {
				++cursor.pos;
				const(char)[] pseudo;
				if (!cursor.identifier(pseudo))
					return false;
				if (asciiEqual(pseudo, "not")) {
					if (!parseNegation(test, score, depth))
						return false;
				} else {
					if (asciiEqual(pseudo, "root"))
						test.kind = SelectorTestKind.root;
					else if (asciiEqual(pseudo, "first-child"))
						test.kind = SelectorTestKind.firstChild;
					else if (asciiEqual(pseudo, "last-child"))
						test.kind = SelectorTestKind.lastChild;
					else if (asciiEqual(pseudo, "nth-child")) {
						if (!parseNth(test, false))
							return false;
					} else if (asciiEqual(pseudo, "nth-last-child")) {
						if (!parseNth(test, true))
							return false;
					} else
						return cursor.error(CssProblem.unsupported,
								"Unsupported CSS pseudo selector");
					++score.classes;
				}
			} else if (c == '.' || c == '#') {
				++cursor.pos;
				if (!cursor.skipComments)
					return false;
				const(char)[] name;
				if (!cursor.identifier(name) || !store(name, test.text))
					return false;
				test.kind = c == '#' ? SelectorTestKind.id : SelectorTestKind.className;
				if (c == '#')
					++score.ids;
				else
					++score.classes;
			} else
				break;
			if (count >= limits.maxTests - sheet.tests.length)
				return cursor.error(CssProblem.limit, "CSS test storage limit exceeded");
			if (count == capacity) {
				const next = min(limits.maxTests, capacity * 2);
				SelectorTest* allocation;
				if (items == small.ptr) {
					allocation = cast(SelectorTest*) malloc(cast(size_t) next * SelectorTest.sizeof);
					if (allocation !is null)
						memcpy(allocation, small.ptr, cast(size_t) count * SelectorTest.sizeof);
				} else
					allocation = cast(SelectorTest*) realloc(items,
							cast(size_t) next * SelectorTest.sizeof);
				if (allocation is null)
					return cursor.error(CssProblem.allocation, "CSS compound allocation failed");
				items = allocation;
				capacity = next;
			}
			items[count++] = test;
		}
		if (!hasType && !count) {
			if (cursor.peek == ':' || cursor.peek == '[' || cursor.peek == '+'
					|| cursor.peek == '~' || cursor.peek == '|' || cursor.peek == '\\')
				return cursor.error(CssProblem.unsupported, "Unsupported CSS selector syntax");
			return cursor.error(CssProblem.syntax, "Empty CSS compound selector");
		}
		compound.firstTest = sheet.tests.length;
		compound.testCount = count;
		return sheet.tests.append(items[0 .. count], limits.maxTests,
				*cursor.diagnostic, cursor.pos);
	}

	bool parseCompound(Combinator relation, ref Specificity score)
	{
		CompoundSelector compound;
		if (!compoundData(relation, score, compound, 0))
			return false;
		if (sheet.compounds.length + sheet.negations.length >= limits.maxCompounds)
			return cursor.error(CssProblem.limit, "CSS compound storage limit exceeded");
		return sheet.compounds.push(compound, limits.maxCompounds,
				*cursor.diagnostic, cursor.pos);
	}

	bool parseSelector()
	{
		Selector selector;
		selector.firstCompound = sheet.compounds.length;
		Combinator relation;
		while (true) {
			if (selector.compoundCount >= limits.maxCompoundsPerSelector)
				return cursor.error(CssProblem.limit, "Selector has too many compounds");
			if (!parseCompound(relation, selector.specificity))
				return false;
			++selector.compoundCount;
			bool space;
			if (!cursor.trivia(space))
				return false;
			if (cursor.end || cursor.peek == ',' || cursor.peek == '{')
				break;
			if (cursor.peek == '>') {
				relation = Combinator.child;
				++cursor.pos;
				if (!cursor.trivia)
					return false;
			} else if (cursor.peek == '+' || cursor.peek == '~'
					|| cursor.peek == '|' || cursor.peek == '\\') {
				return cursor.error(CssProblem.unsupported, "Unsupported CSS selector syntax");
			} else if (space)
				relation = Combinator.descendant;
			else
				return cursor.error(CssProblem.syntax, "CSS combinator expected");
		}
		return sheet.selectorStore.push(selector, limits.maxSelectors,
				*cursor.diagnostic, cursor.pos);
	}

	// Scan one declaration value, respecting strings, comments and balanced
	// function/bracket arguments. Preserve raw value bytes, excluding outer
	// whitespace/comments and optional trailing !important.
	bool declarationValue(out const(char)[] value, out bool important, bool inlineStyle)
	{
		value = null;
		important = false;
		if (!cursor.trivia)
			return false;
		const begin = cursor.pos;
		size_t valueEnd = begin, bang = size_t.max, beforeBang = begin;
		char[64] bracketStack;
		uint depth;
		while (!cursor.end) {
			const c = cursor.peek;
			if (depth == 0 && (c == ';' || c == '}'))
				break;
			if (cursor.starts("/*")) {
				if (!cursor.comment)
					return false;
				continue;
			}
			if (depth == 0 && whitespace(c)) {
				++cursor.pos;
				continue;
			}
			if (c == '"' || c == '\'') {
				++cursor.pos;
				bool closed;
				while (!cursor.end) {
					const inside = cursor.peek;
					++cursor.pos;
					if (inside == c) {
						closed = true;
						break;
					}
					if (inside == '\\') {
						if (cursor.end)
							break;
						if (cursor.peek == '\r') {
							++cursor.pos;
							if (cursor.peek == '\n')
								++cursor.pos;
						} else
							++cursor.pos;
					} else if (inside == '\n' || inside == '\r' || inside == '\f')
						return cursor.error(CssProblem.syntax, "Unescaped newline in CSS string");
					else if (inside == '\0')
						return cursor.error(CssProblem.syntax, "NUL in CSS string");
				}
				if (!closed)
					return cursor.error(CssProblem.syntax, "Unclosed CSS string");
				valueEnd = cursor.pos;
				continue;
			}
			if (c == '\\') {
				++cursor.pos;
				if (cursor.end || cursor.peek == '\n' || cursor.peek == '\r' || cursor.peek == '\f')
					return cursor.error(CssProblem.syntax, "Invalid CSS value escape");
				++cursor.pos;
				valueEnd = cursor.pos;
				continue;
			}
			if (c == '(' || c == '[') {
				if (depth == bracketStack.length)
					return cursor.error(CssProblem.limit, "CSS value nesting too deep");
				bracketStack[depth++] = c;
			} else if (c == ')' || c == ']') {
				if (!depth || bracketStack[depth - 1] != (c == ')' ? '(' : '['))
					return cursor.error(CssProblem.syntax, "Unbalanced CSS value");
				--depth;
			} else if (c == '{' || c == '}') {
				return cursor.error(CssProblem.unsupported,
						"CSS blocks inside declaration values are unsupported");
			} else if (c == '\0' || cast(ubyte) c < 0x20 && !whitespace(c) || c == 0x7F) {
				return cursor.error(CssProblem.syntax, "Control byte in CSS value");
			} else if (c == '!' && depth == 0) {
				bang = cursor.pos;
				beforeBang = valueEnd;
			}
			++cursor.pos;
			valueEnd = cursor.pos;
		}
		if (depth)
			return cursor.error(CssProblem.syntax, "Unclosed CSS value function or bracket");
		if (inlineStyle && cursor.peek == '}')
			return cursor.error(CssProblem.syntax, "Unexpected brace in inline style");

		if (bang != size_t.max) {
			// Parse only the suffix through a private cursor; don't affect
			// the diagnostic on a valid non-important value such as a string.
			CssDiagnostic scratch;
			Cursor suffix = Cursor(cursor.source[bang + 1 .. valueEnd], 0, &scratch);
			if (suffix.trivia && suffix.beginsIdentifier) {
				const(char)[] word;
				if (suffix.identifier(word) && asciiEqual(word, "important")
						&& suffix.trivia && suffix.end) {
					important = true;
					valueEnd = beforeBang;
				}
			}
		}
		value = cursor.source[begin .. valueEnd];
		return true;
	}

	bool declarations(bool inlineStyle)
	{
		while (true) {
			if (!cursor.trivia)
				return false;
			if (cursor.end) {
				if (inlineStyle)
					return true;
				return cursor.error(CssProblem.syntax, "Unclosed CSS declaration block");
			}
			if (cursor.peek == ';') {
				++cursor.pos;
				continue;
			}
			if (cursor.peek == '}') {
				if (!inlineStyle) {
					++cursor.pos;
					return true;
				}
				return cursor.error(CssProblem.syntax, "Unexpected closing brace in inline style");
			}
			if (cursor.peek == '@')
				return cursor.error(CssProblem.unsupported,
						"CSS at-rules inside declarations are unsupported");
			const(char)[] property;
			if (!cursor.identifier(property) || !cursor.trivia
					|| !cursor.expect(':', "':' expected after CSS property"))
				return false;
			Declaration d;
			const(char)[] value;
			if (!declarationValue(value, d.important, inlineStyle))
				return false;
			if (value.empty && !customProperty(property))
				return cursor.error(CssProblem.syntax, "Empty CSS declaration");
			if (!store(property, d.property, !customProperty(property))
					|| !store(value, d.value) || !sheet.declarationStore.push(d,
						limits.maxDeclarations, *cursor.diagnostic, cursor.pos))
				return false;
			if (cursor.peek == ';')
				++cursor.pos;
		}
	}

	bool stylesheet()
	{
		while (true) {
			if (!cursor.trivia)
				return false;
			if (cursor.end)
				return true;
			if (cursor.peek == '@')
				return cursor.error(CssProblem.unsupported, "CSS at-rules are not implemented");
			Rule rule;
			rule.firstSelector = sheet.selectorStore.length;
			do {
				if (rule.selectorCount != 0) {
					++cursor.pos;
					if (!cursor.trivia)
						return false;
				}
				if (!parseSelector)
					return false;
				++rule.selectorCount;
			}
			while (cursor.peek == ',');
			if (!cursor.expect('{', "'{' expected after CSS selector"))
				return false;
			rule.firstDeclaration = sheet.declarationStore.length;
			if (!declarations(false))
				return false;
			rule.declarationCount = sheet.declarationStore.length - rule.firstDeclaration;
			if (!sheet.ruleStore.push(rule, limits.maxRules, *cursor.diagnostic, cursor.pos))
				return false;
		}
	}
}

private CssLimits bounded(CssLimits limit) nothrow
{
	// User configuration may tighten, never remove the hard storage limits.
	const ceiling = CssLimits.init;
	limit.maxSourceBytes = min(limit.maxSourceBytes, ceiling.maxSourceBytes);
	limit.maxRules = min(limit.maxRules, ceiling.maxRules);
	limit.maxSelectors = min(limit.maxSelectors, ceiling.maxSelectors);
	limit.maxCompounds = min(limit.maxCompounds, ceiling.maxCompounds);
	limit.maxTests = min(limit.maxTests, ceiling.maxTests);
	limit.maxDeclarations = min(limit.maxDeclarations, ceiling.maxDeclarations);
	limit.maxStringBytes = min(limit.maxStringBytes, ceiling.maxStringBytes);
	limit.maxCompoundsPerSelector = min(limit.maxCompoundsPerSelector,
			ceiling.maxCompoundsPerSelector);
	return limit;
}

/// CSS sources are UTF-8; reject malformed scalar encodings and NUL
/// rather than silently generating invalid identifiers/values.
private bool checkUtf8(const(char)[] source, out CssDiagnostic issue) nothrow
{
	size_t i;
	while (i < source.length) {
		const first = cast(ubyte) source[i];
		if (first == 0)
			return fail(issue, CssProblem.syntax, i, "NUL in CSS source");
		if (first < 0x80) {
			++i;
			continue;
		}
		uint n, scalar, minimum;
		if (first >= 0xC2 && first <= 0xDF) {
			n = 2;
			scalar = first & 31;
			minimum = 0x80;
		} else if (first >= 0xE0 && first <= 0xEF) {
			n = 3;
			scalar = first & 15;
			minimum = 0x800;
		} else if (first >= 0xF0 && first <= 0xF4) {
			n = 4;
			scalar = first & 7;
			minimum = 0x10000;
		} else
			return fail(issue, CssProblem.syntax, i, "Invalid UTF-8 in CSS source");
		if (n > source.length - i)
			return fail(issue, CssProblem.syntax, i, "Truncated UTF-8 in CSS source");
		foreach (j; 1 .. n) {
			const octet = cast(ubyte) source[i + j];
			if ((octet & 0xC0) != 0x80)
				return fail(issue, CssProblem.syntax, i + j,
						"Invalid UTF-8 continuation in CSS source");
			scalar = (scalar << 6) | (octet & 63);
		}
		if (scalar < minimum || scalar > 0x10FFFF || (scalar >= 0xD800 && scalar <= 0xDFFF))
			return fail(issue, CssProblem.syntax, i, "Invalid UTF-8 scalar in CSS source");
		i += n;
	}
	return true;
}

private bool parseCss(const(char)[] source, ref StyleSheet destination,
		out CssDiagnostic issue, CssLimits limits, bool inlineStyle) nothrow
{
	issue = CssDiagnostic.init;
	limits = bounded(limits);
	if (source.length > limits.maxSourceBytes)
		return fail(issue, CssProblem.limit, 0, "CSS source exceeds size limit");
	if (!checkUtf8(source, issue))
		return false;
	StyleSheet temporary;
	try
		temporary = new StyleSheet;
	catch (OutOfMemoryError) {
		return fail(issue, CssProblem.allocation, 0, "CSS stylesheet allocation failed");
	}
	const start = source.length >= 3 && byteEqual(source[0 .. 3], "\xEF\xBB\xBF")
		? cast(size_t) 3 : cast(size_t) 0;
	SheetParser parser = SheetParser(Cursor(source, start, &issue), temporary, limits);
	if (!(inlineStyle ? parser.declarations(true) : parser.stylesheet()))
		return false;
	import pbengine.css.selector_index : SelectorIndex, minIndexedSelectors;

	if (temporary.selectors.length >= minIndexedSelectors)
		temporary.index = SelectorIndex.build(temporary);
	destination = temporary;
	return true;
}

/// Parse local author CSS. A failure is explicit and transactional; subset
/// unsupported syntax never silently matches another selector.
bool parseStylesheet(const(char)[] source, ref StyleSheet destination,
		out CssDiagnostic issue, CssLimits limits = CssLimits.init) nothrow
{
	return parseCss(source, destination, issue, limits, false);
}

/// Also used by the inline style cascade. Result has declarations only.
bool parseInlineDeclarations(const(char)[] source, ref StyleSheet destination,
		out CssDiagnostic issue, CssLimits limits = CssLimits.init) nothrow
{
	return parseCss(source, destination, issue, limits, true);
}
