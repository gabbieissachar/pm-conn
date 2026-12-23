// What is selected in the table view, and what Copy puts on the pasteboard for it (README "CSV and TSV files in the Editor"). Pure rules, no UI.
// Rows here count the rows below the header, from 0: the header is not a row of the selection (a click on a column's title selects the column's cells).
import Foundation

public struct CSVSelection: Equatable, Sendable {
    /// The cell where the selection began, and the cell that moves when it is extended (the one the keys act on).
    public var anchorRow: Int
    public var anchorColumn: Int
    public var focusRow: Int
    public var focusColumn: Int

    public init(anchorRow: Int, anchorColumn: Int, focusRow: Int, focusColumn: Int) {
        self.anchorRow = anchorRow; self.anchorColumn = anchorColumn; self.focusRow = focusRow; self.focusColumn = focusColumn
    }

    public static func cell(row: Int, column: Int) -> CSVSelection { .init(anchorRow: row, anchorColumn: column, focusRow: row, focusColumn: column) }

    /// Rows `from` to `to`, all columns.
    public static func rows(from: Int, to: Int, columns: Int) -> CSVSelection { .init(anchorRow: from, anchorColumn: 0, focusRow: to, focusColumn: max(0, columns - 1)) }

    /// Columns `from` to `to`, all rows.
    public static func columns(from: Int, to: Int, rows: Int) -> CSVSelection { .init(anchorRow: 0, anchorColumn: from, focusRow: max(0, rows - 1), focusColumn: to) }

    public static func all(rows: Int, columns: Int) -> CSVSelection { .init(anchorRow: 0, anchorColumn: 0, focusRow: max(0, rows - 1), focusColumn: max(0, columns - 1)) }

    public var rows: ClosedRange<Int> { min(anchorRow, focusRow)...max(anchorRow, focusRow) }
    public var columns: ClosedRange<Int> { min(anchorColumn, focusColumn)...max(anchorColumn, focusColumn) }
    public var cellCount: Int { rows.count * columns.count }
    public var isSingleCell: Bool { cellCount == 1 }

    /// The same selection with its moving corner at `row` and `column` (a shift-click, a drag).
    public func extended(toRow row: Int, column: Int) -> CSVSelection {
        var s = self
        s.focusRow = row; s.focusColumn = column
        return s
    }

    /// The selection after an arrow key: the moving corner goes `dRow` rows and `dColumn` columns, held inside a table of `rowCount` rows by `columnCount` columns. Without `extending` the selection
    /// becomes the one cell it lands on; with it the other corner stays.
    public func moved(rows dRow: Int, columns dColumn: Int, extending: Bool, rowCount: Int, columnCount: Int) -> CSVSelection {
        guard rowCount > 0, columnCount > 0 else { return self }
        let r = min(max(focusRow + dRow, 0), rowCount - 1), c = min(max(focusColumn + dColumn, 0), columnCount - 1)
        return extending ? extended(toRow: r, column: c) : .cell(row: r, column: c)
    }

    /// The selection held inside a table of `rows` by `columns` (after the file changed under it); nil when there is nothing to select.
    public func clamped(rows: Int, columns: Int) -> CSVSelection? {
        guard rows > 0, columns > 0 else { return nil }
        func clamp(_ v: Int, _ n: Int) -> Int { min(max(v, 0), n - 1) }
        return .init(anchorRow: clamp(anchorRow, rows), anchorColumn: clamp(anchorColumn, columns), focusRow: clamp(focusRow, rows), focusColumn: clamp(focusColumn, columns))
    }
}

public enum CSVClipboard {
    /// What Copy puts on the pasteboard for `selection`. One cell is its text, as it is in the file (quotes undone). Several cells are rows of tab-separated text with a line break after each row but
    /// the last, the form a spreadsheet pastes into cells: a cell that holds a tab, a line break or a quote is written in quotes with its quotes doubled, so it comes back as one cell.
    public static func text(of table: CSVTable, selection: CSVSelection) -> String {
        let rows = selection.rows, columns = selection.columns
        guard table.rowCount > 1, rows.lowerBound + 1 < table.rowCount else { return "" }
        if selection.isSingleCell { return table.field(rows.lowerBound + 1, columns.lowerBound) }
        var out = ""
        let lastRow = min(rows.upperBound, table.dataRowCount - 1)
        for r in rows.lowerBound...lastRow {
            if r > rows.lowerBound { out += "\n" }
            for c in columns {
                if c > columns.lowerBound { out += "\t" }
                out += quoted(table.field(r + 1, c))
            }
        }
        return out
    }

    /// `value` as one cell of tab-separated text.
    public static func quoted(_ value: String) -> String {
        guard value.utf8.contains(where: { $0 == 0x09 || $0 == 0x0A || $0 == 0x0D || $0 == 0x22 }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// The text of column `column` for the tooltip and the copy of a column's name: a header cell as written.
    public static func columnName(of table: CSVTable, column: Int) -> String { table.field(0, column) }
}
