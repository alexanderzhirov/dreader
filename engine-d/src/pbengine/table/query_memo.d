// A row's measurement and painting use exactly the same object decisions.
// A background cache publication between those passes cannot change row
// geometry or duplicate a provider's request accounting.
module pbengine.table.query_memo;

import pbengine.dom : NodeId;
import core.stdc.stdlib : realloc, free;
import std.algorithm.comparison : min, max;

enum TableQueryKind : ubyte {
	block,
	inlineFlow
}

struct TableQueryAnswer {
	NodeId node;
	TableQueryKind kind;
	uint fontPx, available;
	ubyte status;
	uint first, second, third; // block height or inline width/ascent/descent
}

struct TableQueryMemo {
	private TableQueryAnswer* entries;
	private size_t used, capacity, cursor;
	@disable this(this);
	~this() nothrow @nogc
	{
		free(entries);
	}

nothrow @nogc:
	void reset()
	{
		used = cursor = 0;
	}

	void rewind()
	{
		cursor = 0;
	}

	@property bool complete() const
	{
		return cursor == used;
	}

	bool append(TableQueryAnswer answer)
	{
		enum size_t limit = 131_072;
		if (used == limit)
			return false;
		if (used == capacity) {
			const next = min(limit, max(cast(size_t) 32, capacity + capacity / 2));
			auto p = cast(TableQueryAnswer*) realloc(entries, next * TableQueryAnswer.sizeof);
			if (p is null)
				return false;
			entries = p;
			capacity = next;
		}
		entries[used++] = answer;
		return true;
	}

	bool replay(NodeId node, TableQueryKind kind, uint fontPx, uint available,
			out TableQueryAnswer answer)
	{
		if (cursor == used)
			return false;
		answer = entries[cursor++];
		return answer.node == node && answer.kind == kind
			&& answer.fontPx == fontPx && answer.available == available;
	}
}
