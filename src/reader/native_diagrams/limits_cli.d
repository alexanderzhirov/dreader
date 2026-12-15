/// Cache-policy CLI adapter shared by cold and warm Mermaid workers.
module reader.native_diagrams.limits_cli;

import reader.native_diagrams.eviction : CacheLimits, validLimits;
import core.stdc.stdio : snprintf;

private bool decimal(T)(const(char)* input, out T value) nothrow @nogc
{
	static assert(T.min == 0);
	if (input is null || !input[0])
		return false;
	// An unsigned 64-bit number needs at most 20 decimal digits.
	foreach (i; 0 .. 21) {
		const c = input[i];
		if (!c)
			return i != 0;
		if (c < '0' || c > '9')
			return false;
		const digit = cast(T)(c - '0');
		if (value > (T.max - digit) / 10)
			return false;
		value = value * 10 + digit;
	}
	return false;
}

bool parseCacheLimits(const(char)* bytes, const(char)* entries, out CacheLimits result) nothrow @nogc
{
	CacheLimits parsed;
	if (!decimal(bytes, parsed.maxBytes) || !decimal(entries,
			parsed.maxEntries) || !validLimits(parsed))
		return false;
	result = parsed;
	return true;
}

struct CacheLimitArguments {
	char[32] bytes;
	char[16] entries;
	bool format(CacheLimits limits) nothrow @nogc
	{
		if (!validLimits(limits))
			return false;
		const bn = snprintf(bytes.ptr, bytes.length, "%llu", limits.maxBytes);
		const en = snprintf(entries.ptr, entries.length, "%u", limits.maxEntries);
		return bn > 0 && bn < bytes.length && en > 0 && en < entries.length;
	}
}
