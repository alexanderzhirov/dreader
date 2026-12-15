// Local reader policy: equal bounded columns in the available block width,
// each with fixed padding and a shared one-pixel divider. Text measurer
// computes real wrapped cell heights later; columns never shift per row.
module pbengine.table.columns;

import pbengine.table.model : maxTableColumns;

pure nothrow @nogc @safe bool columnEdges(uint total, size_t columns,
		uint padding, uint minimumTextWidth, uint[] edges)
{
	if (!columns || columns > maxTableColumns || edges.length < columns + 1 || total < columns + 1)
		return false;
	const interior = total - cast(uint)(columns + 1);
	const base = interior / cast(uint) columns, remainder = interior % cast(uint) columns;
	if (cast(ulong) base < 2UL * padding + minimumTextWidth)
		return false;
	edges[0] = 0;
	foreach (i; 0 .. columns)
		edges[i + 1] = edges[i] + 1 + base + (i < remainder ? 1u : 0u);
	return edges[columns] == total - 1;
}
