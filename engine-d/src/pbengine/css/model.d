module pbengine.css.model;

import core.stdc.stdlib : realloc, free;
import core.stdc.string : memcpy;
import std.algorithm.comparison : max, min;
import pbengine.arena : growArena, ArenaFailure;
import std.typecons : Rebindable;

enum CssProblem : ubyte {
	none,
	syntax,
	unsupported,
	limit,
	allocation,
	invalidNode
}

struct CssDiagnostic {
	CssProblem problem;
	size_t byteOffset;
	const(char)* message;
}

struct CssLimits {
	size_t maxSourceBytes = 1024 * 1024;
	uint maxRules = 4096;
	uint maxSelectors = 8192;
	uint maxCompounds = 32768;
	uint maxTests = 65536;
	uint maxDeclarations = 32768;
	uint maxStringBytes = 2 * 1024 * 1024;
	uint maxCompoundsPerSelector = 64;
}

struct CssTextRef {
	uint offset, length;
}

struct Specificity {
	uint ids, classes, tags;
}

enum Combinator : ubyte {
	none,
	descendant,
	child
}

enum SelectorTestKind : ubyte {
	id,
	className,
	attributePresent,
	attributeEquals,
	root,
	firstChild,
	lastChild,
	nthChild,
	nthLastChild,
	negation,
	attributeIncludes,
	attributeDashMatch,
	attributePrefix,
	attributeSuffix,
	attributeSubstring
}

struct SelectorTest {
	SelectorTestKind kind;
	CssTextRef text;
	CssTextRef value; // value for attribute operator
	bool attributeInsensitive; // ASCII-only case modifier i; default/s exact
	int nthA, nthB; // an+b coefficients for nthChild/nthLastChild
	uint firstNegation, negationCount; // alternatives in the negation arena
}

struct CompoundSelector {
	// Connection to the previous (left-hand) compound.
	Combinator relation;
	CssTextRef tag; // empty means any tag
	uint firstTest, testCount;
}

struct Selector {
	uint firstCompound, compoundCount;
	Specificity specificity;
}

struct Declaration {
	CssTextRef property, value;
	bool important;
}

struct Rule {
	uint firstSelector, selectorCount;
	uint firstDeclaration, declarationCount;
}

enum MatchStatus : ubyte {
	noMatch,
	matched,
	invalid,
	limit,
	allocation
}

pure nothrow @nogc @safe int compareSpecificity(const ref Specificity a, const ref Specificity b)
{
	if (a.ids != b.ids)
		return a.ids < b.ids ? -1 : 1;
	if (a.classes != b.classes)
		return a.classes < b.classes ? -1 : 1;
	if (a.tags != b.tags)
		return a.tags < b.tags ? -1 : 1;
	return 0;
}

package bool fail(ref CssDiagnostic issue, CssProblem problem, size_t offset, const(char)* message) nothrow @nogc
{
	issue = CssDiagnostic(problem, offset, message);
	return false;
}

// Ownership/allocator boundary. Elements are POD; returned slices remain
// valid until the containing owning object is mutated or disposed.
package struct Storage(T) {
	package T* data;
	private uint used, capacity;
	@disable this(this);
nothrow @nogc:
	@property uint length() const
	{
		return used;
	}

	@property const(T)[] slice() const
	{
		return data[0 .. used];
	}

	bool reserve(uint additional, uint limit, ref CssDiagnostic issue, size_t offset)
	{
		if (used > limit || additional > limit - used)
			return fail(issue, CssProblem.limit, offset, "CSS storage limit exceeded");
		const required = used + additional;
		if (required <= capacity)
			return true;
		uint next = max(min(limit, 16u), capacity);
		while (next < required)
			next += min(max(next / 2, 1u), limit - next);
		if (cast(size_t) next > size_t.max / T.sizeof)
			return fail(issue, CssProblem.limit, offset, "CSS allocation overflow");
		auto allocation = realloc(data, cast(size_t) next * T.sizeof);
		if (allocation is null)
			return fail(issue, CssProblem.allocation, offset, "CSS allocation failed");
		data = cast(T*) allocation;
		capacity = next;
		return true;
	}

	bool append(const(T)[] values, uint limit, ref CssDiagnostic issue, size_t offset)
	{
		if (values.length > uint.max)
			return fail(issue, CssProblem.limit, offset, "CSS slice too large");
		if (!reserve(cast(uint) values.length, limit, issue, offset))
			return false;
		if (values.length)
			memcpy(data + used, values.ptr, values.length * T.sizeof);
		used += cast(uint) values.length;
		return true;
	}

	bool push(T value, uint limit, ref CssDiagnostic issue, size_t offset)
	{
		if (!reserve(1, limit, issue, offset))
			return false;
		data[used++] = value;
		return true;
	}

	void dispose()
	{
		free(data);
		data = null;
		used = capacity = 0;
	}

	void takeFrom(ref Storage other)
	{
		if (&other is &this)
			return;
		dispose();
		data = other.data;
		used = other.used;
		capacity = other.capacity;
		other.data = null;
		other.used = other.capacity = 0;
	}
}

