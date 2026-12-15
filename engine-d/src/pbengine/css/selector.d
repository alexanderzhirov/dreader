module pbengine.css.selector;

import pbengine.css.model;
import pbengine.css.syntax : whitespace;
import pbengine.css.nth : matchesAnB;
import pbengine.css.attribute : matchAttribute;
import pbengine.dom : Document, NodeId, NodeKind, invalidNode, asciiEqual, byteEqual;
import core.stdc.stdlib : malloc, free;

private bool hasClass(const(char)[] classes, const(char)[] target) nothrow @nogc
{
	size_t begin;
	while (begin < classes.length) {
		while (begin < classes.length && whitespace(classes[begin]))
			++begin;
		size_t end = begin;
		while (end < classes.length && !whitespace(classes[end]))
			++end;
		if (byteEqual(classes[begin .. end], target))
			return true;
		begin = end;
	}
	return false;
}

private MatchStatus matchesCompound(const Document doc, NodeId id, const StyleSheet sheet,
		const ref CompoundSelector compound, ref size_t work, uint nesting = 0) nothrow @nogc
{
	if (!work || nesting > 16)
		return MatchStatus.limit;
	--work;
	auto node = doc.node(id);
	if (node is null)
		return MatchStatus.invalid;
	if (node.kind != NodeKind.element)
		return MatchStatus.noMatch;
	if (compound.tag.length != 0 && !asciiEqual(doc.name(id), sheet.text(compound.tag)))
		return MatchStatus.noMatch;
	if (compound.firstTest > sheet.tests.length
			|| compound.testCount > sheet.tests.length - compound.firstTest)
		return MatchStatus.invalid;
	foreach (const ref test; sheet.tests
			.slice[compound.firstTest .. compound.firstTest + compound.testCount]) {
		if (!work)
			return MatchStatus.limit;
		--work;
		const(char)[] value;
		final switch (test.kind) {
		case SelectorTestKind.id:
			if (!doc.getAttribute(id, "id", value)
					|| !byteEqual(value, sheet.text(test.text)))
				return MatchStatus.noMatch;
			break;
		case SelectorTestKind.className:
			if (!doc.getAttribute(id, "class",
					value) || !hasClass(value, sheet.text(test.text)))
				return MatchStatus.noMatch;
			break;
		case SelectorTestKind.attributePresent:
			if (!doc.getAttribute(id,
					sheet.text(test.text), value))
				return MatchStatus.noMatch;
			break;
		case SelectorTestKind.attributeEquals:
		case SelectorTestKind.attributeIncludes:
		case SelectorTestKind.attributeDashMatch:
		case SelectorTestKind.attributePrefix:
		case SelectorTestKind.attributeSuffix:
		case SelectorTestKind.attributeSubstring:
			if (!doc.getAttribute(id, sheet.text(test.text), value))
				return MatchStatus.noMatch;
			const matched = matchAttribute(test.kind, value,
					sheet.text(test.value), test.attributeInsensitive, work);
			if (matched != MatchStatus.matched)
				return matched;
			break;
		case SelectorTestKind.root:
			const parent = doc.node(node.parent);
			if (parent is null || parent.kind != NodeKind.document)
				return MatchStatus.noMatch;
			break;
		case SelectorTestKind.firstChild:
		case SelectorTestKind.lastChild:
		case SelectorTestKind.nthChild:
		case SelectorTestKind.nthLastChild:
			const forwards = test.kind == SelectorTestKind.firstChild
				|| test.kind == SelectorTestKind.nthChild;
			const firstOrLast = test.kind == SelectorTestKind.firstChild
				|| test.kind == SelectorTestKind.lastChild;
			uint index = 1;
			for (NodeId sibling = forwards ? node.previousSibling : node.nextSibling;
					sibling;) {
				if (!work)
					return MatchStatus.limit;
				--work;
				auto adjacent = doc.node(sibling);
				if (adjacent is null)
					return MatchStatus.invalid;
				if (adjacent.kind == NodeKind.element) {
					if (firstOrLast)
						return MatchStatus.noMatch;
					++index;
				}
				sibling = forwards ? adjacent.previousSibling : adjacent.nextSibling;
			}
			if (!firstOrLast && !matchesAnB(index, test.nthA, test.nthB))
				return MatchStatus.noMatch;
			break;
		case SelectorTestKind.negation:
			if (!test.negationCount
					|| test.firstNegation > sheet.negations.length
					|| test.negationCount > sheet.negations.length - test.firstNegation)
				return MatchStatus.invalid;
			foreach (const ref alternative; sheet.negations
					.slice[test.firstNegation .. test.firstNegation + test.negationCount]) {
				const status = matchesCompound(doc, id, sheet, alternative, work, nesting + 1);
				if (status == MatchStatus.matched)
					return MatchStatus.noMatch;
				if (status != MatchStatus.noMatch)
					return status;
			}
			break;
		}
	}
	return MatchStatus.matched;
}

