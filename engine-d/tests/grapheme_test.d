// Unicode 16.0 normative break test and JavaScript Segmenter ABI regression.
module grapheme_test;
import pbengine.webplatform.grapheme : Grapheme, GraphemeCursor;
import pbengine.webplatform.grapheme.binding : bindGraphemeSegmenter;
import pbengine.js : JsVm, JsResult;
import core.stdc.stdio : fopen, fclose, fgets, printf, puts;
import core.stdc.string : strlen;

private bool hexDigit(char c, out uint n) @nogc nothrow
{
	if (c >= '0' && c <= '9') {
		n = cast(uint)(c - '0');
		return true;
	}
	if (c >= 'A' && c <= 'F') {
		n = cast(uint)(c - 'A' + 10);
		return true;
	}
	return false;
}

private bool encode(uint c, char[] bytes, ref size_t size) @nogc nothrow
{
	uint n = c < 0x80 ? 1 : c < 0x800 ? 2 : c < 0x10000 ? 3 : 4;
	if (c > 0x10FFFF || bytes.length - size < n)
		return false;
	foreach (i; 1 .. n) {
		bytes[size + n - i] = cast(char)(0x80 | (c & 63));
		c >>= 6;
	}
	bytes[size] = cast(char)((n == 1 ? 0 : n == 2 ? 0xC0 : n == 3 ? 0xE0 : 0xF0) | c);
	size += n;
	return true;
}

private bool conformanceLine(const(char)[] line) @nogc nothrow
{
	char[2048] input;
	uint[512] byteEnds, unitEnds;
	size_t size, expected;
	uint units;
	while (line.length) {
		if (line[0] == ' ' || line[0] == '\t' || line[0] == '\r' || line[0] == '\n') {
			line = line[1 .. $];
			continue;
		}
		if (line[0] == '/' || line[0] == '*') {
			if (line[0] == '/' && size) {
				if (expected == byteEnds.length)
					return false;
				byteEnds[expected] = cast(uint) size;
				unitEnds[expected++] = units;
			}
			line = line[1 .. $];
			continue;
		}
		uint cp, n;
		if (!hexDigit(line[0], n))
			return false;
		while (line.length && hexDigit(line[0], n)) {
			if (cp > 0xFFFFF)
				return false;
			cp = cp * 16 + n;
			line = line[1 .. $];
		}
		if (!encode(cp, input[], size))
			return false;
		units += cp > 0xFFFF ? 2 : 1;
	}
	GraphemeCursor cursor;
	cursor.input = input[0 .. size];
	Grapheme cluster;
	size_t seen, lastByte;
	uint lastUnit;
	while (cursor.next(cluster)) {
		if (seen >= expected || cluster.byteStart != lastByte || cluster.utf16Start != lastUnit
				|| cluster.byteEnd != byteEnds[seen] || cluster.utf16End != unitEnds[seen])
			return false;
		lastByte = cluster.byteEnd;
		lastUnit = cluster.utf16End;
		++seen;
	}
	return !cursor.failed && seen == expected && lastByte == size && lastUnit == units;
}

private int run(int argc, char** argv)
{
	if (argc != 2) {
		puts("usage: grapheme-test UCD-CONFORMANCE.txt");
		return 2;
	}
	auto file = fopen(argv[1], "r");
	if (file is null)
		return 1;
	scope (exit)
		fclose(file);
	char[4096] line;
	size_t cases, rows;
	while (fgets(line.ptr, cast(int) line.length, file) !is null) {
		++rows;
		auto text = line[0 .. strlen(line.ptr)];
		if (!text.length || text[0] == '#')
			continue;
		if (!conformanceLine(text)) {
			printf("FAIL UAX #29 conformance row=%zu case=%zu: %s", rows, cases + 1, line.ptr);
			return 1;
		}
		++cases;
	}
	if (cases != 1093) {
		printf("FAIL conformance count=%zu\n", cases);
		return 1;
	}
	GraphemeCursor invalid;
	invalid.input = "\xC0\x80";
	Grapheme g;
	if (invalid.next(g) || !invalid.failed) {
		puts("FAIL invalid UTF-8");
		return 1;
	}
	printf("PASS Unicode 16.0 extended grapheme UAX #29, %zu official cases\n", cases);

	auto vm = new JsVm;
	scope (exit)
		vm.close();
	JsResult result;
	if (!vm.open() || !bindGraphemeSegmenter(vm)) {
		puts("FAIL JS init");
		return 1;
	}
	enum source = q"JS
(() => {
 const seg=new Intl.Segmenter('ru',{granularity:'grapheme'});
 const s='A\u0301👩‍👩‍👧‍👦🇷🇺क्‍ष\r\n\uD800\u0300';
 const parts=seg.segment(s), actual=[...parts], expected=[
   ['A\u0301',0],['👩‍👩‍👧‍👦',2],['🇷🇺',13],['क्‍ष',17],['\r\n',21],['\uD800\u0300',23]
 ];
 if(JSON.stringify(actual.map(x=>[x.segment,x.index]))!==JSON.stringify(expected))
   throw Error('cluster indices differ '+JSON.stringify(actual.map(x=>[x.segment,x.index])));
 if(actual.some(x=>x.input!==s||'isWordLike' in x)||actual.map(x=>x.segment).join('')!==s)
   throw Error('segment records differ');
 if(parts.containing(3).segment!==expected[1][0]||parts.containing(17).index!==17||
    parts.containing(-1)!==undefined||parts.containing(1000)!==undefined||
    parts.containing(undefined).index!==0||[...seg.segment('')].length)
   throw Error('containing/empty');
 if([...seg.segment('\0a')].length!==2||[...seg.segment('🇦🇧🇨')].length!==2)
   throw Error('NUL/RI handling');
 let unsupported=0;
 for(const granularity of ['word','sentence','invalid']){
   try{new Intl.Segmenter(undefined,{granularity})}catch(e){if(e instanceof RangeError)++unsupported}
 }
 if(unsupported!==3||seg.resolvedOptions().granularity!=='grapheme'||
    seg.resolvedOptions().locale!=='und'||Intl.Segmenter.supportedLocalesOf(['en','ru']).length!==0)
   throw Error('unsupported features must be explicit');
 if(typeof globalThis.__pbGraphemeBoundaries!=='undefined')throw Error('native ABI leaked');
 return 'ok';
})()
JS";
	if (!vm.eval(source, result) || result.text() != "ok") {
		puts("FAIL JS Segmenter");
		return 1;
	}
	puts("PASS Intl.Segmenter records, UTF-16 indices, emoji/Indic/RI, surrogate/NUL preservation, containment and explicit unsupported granularities");
	return 0;
}

int main(string[] args)
{
	import std.string : toStringz;

	auto argv = new char*[args.length + 1];
	foreach (i, arg; args)
		argv[i] = cast(char*) arg.toStringz();
	return run(cast(int) args.length, argv.ptr);
}
