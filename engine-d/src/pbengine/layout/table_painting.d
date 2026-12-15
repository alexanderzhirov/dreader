/// Native tables: a fixed column grid measured cell by cell, then painted
/// with the same provider answers (memoized) so rows never change height
/// between the two passes. Bands and dividers are clipped E Ink rectangles.
module pbengine.layout.table_painting;

package(pbengine.layout):

mixin template TablePainting() {
	import pbengine.dom : NodeId;
	import pbengine.table : TableGrid, TableDiagnostic, TableIssue,
		TableQueryMemo, collectTable, columnEdges, maxTableColumns;
	import pbengine.layout.types : LayoutError, LayoutResult;
	import pbengine.layout.style : Style, Display;
	import std.algorithm.comparison : min, max;

nothrow:
	void tableBand(int x, uint documentTop, int width, uint height, ubyte shade)
	{
		if (measuring || !width || !height)
			return;
		const long top = cast(long) documentTop - options.scrollY, bottom = top + height;
		if (top >= surface.height || bottom <= 0)
			return;
		const int visibleTop = cast(int) max(0L, top),
			visibleBottom = cast(int) min(cast(long) surface.height, bottom);
		surface.fillRect(x, visibleTop, width, visibleBottom - visibleTop, shade);
	}

	bool internalTableStyle(NodeId node, Style inherited, out Style style)
	{
		at = node;
		if (!resolveStyle(doc.name(node), inherited, style))
			return false;
		if (style.display != Display.blockFlow) {
			result.tableIssue = TableIssue.structure;
			return fail(LayoutError.table);
		}
		// Fixed cell grid/padding policy: authored margins on internal
		// table objects are diagnosed, not allowed to break shared columns.
		if (style.hasMargins) {
			unsupportedProperty("table internal margins", true);
			style.clearMargins();
		}
		return true;
	}

	/// Flows one cell in a nested context that borrows this pass's buffers
	/// (the enclosing flow is flushed before entering a table).
	bool flowCell(NodeId node, Style style, uint depth, int cellLeft, int cellRight,
			uint startY, bool measureOnly, ref TableQueryMemo memo, ref size_t budget,
			out uint height)
	{
		LayoutResult scratch;
		auto cell = nested();
		cell.result = measureOnly ? &scratch : result;
		cell.measuring = measureOnly;
		cell.queryMemo = &memo;
		cell.tableDepth = tableDepth + 1;
		cell.left = cellLeft;
		cell.right = cellRight;
		cell.y = startY;
		cell.alignment = style.alignment;
		cell.line.clear();
		cell.word.clear();
		cell.tokenCount = budget;
		cell.lineWidth64 = cell.wordWidth64 = cell.ascent = cell.descent = 0;
		cell.pending = false;
		cell.at = node;
		if (!cell.children(node, style, depth) || !cell.flush(style)) {
			if (measureOnly) {
				result.error = scratch.error;
				result.errorNode = scratch.errorNode;
				result.css = scratch.css;
				result.tableIssue = scratch.tableIssue;
			}
			return false;
		}
		budget = cell.tokenCount;
		height = cell.y - startY;
		return true;
	}

	bool paintTable(NodeId id, Style parent, Style style, uint depth)
	{
		at = id;
		if (tableDepth || measuring) {
			result.tableIssue = TableIssue.structure;
			return fail(LayoutError.table);
		}
		TableGrid grid;
		TableDiagnostic diagnostic;
		if (!collectTable(doc, id, grid, diagnostic)) {
			result.tableIssue = diagnostic.issue;
			at = diagnostic.node;
			return fail(diagnostic.issue == TableIssue.allocation ? LayoutError.allocation
					: diagnostic.issue == TableIssue.limit ? LayoutError.limit : LayoutError.table);
		}
		if (!flush(parent) || !growY(style.marginTop) || !markersAtTop())
			return false;
		const available = cast(long) right - left - style.marginLeft - style.marginRight;
		if (available <= 0)
			return fail(LayoutError.narrowBox);
		const width = cast(uint) available, tableLeft = left + cast(int) style.marginLeft;
		const padding = max(4u, min(16u, style.size / 4));
		uint[maxTableColumns + 1] edges;
		if (!columnEdges(width, grid.columns, padding, max(8u, style.size / 2), edges[]))
			return fail(LayoutError.narrowBox);
		const tableTop = y;
		++result.tables;
		++result.blocks;
		tableBand(tableLeft, y, cast(int) width, 1, 80);
		if (!growY(1))
			return false;
		TableQueryMemo memo;
		foreach (const ref row; grid.rows) {
			const uint cellDepth = depth + (row.section ? 3 : 2);
			if (cellDepth > options.maxDepth) {
				at = row.node;
				return fail(LayoutError.limit);
			}
			Style sectionStyle = style, rowStyle;
			if (row.section && !internalTableStyle(row.section, style, sectionStyle))
				return false;
			if (!internalTableStyle(row.node, sectionStyle, rowStyle))
				return false;
			const cells = grid.cells[row.first .. row.first + row.count];
			Style[maxTableColumns] cellStyles;
			uint[maxTableColumns] heights;
			uint rowContent = style.size + style.size / 4 + 2;
			memo.reset();
			size_t measuredBudget = tokenCount;
			foreach (i, const ref entry; cells) {
				if (!internalTableStyle(entry.node, rowStyle, cellStyles[i]))
					return false;
				const cellLeft = tableLeft + cast(int)(edges[i] + 1 + padding);
				const cellRight = tableLeft + cast(int)(edges[i + 1] - padding);
				if (!flowCell(entry.node, cellStyles[i], cellDepth, cellLeft,
						cellRight, 0, true, memo, measuredBudget, heights[i]))
					return false;
				rowContent = max(rowContent, heights[i]);
			}
			const rowHeight = rowContent + 2 * padding;
			at = row.node;
			if (cast(ulong) rowHeight + 1 > options.maxHeight - y)
				return fail(LayoutError.limit);
			const rowTop = y;
			++result.tableRows;
			result.tableCells += cells.length;
			const long visibleTop = cast(long) rowTop - options.scrollY;
			if (visibleTop < surface.height && visibleTop + rowHeight > 0)
				++result.visibleTableRows;
			// Background and dividers are actual clipped e-ink bands.
			foreach (i, const ref entry; cells) {
				const x = tableLeft + cast(int) edges[i];
				if (entry.header)
					tableBand(x + 1, rowTop, cast(int)(edges[i + 1] - edges[i] - 1), rowHeight, 238);
				tableBand(x, rowTop, 1, rowHeight, 80);
			}
			tableBand(tableLeft + cast(int) edges[cells.length], rowTop, 1, rowHeight, 80);
			memo.rewind();
			foreach (i, const ref entry; cells) {
				const cellLeft = tableLeft + cast(int)(edges[i] + 1 + padding);
				const cellRight = tableLeft + cast(int)(edges[i + 1] - padding);
				uint paintedHeight;
				if (!flowCell(entry.node, cellStyles[i], cellDepth, cellLeft,
						cellRight, rowTop + padding, false, memo, tokenCount, paintedHeight))
					return false;
				if (paintedHeight != heights[i]) {
					at = entry.node;
					return fail(LayoutError.table);
				}
			}
			if (!memo.complete || tokenCount != measuredBudget) {
				at = row.node;
				return fail(LayoutError.table);
			}
			if (!growY(rowHeight))
				return false;
			tableBand(tableLeft, y, cast(int) width, 1, 80);
			if (!growY(1))
				return false;
		}
		at = id;
		return observeBlock(id, tableLeft, width, tableTop) && growY(style.marginBottom);
	}
}
