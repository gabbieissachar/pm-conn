// The Editor's table view of a CSV or TSV file (README "CSV and TSV files in the Editor"): the parser and the table it makes. Pure logic, no UI, so unit tests run what the app runs.
//
// The table keeps the file's own bytes and, for every field, where it starts and how long it is, so a file of tens of thousands of rows costs one pass over its bytes and a few bytes per field;
// a field becomes a `String` only when a view asks for it (about forty rows of it are on screen at a time). Parsing is RFC 4180 with the leniency real files need:
//   - a field that starts with `"` is quoted: it runs to the next lone `"`, `""` inside it is one quote, and the delimiter, CR and LF inside it belong to the field;
//   - a quote anywhere else in a field is an ordinary character, and a quoted field that has more after its closing quote (`"ab"cd`) is kept exactly as written, quotes and all, so the
//     file's own mistake shows instead of being repaired in silence;
//   - a quoted field that is never closed runs to the end of the file (`unterminatedQuoteRow` says where it began);
//   - a record ends at LF, CRLF or a lone CR outside quotes; the end of the file ends the last one, so a final line break does not make an empty row, while a blank line in the middle is a row
//     with no fields;
//   - a UTF-8 byte order mark at the start is not part of the first field;
//   - rows may have different numbers of fields: the table is as wide as its widest row, a shorter row reads as empty cells, and a longer one keeps every cell.
// The first row is the header (`row 0`); `dataRowCount` is the rows below it.
import Foundation

public enum CSVDelimiter: UInt8, Equatable, Sendable {
    case comma = 0x2C
    case tab = 0x09
}

public struct CSVTable: Sendable {
    /// A field: where its text starts in `bytes`, how many bytes it is, and whether it is a quoted field with `""` in it (those need one pass to read).
    struct Cell: Sendable {
        var start: UInt32
        /// The length, in the low 31 bits; the top bit says the field holds doubled quotes.
        var lengthAndFlag: UInt32
        static let flag: UInt32 = 0x8000_0000
        var length: Int { Int(lengthAndFlag & ~Self.flag) }
        var hasDoubledQuotes: Bool { lengthAndFlag & Self.flag != 0 }
    }

    public let delimiter: CSVDelimiter
    /// The rows of the file, the header included.
    public let rowCount: Int
    /// The number of fields in the widest row.
    public let columnCount: Int
    /// The row where a quote was opened and never closed (the rest of the file is inside that field), or nil.
    public let unterminatedQuoteRow: Int?
    /// The input was cut short (the part of a big file that was read) and its last, unfinished row was left out.
    public let isCut: Bool
    /// The bytes the table was made from (after the byte order mark).
    public var byteCount: Int { bytes.count }

    let bytes: ContiguousArray<UInt8>
    let cells: ContiguousArray<Cell>
    /// `rowFirstCell[r]` is the index in `cells` of row r's first field; one more entry at the end so a row's field count is a difference.
    let rowFirstCell: ContiguousArray<Int>
    /// Where each row starts, as a byte offset into `bytes`.
    let rowStarts: ContiguousArray<Int>

    /// The rows below the header.
    public var dataRowCount: Int { max(0, rowCount - 1) }
    public var isEmpty: Bool { rowCount == 0 }

    /// How many fields row `row` has (a short row has fewer than `columnCount`).
    public func fieldCount(row: Int) -> Int {
        guard row >= 0, row < rowCount else { return 0 }
        return rowFirstCell[row + 1] - rowFirstCell[row]
    }

    /// The text of the field at `row` and `column`; empty where the row has no such field.
    public func field(_ row: Int, _ column: Int) -> String {
        guard let cell = cell(row, column) else { return "" }
        return string(cell)
    }

    /// How many bytes the field at `row` and `column` takes in the file (0 where the row has none): a cheap bound on how wide it can be drawn, without making a `String` of it.
    public func byteLength(row: Int, column: Int) -> Int { cell(row, column)?.length ?? 0 }

    /// The first row, as text, padded to the table's width.
    public var header: [String] { (0..<columnCount).map { field(0, $0) } }

    /// Where row `row` starts in the file's bytes (`byteOffset(ofRow:)` and `row(atByteOffset:)` map between a row and a place in the text).
    public func byteOffset(ofRow row: Int) -> Int {
        guard rowCount > 0 else { return 0 }
        return rowStarts[min(max(row, 0), rowCount - 1)]
    }