// Dynamic programming over the root-to-element chain. This avoids the common
// incorrect greedy nearest-descendant approach (a nearer matching ancestor
// may break a child combinator while a more distant ancestor satisfies it).
// Workspace is reused by cascade for every rule; bounded at DOM's default
// maximum node count.
package struct Matcher {
	private NodeId* chain;
	private ubyte* first;
	private ubyte* second;
	private size_t depth;
	private size_t remainingWork;
	@disable this(this);
nothrow @nogc:
	void dispose()
	{
		free(chain);
		free(first);
		free(second);
		chain = null;
		first = second = null;
		depth = remainingWork = 0;
	}

	MatchStatus initialize(const Document doc, NodeId element)
	{
		auto initial = doc.node(element);
		if (initial is null || initial.kind != NodeKind.element)
			return MatchStatus.invalid;
		for (auto id = element; id != invalidNode;) {
			auto node = doc.node(id);
			if (node is null)
				return MatchStatus.invalid;
			if (++depth > 65536 || depth > doc.nodeCount)
				return MatchStatus.limit;
			id = node.parent;
		}
		chain = cast(NodeId*) malloc(depth * NodeId.sizeof);
		first = cast(ubyte*) malloc(depth);
		second = cast(ubyte*) malloc(depth);
		if (chain is null || first is null || second is null)
			return MatchStatus.allocation;
		remainingWork = 16 * 1024 * 1024;
		size_t index = depth;
		for (auto id = element; id != invalidNode; id = doc.node(id).parent)
			chain[--index] = id;
		return MatchStatus.matched;
	}

	MatchStatus matches(const Document doc, const StyleSheet sheet, size_t selectorIndex)
	{
		if (sheet is null || selectorIndex >= sheet.selectors.length || !depth)
			return MatchStatus.invalid;
		const selector = sheet.selectors[selectorIndex];
		if (!selector.compoundCount)
			return MatchStatus.invalid;
		const sequence = sheet.compounds
			.slice[selector.firstCompound .. selector.firstCompound + selector.compoundCount];
		// The subject compound must match the element itself: test it first
		// instead of walking every ancestor for a selector that cannot apply.
		const subject = matchesCompound(doc, chain[depth - 1], sheet,
				sequence[$ - 1], remainingWork);
		if (sequence.length == 1 || subject != MatchStatus.matched)
			return subject;
		foreach (i, id; chain[0 .. depth]) {
			const status = matchesCompound(doc, id, sheet, sequence[0], remainingWork);
			if (status != MatchStatus.noMatch && status != MatchStatus.matched)
				return status;
			first[i] = cast(ubyte)(status == MatchStatus.matched);
		}
		foreach (const ref compound; sequence[1 .. $]) {
			bool earlier;
			foreach (i, id; chain[0 .. depth]) {
				if (i > 0 && first[i - 1])
					earlier = true;
				const eligible = compound.relation == Combinator.child ? i > 0
					&& first[i - 1] != 0 : earlier;
				if (!eligible) {
					if (!remainingWork)
						return MatchStatus.limit;
					--remainingWork;
					second[i] = 0;
					continue;
				}
				const status = matchesCompound(doc, id, sheet, compound, remainingWork);
				if (status != MatchStatus.noMatch && status != MatchStatus.matched)
					return status;
				second[i] = cast(ubyte)(status == MatchStatus.matched);
			}
			auto previous = first;
			first = second;
			second = previous;
		}
		return first[depth - 1] ? MatchStatus.matched : MatchStatus.noMatch;
	}
}

MatchStatus matchSelector(const Document doc, NodeId element,
		const StyleSheet sheet, size_t selectorIndex) nothrow @nogc
{
	Matcher matcher;
	scope (exit)
		matcher.dispose();
	const status = matcher.initialize(doc, element);
	return status == MatchStatus.matched ? matcher.matches(doc, sheet, selectorIndex) : status;
}
