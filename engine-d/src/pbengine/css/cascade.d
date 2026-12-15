module pbengine.css.cascade;

import pbengine.css.model;
import pbengine.css.syntax : customProperty, propertyEqual;
import pbengine.css.inline : parseLocalInlineDeclarations, LocalInlineReport;
import pbengine.css.selector : Matcher;
import pbengine.dom : Document, NodeId, asciiLower;
import core.stdc.stdlib : calloc, free;
import std.range : empty;

struct CascadeEntry {
	CssTextRef property, value;
	Specificity specificity;
	uint sourceOrder;
	bool important, inlineSource;
}

private struct PropertySlot {
	ulong hash;
	uint entryPlusOne;
}

private ulong propertyHash(const(char)[] property) nothrow @nogc
{
	ulong hash = 0xCBF29CE484222325;
	const isCustom = customProperty(property);
	foreach (c; property) {
		hash ^= cast(ubyte)(isCustom ? c : asciiLower(c));
		hash *= 0x100000001B3;
	}
	return hash;
}

struct CascadedStyle {
	private PropertySlot* slots;
	private size_t slotCapacity;
	private Storage!CascadeEntry items;
	private Storage!char bytes;
	private LocalInlineReport inlineReport;
	@disable this(this);
nothrow @nogc:
	@property const(CascadeEntry)[] entries() const
	{
		return items.slice;
	}

	@property LocalInlineReport inlineDiagnostics() const
	{
		return inlineReport;
	}

	const(char)[] text(CssTextRef value) const
	{
		if (value.offset > bytes.length || value.length > bytes.length - value.offset)
			return null;
		return bytes.slice[value.offset .. value.offset + value.length];
	}

	bool get(const(char)[] property, out const(char)[] value) const
	{
		value = null;
		if (slotCapacity == 0)
			return false;
		const slot = findSlot(property, propertyHash(property));
		if (slots[slot].entryPlusOne == 0)
			return false;
		value = text(entries[slots[slot].entryPlusOne - 1].value);
		return true;
	}

	private size_t findSlot(const(char)[] property, ulong hash) const
	{
		size_t slot = cast(size_t) hash & (slotCapacity - 1);
		while (slots[slot].entryPlusOne != 0) {
			const ref existing = slots[slot];
			if (existing.hash == hash
					&& propertyEqual(text(entries[existing.entryPlusOne - 1].property), property))
				break;
			slot = (slot + 1) & (slotCapacity - 1);
		}
		return slot;
	}

	private bool ensureSlots(ref CssDiagnostic issue)
	{
		if (slotCapacity != 0 && items.length + 1 <= slotCapacity / 2)
			return true;
		if (items.length >= 65536)
			return fail(issue, CssProblem.limit, 0, "CSS cascade property limit exceeded");
		const next = slotCapacity == 0 ? cast(size_t) 128 : slotCapacity * 2;
		auto table = cast(PropertySlot*) calloc(next, PropertySlot.sizeof);
		if (table is null)
			return fail(issue, CssProblem.allocation, 0, "CSS cascade index allocation failed");
		foreach (const ref entry; slots[0 .. slotCapacity]) {
			if (!entry.entryPlusOne)
				continue;
			size_t slot = cast(size_t) entry.hash & (next - 1);
			while (table[slot].entryPlusOne)
				slot = (slot + 1) & (next - 1);
			table[slot] = entry;
		}
		free(slots);
		slots = table;
		slotCapacity = next;
		return true;
	}

	void dispose()
	{
		free(slots);
		slots = null;
		slotCapacity = 0;
		items.dispose();
		bytes.dispose();
		inlineReport = LocalInlineReport.init;
	}

	void takeFrom(ref CascadedStyle source)
	{
		if (&source is &this)
			return;
		dispose();
		items.takeFrom(source.items);
		bytes.takeFrom(source.bytes);
		slots = source.slots;
		slotCapacity = source.slotCapacity;
		source.slots = null;
		source.slotCapacity = 0;
		inlineReport = source.inlineReport;
		source.inlineReport = LocalInlineReport.init;
	}

	private bool store(const(char)[] data, out CssTextRef result, ref CssDiagnostic issue)
	{
		const offset = bytes.length;
		// Combined upper bound for stylesheet and inline declarations.
		if (!bytes.append(data, 4 * 1024 * 1024, issue, 0))
			return false;
		result = CssTextRef(offset, cast(uint) data.length);
		return true;
	}
}

private bool wins(const ref CascadeEntry candidate, const ref CascadeEntry old) nothrow @nogc
{
	if (candidate.important != old.important)
		return candidate.important;
	if (candidate.inlineSource != old.inlineSource)
		return candidate.inlineSource;
	const order = compareSpecificity(candidate.specificity, old.specificity);
	if (order != 0)
		return order > 0;
	return candidate.sourceOrder >= old.sourceOrder;
}

