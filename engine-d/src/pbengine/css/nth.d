// CSS An+B microsyntax used by :nth-child and :nth-last-child.
// The optional CSS4 "of <selector-list>" form is explicitly unsupported.
module pbengine.css.nth;

import pbengine.css.syntax : whitespace;
import pbengine.dom : asciiEqual, asciiLower;

package enum NthResult : ubyte {
	ok,
	syntax,
	unsupported,
	limit
}

private struct Cursor {
	const(char)[] text;
	size_t at;
pure nothrow @nogc @safe:
	@property bool end() const
	{
		return at == text.length;
	}

	@property char peek() const
	{
		return end ? '\0' : text[at];
	}

	bool comment()
	{
		at += 2;
		while (at + 1 < text.length) {
			if (text[at] == '*' && text[at + 1] == '/') {
				at += 2;
				return true;
			}
			++at;
		}
		return false;
	}

	bool trivia()
	{
		while (!end) {
			if (whitespace(peek)) {
				++at;
				continue;
			}
			if (peek == '/' && at + 1 < text.length && text[at + 1] == '*') {
				if (!comment())
					return false;
				continue;
			}
			break;
		}
		return true;
	}

	int sign()
	{
		if (peek == '+') {
			++at;
			return 1;
		}
		if (peek == '-') {
			++at;
			return -1;
		}
		return 0;
	}

	bool magnitude(out uint value, out bool present)
	{
		value = 0;
		present = false;
		while (peek >= '0' && peek <= '9') {
			present = true;
			const d = cast(uint)(peek - '0');
			if (value > (2147483648u - d) / 10)
				return false;
			value = value * 10 + d;
			++at;
		}
		return true;
	}

	NthResult finish()
	{
		if (!trivia())
			return NthResult.syntax;
		if (end)
			return NthResult.ok;
		const rest = text[at .. $];
		if (rest.length >= 2 && asciiEqual(rest[0 .. 2], "of")
				&& (rest.length == 2 || whitespace(rest[2]) || rest[2] == '/'))
			return NthResult.unsupported;
		return NthResult.syntax;
	}
}

private pure nothrow @nogc @safe bool signedValue(uint magnitude, int sign, out int value)
{
	if (sign < 0) {
		value = cast(int)-cast(long) magnitude;
		return true;
	}
	if (magnitude > int.max)
		return false;
	value = cast(int) magnitude;
	return true;
}

package NthResult parseAnB(const(char)[] source, out int a, out int b) pure nothrow @nogc @safe
{
	Cursor cursor = Cursor(source);
	if (!cursor.trivia() || cursor.end)
		return NthResult.syntax;
	// Keywords are whole tokens, not prefixes such as oddball.
	auto rest = source[cursor.at .. $];
	if (rest.length >= 3 && asciiEqual(rest[0 .. 3], "odd")) {
		cursor.at += 3;
		a = 2;
		b = 1;
		return cursor.finish();
	}
	if (rest.length >= 4 && asciiEqual(rest[0 .. 4], "even")) {
		cursor.at += 4;
		a = 2;
		b = 0;
		return cursor.finish();
	}
	const sign = cursor.sign();
	uint coefficient;
	bool digits;
	if (!cursor.magnitude(coefficient, digits))
		return NthResult.limit;
	if (asciiLower(cursor.peek) == 'n') {
		++cursor.at;
		if (!signedValue(digits ? coefficient : 1, sign, a))
			return NthResult.limit;
		if (!cursor.trivia())
			return NthResult.syntax;
		if (cursor.end)
			return NthResult.ok;
		const offsetSign = cursor.sign();
		if (!offsetSign)
			return cursor.finish();
		if (!cursor.trivia())
			return NthResult.syntax;
		uint offset;
		bool offsetDigits;
		if (!cursor.magnitude(offset, offsetDigits))
			return NthResult.limit;
		if (!offsetDigits)
			return NthResult.syntax;
		if (!signedValue(offset, offsetSign, b))
			return NthResult.limit;
		return cursor.finish();
	}
	if (!digits)
		return NthResult.syntax;
	if (!signedValue(coefficient, sign, b))
		return NthResult.limit;
	return cursor.finish();
}

package pure nothrow @nogc @safe bool matchesAnB(uint oneBased, int a, int b)
{
	if (!a)
		return cast(long) oneBased == b;
	const difference = cast(long) oneBased - b;
	return difference % a == 0 && difference / a >= 0;
}
