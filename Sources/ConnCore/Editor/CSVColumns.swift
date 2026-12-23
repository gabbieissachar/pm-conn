// What a table view needs to know about the columns of a `CSVTable` besides their text (README "CSV and TSV files in the Editor"): which columns hold numbers (they are right-aligned),
// which rows are measured to size a column, and the layout of the columns across the row (where each starts, which one a point is in, which border a point is on). Pure rules, no UI.
import Foundation

public enum CSVColumns {
    /// How many rows below the header are read to decide whether a column holds numbers.
    public static let numberSampleRows = 1000
    /// A column is right-aligned when at least this share of its non-empty cells in those rows read as numbers.
    public static let numberShare = 0.9

    // MARK: numbers

    /// Whether `text` reads as one number: an optional sign, an optional currency sign (`$ € £ ¥`), digits with or without thousands commas in groups of three, an optional fraction, an optional
    /// exponent and an optional `%`; a number may also start at its point (`.5`). Spaces around it are ignored. `1,234.50`, `-12`, `$3`, `45%`, `1e-9` are numbers; `12abc`, `1,23`, `0x1F`, `3.` and an empty field are not.
    public static func isNumber(_ text: String) -> Bool {
        var copy = text
        return copy.withUTF8 { isNumber($0) }
    }

    static func isNumber(_ p: UnsafeBufferPointer<UInt8>) -> Bool {
        var i = 0, n = p.count
        while i < n, p[i] == 0x20 { i += 1 }
        while n > i, p[n - 1] == 0x20 { n -= 1 }
        guard i < n else { return false }
        func digit(_ k: Int) -> Bool { k < n && p[k] >= 0x30 && p[k] <= 0x39 }
        // Sign, then a currency sign (in this order: `-$5`; `$-5` is not written).
        if p[i] == 0x2B || p[i] == 0x2D { i += 1 }
        if i < n, p[i] == 0x24 { i += 1 }                                                                              // $
        else if i + 1 < n, p[i] == 0xC2, p[i + 1] == 0xA3 || p[i + 1] == 0xA5 { i += 2 }                            // £ ¥
        else if i + 2 < n, p[i] == 0xE2, p[i + 1] == 0x82, p[i + 2] == 0xAC { i += 3 }                              // €
        var integerDigits = 0
        while digit(i) { i += 1; integerDigits += 1 }
        if integerDigits > 0, i < n, p[i] == 0x2C {
            // Thousands groups: 1 to 3 digits first, then `,ddd` each.
            guard integerDigits <= 3 else { return false }
            while i < n, p[i] == 0x2C {
                guard digit(i + 1), digit(i + 2), digit(i + 3), !digit(i + 4) else { return false }
                i += 4
            }
        }
        if i < n, p[i] == 0x2E {
            i += 1
            var fraction = 0
            while digit(i) { i += 1; fraction += 1 }
            guard fraction > 0 else { return false }
        } else if integerDigits == 0 {
            return false
        }
        if i < n, p[i] == 0x65 || p[i] == 0x45 {
            i += 1
            if i < n, p[i] == 0x2B || p[i] == 0x2D { i += 1 }
            var exponent = 0
            while digit(i) { i += 1; exponent += 1 }
            guard exponent > 0 else { return false }
        }
        if i < n, p[i] == 0x25 { i += 1 }
        return i == n
    }

    /// A cell that says "no value" in a column of numbers: it does not count against the column being numeric.
    static func isPlaceholder(_ p: UnsafeBufferPointer<UInt8>) -> Bool {
        var i = 0, n = p.count
        while i < n, p[i] == 0x20 { i += 1 }
        while n > i, p[n - 1] == 0x20 { n -= 1 }
        if i == n { return true }
        guard n - i <= 6 else { return false }
        let word = String(decoding: UnsafeBufferPointer(rebasing: p[i..<n]), as: UTF8.self).lowercased()
        // "-", an en dash and an em dash, "?" and the words spreadsheets and exports write for "no value".
        return ["-", "\u{2013}", "\u{2014}", "?", "n/a", "na", "null", "none", "nan", "#n/a", "#value!"].contains(word)
    }

    /// For each column of `table`, whether it holds numbers: at least `numberShare` of its cells that say something (empty cells and placeholders such as `N/A` and `-` do not count) in the first
    /// `sampleRows` rows below the header read as numbers, and at least one does.
    public static func numericColumns(of table: CSVTable, sampleRows: Int = numberSampleRows) -> [Bool] {
        guard table.columnCount > 0, table.rowCount > 1 else { return Array(repeating: false, count: table.columnCount) }
        let last = min(table.rowCount - 1, sampleRows)
        var numbers = [Int](repeating: 0, count: table.columnCount)
        var counted = [Int](repeating: 0, count: table.columnCount)
        for row in 1...last {
            for column in 0..<table.fieldCount(row: row) {
                table.withBytes(row: row, column: column) { p, doubled in
                    if isPlaceholder(p) { return }
                    counted[column] += 1
                    if !doubled, isNumber(p) { numbers[column] += 1 }
                }
            }
        }
        return (0..<table.columnCount).map { numbers[$0] > 0 && Double(numbers[$0]) >= numberShare * Double(counted[$0]) }
    }

