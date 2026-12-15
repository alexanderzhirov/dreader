// Bounded rectangular table structure for local Markdown/GFM tables.
// No CSS browser table algorithm or unsupported row/column span guessing.
module pbengine.table.model;

import pbengine.dom : Document, NodeId, NodeKind, DomNamespace, asciiEqual,
	byteEqual, invalidNode;
import core.stdc.stdlib : realloc, free;
import std.algorithm.comparison : min, max;

enum size_t maxTableColumns = 32, maxTableRows = 1024, maxTableCells = 4096;
struct TableRow {
	NodeId node, section;
	size_t first, count;
}

struct TableCell {
	NodeId node;
	bool header;
}

enum TableIssue : ubyte {
	none,
	structure,
	span,
	limit,
	allocation
}

struct TableDiagnostic {
	TableIssue issue;
	NodeId node;
}

private bool reserve(T)(ref T* data, ref size_t capacity, size_t needed, size_t limit) nothrow @nogc
{
	if (needed > limit)
		return false;
	if (needed <= capacity)
		return true;
	const next = min(limit, max(needed, max(cast(size_t) 8, capacity + capacity / 2)));
	auto p = cast(T*) realloc(data, next * T.sizeof);
	if (p is null)
		return false;
	data = p;
	capacity = next;
	return true;
}

struct TableGrid {
	private TableRow* rowData;
	private TableCell* cellData;
	private size_t rowCount, rowCapacity, cellCount, cellCapacity, columnCount;
	@disable this(this);
	~this() nothrow @nogc
	{
		clear();
	}

nothrow @nogc:
	@property const(TableRow)[] rows() const
	{
		return rowData[0 .. rowCount];
	}

	@property const(TableCell)[] cells() const
	{
		return cellData[0 .. cellCount];
	}

	@property size_t columns() const
	{
		return columnCount;
	}

	void clear()
	{
		free(rowData);
		free(cellData);
		rowData = null;
		cellData = null;
		rowCount = rowCapacity = cellCount = cellCapacity = columnCount = 0;
	}

	private void takeFrom(ref TableGrid other)
	{
		clear();
		rowData = other.rowData;
		cellData = other.cellData;
		rowCount = other.rowCount;
		rowCapacity = other.rowCapacity;
		cellCount = other.cellCount;
		cellCapacity = other.cellCapacity;
		columnCount = other.columnCount;
		other.rowData = null;
		other.cellData = null;
		other.clear();
	}
}

private bool ignorable(const Document doc, NodeId id) nothrow @nogc
{
	auto n = doc.node(id);
	if (n is null)
		return false;
	if (n.kind == NodeKind.comment)
		return true;
	if (n.kind != NodeKind.text)
		return false;
	foreach (c; doc.text(id))
		if (c != ' ' && c != '\t' && c != '\r' && c != '\n' && c != '\f')
			return false;
	return true;
}

private bool element(const Document doc, NodeId id, const(char)[] tag) nothrow @nogc
{
	auto n = doc.node(id);
	return n !is null && n.kind == NodeKind.element
		&& n.namespaceId == DomNamespace.html && asciiEqual(doc.name(id), tag);
}

private bool fail(ref TableDiagnostic problem, TableIssue issue, NodeId node) nothrow @nogc
{
	problem = TableDiagnostic(issue, node);
	return false;
}

private bool row(const Document doc, NodeId node, NodeId section, ref TableGrid grid,
		ref TableDiagnostic problem) nothrow @nogc
{
	if (!element(doc, node, "tr"))
		return fail(problem, TableIssue.structure, node);
	if (grid.rowCount == maxTableRows)
		return fail(problem, TableIssue.limit, node);
	const first = grid.cellCount;
	for (NodeId id = doc.node(node).firstChild; id; id = doc.node(id).nextSibling) {
		if (ignorable(doc, id))
			continue;
		const header = element(doc, id, "th");
		if (!header && !element(doc, id, "td"))
			return fail(problem, TableIssue.structure, id);
		const(char)[] span;
		if ((doc.getAttribute(id, "colspan", span) && !byteEqual(span, "1"))
				|| (doc.getAttribute(id, "rowspan", span) && !byteEqual(span, "1")))
			return fail(problem, TableIssue.span, id);
		if (grid.cellCount - first == maxTableColumns || grid.cellCount == maxTableCells)
			return fail(problem, TableIssue.limit, id);
		if (!reserve(grid.cellData, grid.cellCapacity, grid.cellCount + 1, maxTableCells))
			return fail(problem, TableIssue.allocation, id);
		grid.cellData[grid.cellCount++] = TableCell(id, header);
	}
	const count = grid.cellCount - first;
	if (!count || grid.columnCount && count != grid.columnCount)
		return fail(problem, TableIssue.structure, node);
	if (!grid.columnCount)
		grid.columnCount = count;
	if (!reserve(grid.rowData, grid.rowCapacity, grid.rowCount + 1, maxTableRows))
		return fail(problem, TableIssue.allocation, node);
	grid.rowData[grid.rowCount++] = TableRow(node, section, first, count);
	return true;
}

bool collectTable(const Document doc, NodeId root, ref TableGrid output,
		out TableDiagnostic diagnostic) nothrow @nogc
{
	if (!element(doc, root, "table"))
		return fail(diagnostic, TableIssue.structure, root);
	TableGrid grid;
	for (NodeId id = doc.node(root).firstChild; id; id = doc.node(id).nextSibling) {
		if (ignorable(doc, id))
			continue;
		if (element(doc, id, "tr")) {
			if (!row(doc, id, invalidNode, grid, diagnostic))
				return false;
		} else if (element(doc, id, "thead") || element(doc, id, "tbody")
				|| element(doc, id, "tfoot")) {
			for (NodeId child = doc.node(id).firstChild; child; child = doc.node(child).nextSibling) {
				if (ignorable(doc, child))
					continue;
				if (!row(doc, child, id, grid, diagnostic))
					return false;
			}
		} else
			return fail(diagnostic, TableIssue.structure, id);
	}
	if (!grid.rowCount || !grid.columnCount)
		return fail(diagnostic, TableIssue.structure, root);
	output.takeFrom(grid);
	return true;
}
