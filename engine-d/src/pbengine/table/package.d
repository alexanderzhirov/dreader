/// Independent bounded table model and local reader column geometry.
module pbengine.table;
public import pbengine.table.model : TableGrid, TableRow, TableCell, TableIssue,
	TableDiagnostic, maxTableColumns, maxTableRows, maxTableCells, collectTable;
public import pbengine.table.columns : columnEdges;
public import pbengine.table.query_memo : TableQueryKind, TableQueryAnswer, TableQueryMemo;