/// Arena owned by the class-backed stylesheet. POD records are kept inline
/// in typed slices; no per-selector heap object or C realloc/free required.
package struct GcStorage(T) {
	package T[] data;
	private uint used;
	@property uint length() const nothrow @nogc
	{
		return used;
	}

	@property const(T)[] slice() const nothrow @nogc
	{
		return data[0 .. used];
	}

	bool reserve(uint additional, uint limit, ref CssDiagnostic issue, size_t offset) nothrow
	{
		if (used > limit || additional > limit - used)
			return fail(issue, CssProblem.limit, offset, "CSS storage limit exceeded");
		final switch (growArena(data, used + additional, limit, 16)) {
		case ArenaFailure.none:
			return true;
		case ArenaFailure.limit:
			return fail(issue, CssProblem.limit, offset,
					"CSS allocation overflow");
		case ArenaFailure.allocation:
			return fail(issue, CssProblem.allocation,
					offset, "CSS allocation failed");
		}
	}

	bool append(const(T)[] values, uint limit, ref CssDiagnostic issue, size_t offset) nothrow
	{
		if (values.length > uint.max)
			return fail(issue, CssProblem.limit, offset, "CSS slice too large");
		if (!reserve(cast(uint) values.length, limit, issue, offset))
			return false;
		data[used .. used + values.length] = values[];
		used += cast(uint) values.length;
		return true;
	}

	bool push(T value, uint limit, ref CssDiagnostic issue, size_t offset) nothrow
	{
		if (!reserve(1, limit, issue, offset))
			return false;
		data[used++] = value;
		return true;
	}

	void dispose() nothrow @nogc
	{
		data = null;
		used = 0;
	}
}

/// Read-only view retained by render workspaces, with a rebindable GC handle.
alias StyleSheetView = Rebindable!(const StyleSheet);

final class StyleSheet {
	import pbengine.css.selector_index : SelectorIndex;

	package GcStorage!Rule ruleStore;
	package GcStorage!Selector selectorStore;
	package GcStorage!CompoundSelector compounds;
	package GcStorage!CompoundSelector negations;
	package GcStorage!SelectorTest tests;
	package GcStorage!Declaration declarationStore;
	package GcStorage!char bytes;
	/// Subject-compound buckets of a large parsed sheet (null when small).
	package SelectorIndex index;
nothrow @nogc:
	@property const(SelectorIndex) selectorIndex() const
	{
		return index;
	}

	@property const(Rule)[] rules() const
	{
		return ruleStore.slice;
	}

	@property const(Selector)[] selectors() const
	{
		return selectorStore.slice;
	}

	@property const(CompoundSelector)[] selectorCompounds() const
	{
		return compounds.slice;
	}

	@property const(SelectorTest)[] selectorTests() const
	{
		return tests.slice;
	}

	@property const(CompoundSelector)[] negationCompounds() const
	{
		return negations.slice;
	}

	@property const(Declaration)[] declarations() const
	{
		return declarationStore.slice;
	}

	const(char)[] text(CssTextRef value) const
	{
		if (value.offset > bytes.length || value.length > bytes.length - value.offset)
			return null;
		return bytes.slice[value.offset .. value.offset + value.length];
	}

	void dispose()
	{
		ruleStore.dispose();
		selectorStore.dispose();
		compounds.dispose();
		negations.dispose();
		tests.dispose();
		declarationStore.dispose();
		bytes.dispose();
		index = null;
	}
}
