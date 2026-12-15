// Bounded MathML mtable/mtr/mtd matrix layout, with real column widths,
// per-row ascents/descents, alignment and repeated spacing lists.
module pbengine.mathml.table;
import pbengine.dom : NodeId, NodeKind, byteEqual;
import pbengine.font : FontMetrics;
import pbengine.mathml.model;
import pbengine.mathml.lengths : Tokens, lengthValue;
import std.algorithm.comparison : max, min;

private enum maxRows = 64, maxColumns = 64;
private enum Align : ubyte {
	left,
	center,
	right
}

private bool onlyNone(const(char)[] raw) nothrow @nogc
{
	Tokens t = Tokens(raw);
	const(char)[] word;
	while (t.next(word, false))
		if (word != "none")
			return false;
	return true;
}

package bool measureTable(ref MathContext c, NodeId id, uint size, uint depth, MeasureNode measure) nothrow @nogc
{
	auto table = &c.boxes[id];
	foreach (attr; ["rowlines", "columnlines", "frame"])
		if (!onlyNone(c.doc.attribute(id, attr)))
			return c.fail(MathError.unsupported, id);
	static immutable string[7] layoutAttributes = [
		"align", "rowalign", "equalrows", "equalcolumns", "width", "columnwidth",
		"framespacing"
	];
	foreach (attr; layoutAttributes)
		if (c.doc.attribute(id, attr).length)
			return c.fail(MathError.unsupported, id);
	FontMetrics fm;
	if (!c.fonts.metrics(size, fm))
		return c.fail(MathError.glyph, id);
	NodeId[maxRows] rowIds;
	double[maxRows] rowAscent = 0, rowDescent = 0, rowY = 0;
	double[maxColumns] widths = 0, columnX = 0;
	size_t rows, columns;
	for (auto row = c.first(id); row; row = c.next(row)) {
		if (rows == maxRows)
			return c.fail(MathError.limit, id);
		if (c.doc.name(row) != "mtr")
			return c.fail(MathError.unsupported, row);
		if (c.doc.attribute(row, "rowalign").length || c.doc.attribute(row, "columnalign").length)
			return c.fail(MathError.unsupported, row);
		++c.report.measuredNodes;
		rowIds[rows] = row;
		rowAscent[rows] = max(fm.ascent, size * 0.65);
		rowDescent[rows] = max(fm.descent, size * 0.2);
		size_t col;
		for (auto cell = c.first(row); cell; cell = c.next(cell)) {
			if (col == maxColumns)
				return c.fail(MathError.limit, row);
			if (c.doc.name(cell) != "mtd")
				return c.fail(MathError.unsupported, cell);
			foreach (attr; ["rowspan", "columnspan"]) {
				auto v = c.doc.attribute(cell, attr);
				if (v.length && v != "1")
					return c.fail(MathError.unsupported, cell);
			}
			if (c.doc.attribute(cell, "rowalign").length
					|| c.doc.attribute(cell, "columnalign").length)
				return c.fail(MathError.unsupported, cell);
			if (!measure(c, cell, size, depth + 1))
				return false;
			const b = &c.boxes[cell];
			widths[col] = max(widths[col], b.width);
			rowAscent[rows] = max(rowAscent[rows], b.ascent);
			rowDescent[rows] = max(rowDescent[rows], b.descent);
			++col;
		}
		columns = max(columns, col);
		++rows;
	}
	if (!rows || !columns)
		return c.fail(MathError.unsupported, id);
	Align[maxColumns] aligns;
	Tokens alignment = Tokens(c.doc.attribute(id, "columnalign"));
	Tokens colspacing = Tokens(c.doc.attribute(id, "columnspacing"));
	Tokens rowspacing = Tokens(c.doc.attribute(id, "rowspacing"));
	double width = 0, height = 0;
	foreach (i; 0 .. columns) {
		columnX[i] = width;
		width += widths[i];
		const(char)[] a;
		if (!alignment.next(a) || a == "center")
			aligns[i] = Align.center;
		else if (a == "left")
			aligns[i] = Align.left;
		else if (a == "right")
			aligns[i] = Align.right;
		else
			return c.fail(MathError.unsupported, id);
		if (i + 1 < columns) {
			double gap = size * 0.8;
			if (colspacing.next(a) && (!lengthValue(a, size, fm.xHeight, gap) || gap < 0))
				return c.fail(MathError.unsupported, id);
			width += gap;
		}
	}
	foreach (i; 0 .. rows) {
		rowY[i] = height + rowAscent[i];
		height += rowAscent[i] + rowDescent[i];
		if (i + 1 < rows) {
			double gap = size * 0.16;
			const(char)[] v;
			if (rowspacing.next(v) && (!lengthValue(v, size, fm.xHeight, gap) || gap < 0))
				return c.fail(MathError.unsupported, id);
			height += gap;
		}
	}
	// Align geometric table center on the math axis (quarter em above
	// baseline); every cell within one row shares the same baseline.
	const top = -height / 2 - size * 0.25;
	table.width = width;
	table.ascent = max(0.0, -top);
	table.descent = max(0.0, top + height);
	foreach (i; 0 .. rows) {
		auto row = rowIds[i];
		auto rb = &c.boxes[row];
		rb.size = size;
		rb.width = width;
		rb.ascent = rowAscent[i];
		rb.descent = rowDescent[i];
		rb.y = top + rowY[i];
		size_t col;
		for (auto cell = c.first(row); cell; cell = c.next(cell)) {
			auto b = &c.boxes[cell];
			const extra = widths[col] - b.width;
			b.x = columnX[col] + (aligns[col] == Align.left
					? 0 : aligns[col] == Align.right ? extra : extra / 2);
			b.y = 0;
			++col;
		}
	}
	return true;
}
