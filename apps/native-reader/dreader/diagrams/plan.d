/// Incremental per-document Mermaid discovery and priority queue; no
/// offscreen DOM or worker is retained.
module dreader.diagrams.plan;

import dreader.diagrams.source : MermaidSource, extractMermaidSource;
import dreader.media.queue.types : RecordKey;
import md = reader.markdown;
import pbengine.dom : Document, NodeId, invalidNode;
import pbengine.html : parseHtml, HtmlDiagnostic;
import reader.navigation : Position;
import std.algorithm.comparison : min;
import std.algorithm.sorting : sort;
import std.container.array : Array;
import std.container.binaryheap : BinaryHeap;

enum DiagramState : ubyte {
	waiting,
	rendering,
	ready,
	failed
}

struct DiagramPlanEntry {
	size_t section, ordinal;
	string source;
	RecordKey key;
	DiagramState state;
	private double location;
	private size_t generation;
}

struct DiagramProbe {
	RecordKey key;
	DiagramState state = DiagramState.failed;
}

private struct Ranked {
	size_t index, generation;
	double distance;
	bool behind;
}

private bool lowerPriority(const Ranked a, const Ranked b) pure nothrow @nogc
{
	if (a.distance != b.distance)
		return a.distance > b.distance;
	if (a.behind != b.behind)
		return a.behind;
	return a.index > b.index;
}

private alias PriorityQueue = BinaryHeap!(Array!Ranked, lowerPriority);

final class DiagramPlan {
	private const md.Document book;
	private DiagramPlanEntry[] entries;
	private size_t[][string] bySource;
	private size_t[] unscanned;
	private PriorityQueue priority;
	private Position previous = Position(size_t.max, 0);
	private double reading;
	private uint previousMaxScroll;
	private size_t waiting;
	private bool blocked;

	this(const md.Document book)
	{
		this.book = book;
		priority = PriorityQueue(Array!Ranked.init);
		if (book is null)
			return;
		// Sections without a Mermaid fence require no DOM parse.
		foreach (i, ref const section; book.sections)
			if (section.diagramCount)
				unscanned ~= i;
	}

	@property const(DiagramPlanEntry)[] discovered() const
	{
		return entries;
	}

	@property bool scanning() const
	{
		return unscanned.length != 0;
	}

	@property bool pending() const
	{
		return !blocked && (scanning || waiting != 0);
	}

	@property bool stopped() const
	{
		return blocked;
	}

	void stop()
	{
		blocked = true;
		priority.clear();
	}

	private double location(size_t section, double part) const
	{
		const ref item = book.sections[section];
		if (book.sourceBytes && item.sourceOffset <= book.sourceBytes
				&& item.sourceLength <= book.sourceBytes - item.sourceOffset)
			return (cast(double) item.sourceOffset + part * item.sourceLength) / book.sourceBytes;
		return (section + part) / book.sectionCount;
	}

	private Ranked rank(size_t index) const
	{
		const ref item = entries[index];
		const delta = item.location - reading;
		const behind = delta < 0;
		return Ranked(index, item.generation, behind ? -3 * delta : delta, behind);
	}

	// Rebuild only on navigation. Distances use source-weighted progress
	// with an explicit penalty for traversed content.
	void position(Position readingPosition, uint maxScroll)
	{
		if (blocked || book is null || readingPosition.section >= book.sectionCount)
			return;
		if (readingPosition == previous && maxScroll == previousMaxScroll)
			return;
		const sectionChanged = readingPosition.section != previous.section;
		previous = readingPosition;
		previousMaxScroll = maxScroll;
		const fraction = maxScroll && readingPosition.offset >= 0 ? min(1.0,
				readingPosition.offset / cast(double) maxScroll) : 0.0;
		reading = location(previous.section, fraction);
		priority.clear();
		foreach (i, ref const item; entries)
			if (item.state == DiagramState.waiting)
				priority.insert(rank(i));
		if (sectionChanged) {
			// Seek ahead first, then behind; a jump need not wait for all
			// preceding sections to be parsed.
			const origin = previous.section;
			unscanned.sort!((a, b) {
				const aBehind = a < origin, bBehind = b < origin;
				if (aBehind != bBehind)
					return !aBehind;
				return aBehind ? a > b : a < b;
			});
		}
	}

	/// One section per reader tick; only the initial lookup of each
	/// unique source touches the cache.
	void discover(size_t currentSection, const Document current,
			scope DiagramProbe delegate(const(char)[]) probe)
	{
		if (blocked || !scanning)
			return;
		const section = unscanned[0];
		unscanned = unscanned[1 .. $];
		const Document doc = section == currentSection && current !is null
			? current : parsed(book, section);
		if (doc is null)
			return;
		const count = book.sections[section].diagramCount;
		size_t ordinal;
		for (NodeId id = doc.root; id != invalidNode; id = doc.nextInTree(id)) {
			MermaidSource input;
			if (!extractMermaidSource(doc, id, input))
				continue;
			auto source = input.text.idup;
			DiagramProbe status;
			if (auto prior = source in bySource) {
				// Identical content in several sections has one record.
				const ref other = entries[(*prior)[0]];
				source = other.source;
				status = DiagramProbe(other.key, other.state);
			} else
				status = probe(source);
			const at = location(section, cast(double)(ordinal + 1) / (count + 1));
			entries ~= DiagramPlanEntry(section, ordinal++, source,
					status.key, status.state, at, 0);
			const index = entries.length - 1;
			bySource[source] ~= index;
			if (status.state == DiagramState.waiting) {
				++waiting;
				priority.insert(rank(index));
			}
		}
	}
	/// One completion may settle multiple equal-source fences. Actual
	/// source bytes, rather than only a short filename hash, identify them.
	void note(string source, DiagramState next)
	{
		if (auto found = source in bySource)
			foreach (index; *found) {
				auto item = &entries[index];
				if (item.state == next)
					continue;
				if (item.state == DiagramState.waiting)
					--waiting;
				item.state = next;
				++item.generation;
				if (next == DiagramState.waiting) {
					++waiting;
					if (!blocked)
						priority.insert(rank(index));
				}
			}
	}

	/// Lazy removal of stale heap entries keeps completion proportional
	/// to duplicate sources, not the entire plan.
	bool next(out DiagramPlanEntry result)
	{
		if (blocked)
			return false;
		while (!priority.empty) {
			const front = priority.front;
			const entry = entries[front.index];
			if (entry.state == DiagramState.waiting && entry.generation == front.generation) {
				result = entry;
				return true;
			}
			priority.removeFront();
		}
		return false;
	}
}

private Document parsed(const md.Document book, size_t section)
{
	Document tree;
	HtmlDiagnostic diagnostic;
	return parseHtml(book.sections[section].htmlText, tree, diagnostic) ? tree : null;
}