    /// The row that holds the byte at `offset`: the last row that starts at or before it.
    public func row(atByteOffset offset: Int) -> Int {
        guard rowCount > 0 else { return 0 }
        var lo = 0, hi = rowCount - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if rowStarts[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// The line (from 0, lines ending at LF as the text view counts them) the row starts on, so the text view can land where the table was.
    public func line(ofRow row: Int) -> Int {
        let end = byteOffset(ofRow: row)
        var n = 0
        bytes.withUnsafeBufferPointer { p in for i in 0..<min(end, p.count) where p[i] == CSVParser.lf { n += 1 } }
        return n
    }

    /// The row that holds line `line` (from 0), so the table can land where the text view was: the row that starts at or before the first byte of that line.
    public func row(atLine line: Int) -> Int {
        guard line > 0 else { return 0 }
        var n = 0, offset = bytes.count
        bytes.withUnsafeBufferPointer { p in
            for i in 0..<p.count where p[i] == CSVParser.lf {
                n += 1
                if n == line { offset = i + 1; break }
            }
        }
        return row(atByteOffset: offset)
    }

    func cell(_ row: Int, _ column: Int) -> Cell? {
        guard row >= 0, row < rowCount, column >= 0 else { return nil }
        let first = rowFirstCell[row]
        guard column < rowFirstCell[row + 1] - first else { return nil }
        return cells[first + column]
    }

    func string(_ cell: Cell) -> String {
        let start = Int(cell.start), end = start + cell.length
        if !cell.hasDoubledQuotes { return String(decoding: bytes[start..<end], as: UTF8.self) }
        var out = ContiguousArray<UInt8>()
        out.reserveCapacity(cell.length)
        var i = start
        while i < end {
            out.append(bytes[i])
            if bytes[i] == CSVParser.quote { i += 1 }       // the second quote of a doubled pair
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The bytes of a field, for the rules that read a field without making a `String` of it. Nil where the row has no such field.
    func withBytes<R>(row: Int, column: Int, _ body: (UnsafeBufferPointer<UInt8>, _ hasDoubledQuotes: Bool) -> R) -> R? {
        guard let cell = cell(row, column) else { return nil }
        let start = Int(cell.start), end = start + cell.length
        return bytes[start..<end].withUnsafeBufferPointer { body($0, cell.hasDoubledQuotes) }
    }
}

public enum CSVParser {
    static let quote: UInt8 = 0x22
    static let lf: UInt8 = 0x0A
    static let cr: UInt8 = 0x0D

    /// The most bytes one table is made of. A file over `TextFile.sizeLimit` is read from disk for its table, up to this much; the rest is left out and the view says so.
    /// 64 MB is about 600,000 rows of a typical file and a quarter of a gigabyte of memory at the most; a file this big is rare, and a view that read without a limit could take the machine with it.
    public static let byteLimit = 64 << 20

    /// The table of `text`. `delimiter` is the comma of a `.csv` or the tab of a `.tsv`. `isCut` says `text` is only the start of a longer file: a last row that was not ended by a line break
    /// is left out, since it may be half a row.
    public static func parse(_ text: String, delimiter: CSVDelimiter = .comma, isCut: Bool = false) -> CSVTable {
        var copy = text
        return copy.withUTF8 { parse(bytes: $0, delimiter: delimiter, isCut: isCut) }
    }

    /// The table of the bytes in `data` (UTF-8; a byte that is not UTF-8 reads as U+FFFD when its field is read).
    public static func parse(_ data: Data, delimiter: CSVDelimiter = .comma, isCut: Bool = false) -> CSVTable {
        data.withUnsafeBytes { parse(bytes: $0.bindMemory(to: UInt8.self), delimiter: delimiter, isCut: isCut) }
    }

    static func parse(bytes input: UnsafeBufferPointer<UInt8>, delimiter: CSVDelimiter, isCut: Bool) -> CSVTable {
        let d = delimiter.rawValue
        // Offsets are 32 bits to keep a field at 8 bytes; no file the app reads comes near that (`byteLimit`), and a longer input is read up to it.
        let limit = min(input.count, Int(Int32.max) - 1)
        var n = limit
        let cutByLimit = input.count > limit
        var i = 0
        if n >= 3, input[0] == 0xEF, input[1] == 0xBB, input[2] == 0xBF { i = 3 }
        let base = i
        let bytes = ContiguousArray(UnsafeBufferPointer(rebasing: input[base..<n]))
        n -= base
        i = 0

        var cells = ContiguousArray<CSVTable.Cell>()
        var rowFirstCell = ContiguousArray<Int>()
        var rowStarts = ContiguousArray<Int>()
        // A typical row has a handful of fields; this saves the first few doublings.
        cells.reserveCapacity(min(n / 6 + 16, 1 << 22))
        var columns = 0
        var unterminatedRow: Int?
        var lastRowEnded = true      // the last row was ended by a line break (not by the end of the file) outside a quote

        bytes.withUnsafeBufferPointer { p in
            while i < n {
                let row = rowStarts.count
                rowStarts.append(i)
                rowFirstCell.append(cells.count)
                lastRowEnded = false
                // A blank line is a row with no fields.
                if p[i] == CSVParser.lf { i += 1; lastRowEnded = true; continue }
                if p[i] == CSVParser.cr { i += 1; if i < n, p[i] == CSVParser.lf { i += 1 }; lastRowEnded = true; continue }
                fields: while true {
                    if i < n, p[i] == CSVParser.quote {
                        // A quoted field: to the closing quote, `""` being one quote inside it.
                        var j = i + 1
                        var doubled = false
                        var closed = false
                        scan: while true {
                            while j < n, p[j] != CSVParser.quote { j += 1 }
                            if j >= n { break scan }
                            if j + 1 < n, p[j + 1] == CSVParser.quote { doubled = true; j += 2; continue scan }
                            closed = true
                            break scan
                        }
                        if !closed {
                            if unterminatedRow == nil { unterminatedRow = row }
                            cells.append(.init(start: UInt32(i + 1), lengthAndFlag: UInt32(n - (i + 1)) | (doubled ? CSVTable.Cell.flag : 0)))
                            i = n
                            break fields
                        }
                        let after = j + 1
                        if after >= n || p[after] == d || p[after] == CSVParser.lf || p[after] == CSVParser.cr {
                            cells.append(.init(start: UInt32(i + 1), lengthAndFlag: UInt32(j - (i + 1)) | (doubled ? CSVTable.Cell.flag : 0)))
                            i = after
                        } else {
                            // Text after the closing quote: the field is what is written, up to the next delimiter or line break.
                            var k = after
                            while k < n, p[k] != d, p[k] != CSVParser.lf, p[k] != CSVParser.cr { k += 1 }
                            cells.append(.init(start: UInt32(i), lengthAndFlag: UInt32(k - i)))
                            i = k
                        }
                    } else {
                        var j = i
                        while j < n, p[j] != d, p[j] != CSVParser.lf, p[j] != CSVParser.cr { j += 1 }
                        cells.append(.init(start: UInt32(i), lengthAndFlag: UInt32(j - i)))
                        i = j
                    }
                    // `i` is at a delimiter, a line break or the end.
                    if i < n, p[i] == d {
                        i += 1
                        if i >= n { cells.append(.init(start: UInt32(n), lengthAndFlag: 0)); break fields }     // "a," ends with an empty field
                        continue fields
                    }
                    if i < n {
                        if p[i] == CSVParser.cr { i += 1; if i < n, p[i] == CSVParser.lf { i += 1 } } else { i += 1 }
                        lastRowEnded = true
                    }
                    break fields
                }
                columns = max(columns, cells.count - rowFirstCell[row])
            }
        }

        var cut = false
        // The input is only the start of a longer file: a last row with no line break after it may be half a row, so it is left out.
        if (isCut || cutByLimit), !lastRowEnded, !rowStarts.isEmpty {
            rowStarts.removeLast()
            cells.removeSubrange(rowFirstCell.removeLast()...)
            cut = true
            if let u = unterminatedRow, u >= rowStarts.count { unterminatedRow = nil }
            columns = 0
            for r in 0..<rowStarts.count {
                let end = r + 1 < rowStarts.count ? rowFirstCell[r + 1] : cells.count
                columns = max(columns, end - rowFirstCell[r])
            }
        } else if isCut || cutByLimit {
            cut = true
        }
        rowFirstCell.append(cells.count)
        return CSVTable(delimiter: delimiter, rowCount: rowStarts.count, columnCount: columns, unterminatedQuoteRow: unterminatedRow, isCut: cut,
                        bytes: bytes, cells: cells, rowFirstCell: rowFirstCell, rowStarts: rowStarts)
    }
}
