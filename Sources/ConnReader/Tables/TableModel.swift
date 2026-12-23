// A reply's table (decision NR3=a): one attachment character in the text, drawn by a SwiftUI Grid lent from a pool (TableViews.swift)
// or, by a preference, with CoreText (DrawnTable.swift), with its words mirrored so that find and copy see them. This file is the
// table's data, its mirrored words and its measured size. Foundation and CoreText only: macOS and iOS.
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class TableModel {
    /// Row 0 is the header.
    let rows: [[[Inline]]]
    let columns: Int

    /// One per column: 0 left, 1 centre, 2 right (missing columns are left).
    let align: [UInt8]

    convenience init(header: [[Inline]], rows: [[[Inline]]], align: [UInt8] = []) { self.init(allRows: [header] + rows, align: align) }

    private let givenWidths: [CGFloat]?

    init(allRows: [[[Inline]]], align: [UInt8] = [], widths: [CGFloat]? = nil) {
        self.rows = allRows
        self.align = align
        self.columns = widths?.count ?? allRows.map(\.count).max() ?? 0
        self.givenWidths = widths
        self.mirror = Self.makeMirror(allRows, columns: columns)
    }

    func cell(_ r: Int, _ c: Int) -> [Inline] { Self.cell(rows, r, c) }
    func alignment(_ c: Int) -> UInt8 { c < align.count ? align[c] : 0 }
    static func cell(_ rows: [[[Inline]]], _ r: Int, _ c: Int) -> [Inline] { c < rows[r].count ? rows[r][c] : [] }

    /// A cell's words on one line, as the mirror holds them (a tab or a line break inside a cell would read as a new cell or row).
    func cellText(_ r: Int, _ c: Int) -> String { Self.cellText(rows, r, c) }
    static func cellText(_ rows: [[[Inline]]], _ r: Int, _ c: Int) -> String {
        cell(rows, r, c).map(\.text).joined().replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")
    }

    // MARK: The mirror: the table's words as find and copy see them, a tab between cells and a line per row (what a browser's copy of
    // an HTML table gives, and what a spreadsheet pastes as cells: decision NR10).

    /// Made once, when the table is made: find runs off the main thread and reads it.
    let mirror: (text: String, length: Int, cellStarts: [[Int]])

    private static func makeMirror(_ rows: [[[Inline]]], columns: Int) -> (text: String, length: Int, cellStarts: [[Int]]) {
        var text = ""
        var starts: [[Int]] = []
        var at = 0
        for r in 0..<rows.count {
            var rowStarts: [Int] = []
            for c in 0..<columns {
                if c > 0 { text += "\t"; at += 1 }
                rowStarts.append(at)
                let w = cellText(rows, r, c)
                text += w; at += w.utf16.count
            }
            starts.append(rowStarts)
            if r < rows.count - 1 { text += "\n"; at += 1 }
        }
        return (text, at, starts)
    }

    /// The cell an offset of the mirror falls in, and the offset within that cell's words.
    func locate(_ offset: Int) -> (row: Int, col: Int, inCell: Int) {
        let starts = mirror.cellStarts
        var r = 0
        while r + 1 < starts.count && starts[r + 1][0] <= offset { r += 1 }
        var c = 0
        while c + 1 < starts[r].count && starts[r][c + 1] <= offset { c += 1 }
        return (r, c, offset - starts[r][c])
    }

    // MARK: Size. Measured with the same fonts the Grid draws with, so the attachment's height is known before any view exists
    // (TextKit asks for it while laying out, on the main thread). `layout` and `stretched` are not safe from two threads: `TurnText.clipped`,
    // which may run off the main one, measures a copy of its own.

    /// The page's table type (`.md table`: 14) and cell padding.
    static let fontSize = CGFloat(PageTokens.Size.table)
    /// The room the page's line height (1.4) adds to a line: between two lines of a cell, and half of it above the first and under the last.
    static let lineSpacing = Styles.lineSpacing(size: PageTokens.Size.table, ratio: PageTokens.Size.tableLine, font: PFont.systemFont(ofSize: fontSize))
    static let padX: CGFloat = 8, padY: CGFloat = 5 + lineSpacing / 2
    static let maxWidth: CGFloat = 240
    static let scrollBarRoom: CGFloat = 14

    struct Layout { let widths: [CGFloat]; let heights: [CGFloat]; let size: CGSize }

    private(set) lazy var layout: Layout = self.sharingWords { self.measure(self.givenWidths ?? self.natural) }
    private var filled: (width: CGFloat, layout: Layout)?
    /// While a size is being worked out (`sharingWords`): each cell's words are made once, the first time they are asked for, for the natural
    /// widths and the heights at them and at the stretched ones, not once for each. Nil the rest of the time, and when the answer was cached.
    private var sharing = false
    private var spare: [[NSAttributedString]]?
    /// How many cells' words this table has made, in all (a cached answer makes none).
    private(set) var cellsMade = 0

    /// The layout of a table drawn `fill` wide: the page's tables fill their box, so what the words leave over is shared out by width and the
    /// rows are as tall as their words are at those widths. A table as wide as `fill` or wider keeps its own.
    func stretched(to fill: CGFloat) -> Layout {
        sharingWords {
            let own = layout
            let total = own.widths.reduce(0, +)
            let over = fill - own.size.width
            guard over > 0, total > 0 else { return own }
            if let f = filled, f.width == fill { return f.layout }
            let out = measure(own.widths.map { $0 + over * ($0 / total) })
            filled = (fill, out)
            return out
        }
    }

    /// Runs `body` with every cell's words made at most once. Not safe from two threads, as the rest of the size.
    private func sharingWords<T>(_ body: () -> T) -> T {
        guard !sharing else { return body() }
        sharing = true
        defer { sharing = false; spare = nil }
        return body()
    }

    // The attributes a cell is measured with are made once. A paragraph style of its own in each cell's attributes is a new attribute set
    // for Foundation to keep and, when the words are let go, to forget again. In a sample of the reader's fold cut, which measures every
    // table of a conversation, that was about half of the time a table took to measure.
    private static let bodyAttributes = attributes(PFont.systemFont(ofSize: fontSize))
    private static let headerAttributes = attributes(PFont.systemFont(ofSize: fontSize, weight: .semibold))
    private static func attributes(_ font: PFont) -> [NSAttributedString.Key: Any] {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = lineSpacing
        return [.font: font, .paragraphStyle: para.copy() as! NSParagraphStyle]
    }

    private func words(_ r: Int, _ c: Int) -> NSAttributedString {
        guard sharing else { return made(r, c) }
        if spare == nil { spare = (0..<rows.count).map { i in (0..<columns).map { j in made(i, j) } } }
        return spare![r][c]
    }

    private func made(_ r: Int, _ c: Int) -> NSAttributedString {
        cellsMade += 1
        return NSAttributedString(string: cellText(r, c), attributes: r == 0 ? Self.headerAttributes : Self.bodyAttributes)
    }

    /// The columns' widths when the words alone set them.
    private var natural: [CGFloat] {
        // The page's least widths count the cell's padding: 5.5 rem, and 2.5 rem for the first column.
        var widths = (0..<columns).map { ($0 == 0 ? ContentLook.firstCellMinWidth : ContentLook.cellMinWidth) - 2 * Self.padX }
        for r in 0..<rows.count {
            for c in 0..<columns {
                // 8 points of slack: SwiftUI's Text draws a bold header a little wider than this measure on iOS, and with 2 points
                // "Col 4 summary" wrapped and its second line sat over the first row (the phone check's shot, 2026-12-13).
                // A header never wraps (`.md th`), however long it is.
                let wanted = ceil(words(r, c).size().width) + 8
                widths[c] = max(widths[c], r == 0 ? wanted : min(Self.maxWidth, wanted))
            }
        }
        return widths
    }

    private func measure(_ widths: [CGFloat]) -> Layout {
        let body = PFont.systemFont(ofSize: Self.fontSize)
        var heights: [CGFloat] = []
        for r in 0..<rows.count {
            var h: CGFloat = ceil(body.ascender - body.descender + body.leading)
            for c in 0..<columns {
                let rect = words(r, c).boundingRect(with: CGSize(width: widths[c], height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                h = max(h, ceil(rect.height))
            }
            heights.append(h + 2 * Self.padY + 1)
        }
        let w = widths.reduce(0) { $0 + $1 + 2 * Self.padX } + 1
        return Layout(widths: widths, heights: heights, size: CGSize(width: w, height: heights.reduce(0, +) + 1 + Self.scrollBarRoom))
    }
}
