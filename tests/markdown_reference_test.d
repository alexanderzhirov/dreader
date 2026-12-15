/// Standalone regressions for native reference labels/definitions and entity data.
module reader.markdown.native.markdown_reference_test;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;

import reader.markdown.native.references : ReferenceStore, ReferenceDefinition, parseDefinition;
import reader.markdown.entities : namedEntity;
import reader.markdown.entities_data : entityData, entityNames;
import reader.markdown.text : decodeEntity;
import reader.markdown.buffer : TextBuffer;
import core.stdc.stdio : puts, printf, snprintf;

nothrow:

private bool check(bool success, const(char)* label)
{
	if (!success)
		printf("FAIL: %s\n", label);
	return success;
}

private bool entityTests()
{
	// Every packed lookup must reproduce the pinned input row, including
	// two-scalar entries and case-sensitive spellings.
	foreach (const ref row; entityData) {
		uint first, second;
		const name = entityNames[row.offset .. row.offset + row.length];
		if (!check(namedEntity(name, first, second) && first == row.first
				&& second == row.second, "named entity row"))
			return false;
	}
	uint first, second;
	if (!check(!namedEntity("&amp", first, second) && !namedEntity("&aMp;",
			first, second) && !namedEntity("&notARealEntity;", first, second),
			"unknown/prefix entities"))
		return false;
	TextBuffer b;
	scope (exit)
		b.dispose;
	decodeEntity("&NotEqualTilde;", b);
	if (!check(b.bytes == "\u2242\u0338", "two-scalar named entity"))
		return false;
	b.reset;
	decodeEntity("&#x1F600;", b);
	if (!check(b.bytes == "😀", "numeric UTF-8 supplementary entity"))
		return false;
	b.reset;
	decodeEntity("&notARealEntity;", b);
	return check(b.bytes == "&notARealEntity;", "unknown entity preserved");
}

private bool definition(const(char)[] source, const(char)[] label,
		const(char)[] destination, const(char)[] title, const(char)[] rest = null)
{
	ReferenceDefinition d;
	size_t consumed;
	if (!parseDefinition(source, d, consumed) || d.label != label
			|| d.destination != destination || d.title != title
			|| consumed > source.length || source[consumed .. $] != rest) {
		printf("FAIL definition: %.*s\n", cast(int) source.length, source.ptr);
		return false;
	}
	return true;
}

private bool definitionTests()
{
	if (!definition("[foo]: /a\nnext", "foo", "/a", "", "next")
			|| !definition("   [a\\]]: <x y> 'caption'  \npara", "a\\]", "x y", "caption", "para")
			|| !definition("[a]: <>\n", "a", "", "")
			|| !definition("[a]: /a(b(c)d) \"title\"\n", "a", "/a(b(c)d)", "title")
			|| !definition("[a]: a<b\n", "a", "a<b", "")
			|| !definition("[a]:\\n",
				"a", "\\n", "") || !definition("[foo\n  bar]:\n /x\n \"title\nline\"\ntext",
				"foo\n  bar", "/x", "title\nline", "text")
			|| !definition("[a]: /a\n  \"unclosed\n\npara", "a", "/a", "", "  \"unclosed\n\npara")
			|| !definition("[a]: /a\n\"title\" trailing\n", "a",
				"/a", "", "\"title\" trailing\n")
			|| !definition("[a]: /a\n    \"title\"\n", "a", "/a", "title"))
		return false;
	ReferenceDefinition d;
	size_t n;
	foreach (source; [
		"    [a]: /x", "\t[a]: /x", "[a[b]]: /x", "[ ]: /x", "[a]:", "[a]:\n\n/x",
		"[a]: <x", "[a]: x(y", "[a]: x)y", "[a]: /x \"title\" extra",
		"[a]: /x \"unclosed", "[a]: /x (nested(foo))", "[a\n\nb]: /x"
	])
		if (!check(!parseDefinition(source, d, n), "malformed definition literal"))
			return false;
	uint lines;
	return check(parseDefinition("[label]:", "   /dest", " \"title\"", d,
			lines) && lines == 3 && d.label == "label" && d.destination == "/dest"
			&& d.title == "title", "three-slice definition");
}

private bool referenceTests()
{
	auto refs = new ReferenceStore;
	const(char)[] dest, title;
	if (!check(refs.add("  Straße\tΣ ", "first", "title")
			&& refs.add("STRASSE\u00a0σ", "duplicate") && refs.length == 1
			&& refs.lookup("strasse ς", dest, title) && dest == "first"
			&& title == "title", "Unicode full fold and first wins"))
		return false;
	if (!check(refs.add("İ", "turkish") && refs.lookup("i\u0307", dest,
			title) && dest == "turkish", "multi-scalar case fold"))
		return false;
	if (!check(refs.add("a\\!", "escaped") && refs.lookup("A\\!", dest,
			title) && dest == "escaped" && !refs.lookup("a!", dest, title)
			&& refs.add("a&amp;b", "entity spelling") && !refs.lookup("a&b",
			dest, title), "literal label escapes and entities"))
		return false;
	if (!check(!refs.lookup("strasse\u2028σ", dest, title), "non-Zs Unicode separator"))
		return false;
	char[1000] maxLabel;
	foreach (ref c; maxLabel)
		c = 'a';
	if (!check(refs.add(maxLabel[0 .. 999], "long")
			&& refs.lookup(maxLabel[0 .. 999], dest, title) && dest == "long"
			&& !refs.lookup(maxLabel[], dest, title), "999-character limit"))
		return false;

	// Store owns all bytes and references remain valid after table growth.
	char[64] key, value;
	foreach (uint i; 0 .. 1024) {
		const keylen = snprintf(key.ptr, key.length, "key%u", i);
		const valuelen = snprintf(value.ptr, value.length, "value%u", i);
		if (!refs.add(key[0 .. keylen], value[0 .. valuelen]))
			return false;
	}
	foreach (uint i; 0 .. 1024) {
		const keylen = snprintf(key.ptr, key.length, "KEY%u", i);
		const valuelen = snprintf(value.ptr, value.length, "value%u", i);
		if (!check(refs.lookup(key[0 .. keylen], dest, title)
				&& dest == value[0 .. valuelen] && title.length == 0, "rehash / owned slices"))
			return false;
	}
	return check(!refs.failed, "reference allocation / probe status");
}

private int applicationMain()
{
	if (!entityTests() || !definitionTests() || !referenceTests())
		return 1;
	puts("PASS 2125 named entities; reference definitions, Unicode folding, ownership, bounds");
	return 0;
}