private bool applyDeclaration(ref CascadedStyle result, const StyleSheet sheet,
		const ref Declaration decl, Specificity score, bool inlineSource,
		uint order, ref CssDiagnostic issue) nothrow @nogc
{
	const property = sheet.text(decl.property);
	const value = sheet.text(decl.value);
	CascadeEntry candidate;
	candidate.specificity = score;
	candidate.sourceOrder = order;
	candidate.important = decl.important;
	candidate.inlineSource = inlineSource;
	const hash = propertyHash(property);
	if (result.slotCapacity != 0) {
		const slot = result.findSlot(property, hash);
		if (result.slots[slot].entryPlusOne != 0) {
			ref entry = result.items.data[result.slots[slot].entryPlusOne - 1];
			if (!wins(candidate, entry))
				return true;
			candidate.property = entry.property;
			if (!result.store(value, candidate.value, issue))
				return false;
			entry = candidate;
			return true;
		}
	}
	if (!result.ensureSlots(issue))
		return false;
	const slot = result.findSlot(property, hash);
	if (!result.store(property, candidate.property, issue)
			|| !result.store(value, candidate.value, issue)
			|| !result.items.push(candidate, 65536, issue, 0))
		return false;
	result.slots[slot] = PropertySlot(hash, result.items.length);
	return true;
}

/// Reused candidate list of the indexed cascade (per thread).
private uint[] candidateScratch;

/// Author-origin cascade, including optional inline declaration block.
/// Result owns copies of winning values. No implicit inheritance or shorthand
/// expansion occurs; downstream computed style must interpret properties.
bool cascade(const Document doc, NodeId element, const StyleSheet sheet,
		ref CascadedStyle destination, out CssDiagnostic issue, bool includeInline = true) nothrow
{
	issue = CssDiagnostic.init;
	Matcher matcher;
	scope (exit)
		matcher.dispose();
	const initial = matcher.initialize(doc, element);
	if (initial != MatchStatus.matched) {
		return fail(issue, initial == MatchStatus.allocation ? CssProblem.allocation : initial == MatchStatus.limit
				? CssProblem.limit : CssProblem.invalidNode, 0,
				"Cannot initialize CSS selector matcher");
	}
	CascadedStyle result;
	scope (exit)
		result.dispose();
	// Records the best specificity among the rule's matching selectors.
	bool consider(uint index, ref Specificity best, ref bool matched)
	{
		const status = matcher.matches(doc, sheet, index);
		if (status == MatchStatus.matched) {
			const score = sheet.selectors[index].specificity;
			if (!matched || compareSpecificity(score, best) > 0)
				best = score;
			matched = true;
			return true;
		}
		if (status == MatchStatus.noMatch)
			return true;
		return fail(issue, status == MatchStatus.limit ? CssProblem.limit
				: CssProblem.syntax, 0, status == MatchStatus.limit
				? "CSS cascade matching work limit exceeded"
				: "Invalid CSS selector in parsed sheet");
	}

	bool apply(uint ruleIndex, Specificity best)
	{
		const rule = sheet.rules[ruleIndex];
		foreach (index; rule.firstDeclaration .. rule.firstDeclaration + rule.declarationCount)
			if (!applyDeclaration(result, sheet, sheet.declarations[index],
					best, false, index, issue))
				return false;
		return true;
	}

	if (sheet !is null) {
		if (auto index = sheet.selectorIndex) {
			// Candidates are ascending selector indices, hence grouped by
			// rule in source order; a rule's selectors outside the candidate
			// set cannot match, so the cascade result is unchanged.
			index.candidates(doc, element, candidateScratch);
			for (size_t k = 0; k < candidateScratch.length;) {
				const ruleIndex = index.ruleOf(candidateScratch[k]);
				Specificity best;
				bool matched;
				for (; k < candidateScratch.length && index.ruleOf(candidateScratch[k]) == ruleIndex;
						++k)
					if (!consider(candidateScratch[k], best, matched))
						return false;
				if (matched && !apply(ruleIndex, best))
					return false;
			}
		} else
			foreach (ruleIndex, const ref rule; sheet.rules) {
				Specificity best;
				bool matched;
				foreach (index; rule.firstSelector .. rule.firstSelector + rule.selectorCount)
					if (!consider(index, best, matched))
						return false;
				if (matched && !apply(cast(uint) ruleIndex, best))
					return false;
			}
	}
	if (includeInline) {
		const(char)[] attr;
		if (doc.getAttribute(element, "style", attr) && !attr.empty) {
			StyleSheet inlineSheet;
			scope (exit)
				inlineSheet = null;
			if (!parseLocalInlineDeclarations(attr, inlineSheet, issue, result.inlineReport))
				return false;
			foreach (index, const ref d; inlineSheet.declarations)
				if (!applyDeclaration(result, inlineSheet, d, Specificity.init,
						true, (sheet is null
						? 0u : sheet.declarationStore.length) + cast(uint) index, issue))
					return false;
		}
	}
	destination.takeFrom(result);
	return true;
}
