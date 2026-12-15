/// Buckets the selectors of a parsed sheet by a key of their subject
/// (rightmost) compound — id, class or tag — so the cascade only tries
/// selectors that can possibly match an element. The key is a necessary
/// condition of the compound; every candidate is still fully matched.
module pbengine.css.selector_index;

import pbengine.css.model : StyleSheet, SelectorTestKind;
import pbengine.css.syntax : whitespace;
import pbengine.dom : Document, NodeId, asciiLower;
import std.algorithm.sorting : sort;

/// Sheets below this size keep the plain linear scan.
enum size_t minIndexedSelectors = 16;

final class SelectorIndex {
	private uint[][string] byId, byClass, byTag; // tags in ASCII lowercase
	private uint[] universal;
	private uint[] ruleOfSelector;

	/// Builds the index of a completely parsed, immutable sheet.
	static SelectorIndex build(const StyleSheet sheet) nothrow
	{
		auto index = new SelectorIndex;
		index.ruleOfSelector = new uint[sheet.selectors.length];
		foreach (ruleIndex, const ref rule; sheet.rules)
			foreach (s; rule.firstSelector .. rule.firstSelector + rule.selectorCount)
				index.ruleOfSelector[s] = cast(uint) ruleIndex;
		foreach (s, const ref selector; sheet.selectors) {
			const subject = sheet
				.selectorCompounds[selector.firstCompound + selector.compoundCount - 1];
			const(char)[] id, className;
			foreach (const ref test; sheet.selectorTests[subject.firstTest
					.. subject.firstTest + subject.testCount]) {
				if (test.kind == SelectorTestKind.id && !id.length)
					id = sheet.text(test.text);
				else if (test.kind == SelectorTestKind.className && !className.length)
					className = sheet.text(test.text);
			}
			const entry = cast(uint) s;
			if (id.length)
				index.byId[id.idup] ~= entry;
			else if (className.length)
				index.byClass[className.idup] ~= entry;
			else if (subject.tag.length)
				index.byTag[lowered(sheet.text(subject.tag))] ~= entry;
			else
				index.universal ~= entry;
		}
		return index;
	}

	/// Rule that owns a selector.
	uint ruleOf(uint selector) const pure nothrow @nogc @safe
	{
		return ruleOfSelector[selector];
	}

	/// Ascending indices of the selectors that may match `element`.
	void candidates(const Document doc, NodeId element, ref uint[] output) const nothrow
	{
		output.length = 0;
		output.assumeSafeAppend();
		output ~= universal;
		char[64] tag = void;
		const name = doc.name(element);
		if (name.length <= tag.length) {
			foreach (i, c; name)
				tag[i] = asciiLower(c);
			if (auto list = cast(string) tag[0 .. name.length] in byTag)
				output ~= *list;
		} else if (auto list = lowered(name) in byTag)
			output ~= *list;
		const(char)[] value;
		if (doc.getAttribute(element, "id", value) && value.length)
			if (auto list = cast(string) value in byId)
				output ~= *list;
		if (doc.getAttribute(element, "class", value)) {
			for (size_t begin = 0; begin < value.length;) {
				while (begin < value.length && whitespace(value[begin]))
					++begin;
				size_t end = begin;
				while (end < value.length && !whitespace(value[end]))
					++end;
				if (end > begin)
					if (auto list = cast(string) value[begin .. end] in byClass)
						output ~= *list;
				begin = end;
			}
		}
		// A class repeated in the attribute may contribute a list twice.
		output.sort();
		size_t unique;
		foreach (i, entry; output)
			if (!i || entry != output[unique - 1])
				output[unique++] = entry;
		output.length = unique;
	}

	private static string lowered(const(char)[] text) nothrow
	{
		auto result = new char[text.length];
		foreach (i, c; text)
			result[i] = asciiLower(c);
		return cast(string) result;
	}
}

unittest {
	import pbengine.css.parser : parseStylesheet;
	import pbengine.css.model : CssDiagnostic;
	import pbengine.html : parseHtml, HtmlDiagnostic;

	StyleSheet sheet;
	CssDiagnostic issue;
	assert(parseStylesheet("#a .x rect{fill:red} .y{fill:blue} G{opacity:1} *{color:black} #b{x:1} .x{y:2}",
			sheet, issue));
	auto index = SelectorIndex.build(sheet);
	Document doc;
	HtmlDiagnostic html;
	assert(parseHtml("<svg><g class='y x  y'><rect id='b'/></g></svg>", doc, html));
	const g = doc.firstElementByTag("g"), rect = doc.firstElementByTag("rect");
	uint[] found;
	index.candidates(doc, g, found);
	assert(found == [1u, 2u, 3u, 5u]); // .y, G (case-insensitive), *, .x — no duplicates
	index.candidates(doc, rect, found);
	assert(found == [0u, 3u, 4u]); // ...rect, *, #b
	assert(index.ruleOf(5) == 5);
}