    // MARK: sizing

    /// The rows (indices into the table, header excluded) whose text is measured to size a column: the first `limit / 2` rows, then rows spread evenly over the rest up to the last one, so a column whose
    /// widest cell is far down is still seen without measuring every row of a file with tens of thousands. All the rows when there are no more than `limit`.
    public static func sampledRows(rowCount: Int, limit: Int = 500) -> [Int] {
        guard rowCount > 1, limit > 0 else { return [] }
        let data = rowCount - 1
        if data <= limit { return Array(1...data) }
        let head = limit / 2
        var rows = Array(1...head)
        let rest = data - head, spread = limit - head
        // Evenly spaced from the first row after the head to the very last one.
        for k in 0..<spread { rows.append(1 + head + (spread > 1 ? (k * (rest - 1)) / (spread - 1) : rest - 1)) }
        return rows
    }

    /// The width a column gets from the widest text in it: `measured` points of text, the cell's two paddings added, then held between `minimum` and `maximum`. A column wider than `maximum` is
    /// drawn at `maximum` (its long cells end in an ellipsis and carry the whole text in a tooltip); the person can drag it wider.
    public static func fittedWidth(measured: Double, padding: Double, minimum: Double = minAutoWidth, maximum: Double = maxAutoWidth) -> Double {
        min(max((measured + 2 * padding).rounded(.up), minimum), maximum)
    }

    public static let minAutoWidth = 56.0
    public static let maxAutoWidth = 320.0
    /// The narrowest a column can be dragged to and the widest.
    public static let minWidth = 32.0
    public static let maxWidth = 2000.0
}

/// Where the columns of a table are across the row: the width of each, where each starts, which one holds a point and which border is near a point. Widths are whole points so every border
/// falls on a pixel.
public struct CSVColumnLayout: Equatable, Sendable {
    public private(set) var widths: [Double]
    /// `offsets[c]` is where column c starts; one more entry at the end is the total width.
    public private(set) var offsets: [Double]

    public init(widths: [Double]) {
        self.widths = widths.map { $0.rounded() }
        offsets = []
        rebuild()
    }

    public var count: Int { widths.count }
    public var totalWidth: Double { offsets.last ?? 0 }

    private mutating func rebuild() {
        offsets = [0]
        offsets.reserveCapacity(widths.count + 1)
        var x = 0.0
        for w in widths { x += w; offsets.append(x) }
    }

    /// Sets the width of column `c` (clamped to the column limits and made a whole number of points). False when it did not change.
    @discardableResult
    public mutating func setWidth(_ width: Double, at c: Int) -> Bool {
        guard widths.indices.contains(c) else { return false }
        let w = min(max(width, CSVColumns.minWidth), CSVColumns.maxWidth).rounded()
        guard w != widths[c] else { return false }
        widths[c] = w
        rebuild()
        return true
    }

    /// The column that holds `x` (measured from the left of the first column); nil to the right of the last, or left of the first.
    public func column(atX x: Double) -> Int? {
        guard x >= 0, x < totalWidth else { return nil }
        var lo = 0, hi = widths.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if offsets[mid] <= x { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// The columns that show anywhere in `minX..<maxX`.
    public func columns(from minX: Double, to maxX: Double) -> Range<Int> {
        guard !widths.isEmpty, maxX > minX, maxX > 0, minX < totalWidth else { return 0..<0 }
        let first = column(atX: max(0, minX)) ?? 0
        let last = column(atX: min(maxX - 0.0001, totalWidth - 0.001)) ?? (widths.count - 1)
        return first..<(last + 1)
    }

    /// The column whose right border is within `tolerance` of `x`, for the grab handle of a column's width. The nearest wins.
    public func borderColumn(nearX x: Double, tolerance: Double) -> Int? {
        guard !widths.isEmpty else { return nil }
        let probe = column(atX: min(max(x, 0), totalWidth - 0.001)) ?? 0
        var best: (column: Int, distance: Double)?
        for c in max(0, probe - 1)...min(widths.count - 1, probe + 1) {
            let distance = abs(offsets[c + 1] - x)
            if distance <= tolerance, distance < (best?.distance ?? .infinity) { best = (c, distance) }
        }
        return best?.column
    }
}
