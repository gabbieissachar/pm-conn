// What the Editor's table view keeps for one CSV or TSV tab (README "CSV and TSV files in the Editor"): the parsed table, the column widths, what is selected, where the table is scrolled.
// One of these lives for as long as its tab is open, so switching to another tab and back never parses the file again and never loses the person's place or column widths. The parsing and the
// measuring of column widths run off the main thread; a table of tens of thousands of rows is on screen as soon as its first rows are drawn (`CSVGridView` draws only the rows that show).
import SwiftUI
import AppKit
import CoreText
import ConnCore

/// The text of the table as it is drawn and measured: one font for the cells, one for the titles, one for the row numbers, and the ways of measuring them that do not touch a window.
enum CSVText {
    static let cellFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    static let titleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    /// The mark drawn for a line break inside a cell, which the table shows on one line.
    static let lineBreakMark = "↵"

    /// How wide `text` is in `font`, in points. CoreText, so it can run off the main thread. Only the start of a long text is measured: nothing wider than that is ever shown.
    static func width(_ text: String, font: NSFont, limit: Int = 160) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let shown = text.utf8.count > limit * 4 ? String(text.prefix(limit)) : text
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: shown, attributes: [.font: font]))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// `text` as it is drawn in one line: each line break (LF, CRLF or CR) becomes the mark.
    static func oneLine(_ text: String) -> String {
        guard text.utf8.contains(where: { $0 == 0x0A || $0 == 0x0D }) else { return text }
        var out = ""
        var previousWasCR = false
        for ch in text.unicodeScalars {
            if ch == "\n" { if !previousWasCR { out += lineBreakMark }; previousWasCR = false }
            else if ch == "\r" { out += lineBreakMark; previousWasCR = true }
            else { out.unicodeScalars.append(ch); previousWasCR = false }
        }
        return out
    }

    /// The height of one line of `font`.
    static func lineHeight(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) }

    /// The width of a column of the digit `0` in `font`, as wide as `digits` digits.
    static func digitsWidth(_ digits: Int, font: NSFont) -> CGFloat { width(String(repeating: "0", count: digits), font: font) }
}

enum CSVSizer {
    static let padding: Double = 8

    /// The width each column gets from its title and the widest text among the sampled rows, within the limits of `CSVColumns.fittedWidth`.
    static func autoWidths(_ table: CSVTable) -> [Double] {
        guard table.columnCount > 0 else { return [] }
        let rows = CSVColumns.sampledRows(rowCount: table.rowCount)
        return (0..<table.columnCount).map { c in
            var widest = Double(CSVText.width(CSVText.oneLine(table.field(0, c)), font: CSVText.titleFont))
            for r in rows {
                // A field of a few bytes cannot be wider than the widest found so far (no character is 14 points wide for each byte it takes): skip measuring it.
                guard Double(table.byteLength(row: r, column: c)) * 14 > widest else { continue }
                widest = max(widest, Double(CSVText.width(CSVText.oneLine(table.field(r, c)), font: CSVText.cellFont)))
            }
            return CSVColumns.fittedWidth(measured: widest, padding: padding)
        }
    }

    /// The width that shows every sampled cell of column `c` whole: for the double click on a column's border. At most 1,000 points, so one very long cell does not make a column that cannot be read.
    static func contentWidth(_ table: CSVTable, column c: Int) -> Double {
        var widest = Double(CSVText.width(CSVText.oneLine(table.field(0, c)), font: CSVText.titleFont))
        for r in CSVColumns.sampledRows(rowCount: table.rowCount, limit: 2000) {
            guard Double(table.byteLength(row: r, column: c)) * 14 > widest else { continue }
            widest = max(widest, Double(CSVText.width(CSVText.oneLine(table.field(r, c)), font: CSVText.cellFont)))
        }
        return CSVColumns.fittedWidth(measured: widest, padding: padding, minimum: CSVColumns.minWidth, maximum: 1000)
    }
}

@MainActor
final class CSVViewModel: ObservableObject {
    enum Phase: Equatable { case loading, ready, failed(String) }

    /// A table and what was worked out about it, as one read of the file.
    struct Loaded {
        let table: CSVTable
        let numeric: [Bool]
        let autoWidths: [Double]
        /// The file's size on disk (the text's size for a file with no path), for the status line.
        let fileBytes: Int
        /// The table was read from the disk (a file over the editor's size limit) and not from the tab's text.
        let fromDisk: Bool
        /// The tab's `revision` the table was made from (for a table made from the text).
        let revision: Int
        /// What the file looked like when it was read (for a table made from the disk).
        let stamp: DiskStamp?
        let parseSeconds: Double
        let measureSeconds: Double

        var dataRowCount: Int { table.dataRowCount }
    }

    @Published private(set) var phase = Phase.loading
    @Published private(set) var loaded: Loaded?
    /// True when a first read has taken long enough that the view says so (a quick one never flashes a note).
    @Published private(set) var showsProgress = false
    /// Counts up when the table, the widths or the selection changed in a way the grid must redraw for.
    @Published private(set) var version = 0

    /// What the table keeps for the tab: the columns, the selection and the place.
    private(set) var layout = CSVColumnLayout(widths: [])
    private(set) var selection: CSVSelection?
    var scrollOffset = CGPoint.zero
    private var userSized: Set<Int> = []
    private var pendingLine: Int?
    private var generation = 0
    private(set) var loads = 0

    /// The grid that shows this table now (a tab shows one at a time).
    weak var grid: CSVGridView?
    /// The keyboard goes to the grid when it appears (a file opened from the Editor's own side).
    var wantsKeyboard = false

    /// Where Copy writes. A check points it at a private pasteboard so it never replaces the person's clipboard.
    static var pasteboard: NSPasteboard = .general
    /// One line and an optional second line, shown briefly at the bottom of the window (set by the Editor).
    var onNotice: ((String, String?) -> Void)?

    var table: CSVTable? { loaded?.table }
    var numeric: [Bool] { loaded?.numeric ?? [] }

    // MARK: reading the file

    /// The tab is on screen: read its file unless the table on hand is already of what the tab holds now.
    func show(_ doc: TextFile) {
        if let l = loaded, isCurrent(l, for: doc) { return }
        load(doc)
    }

    /// The tab's text changed (a reload, a save from elsewhere): read it again, keeping the place and the widths the person chose.
    func refresh(_ doc: TextFile) { load(doc) }

    private func isCurrent(_ l: Loaded, for doc: TextFile) -> Bool {
        if doc.kind == .text { return !l.fromDisk && l.revision == doc.revision }
        guard l.fromDisk, let url = doc.url else { return false }
        return DiskStamp.read(url.resolvingSymlinksInPath()) == l.stamp
    }

    private enum Source: Sendable { case text(String), disk(URL) }

    private func load(_ doc: TextFile) {
        guard let delimiter = doc.tableDelimiter else { phase = .failed("This is not a CSV or TSV file"); return }
        generation += 1
        let gen = generation
        loads += 1
        if loaded == nil {
            phase = .loading
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self = self, gen == self.generation, self.loaded == nil else { return }
                self.showsProgress = true
            }
        }
        let source: Source = doc.kind == .text ? .text(doc.text) : .disk(doc.url?.resolvingSymlinksInPath() ?? URL(fileURLWithPath: "/"))
        let revision = doc.revision
        let textBytes = doc.kind == .text ? doc.text.utf8.count : 0
        let url = doc.url?.resolvingSymlinksInPath()
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result { try Self.read(source, delimiter: delimiter, revision: revision, textBytes: textBytes, url: url) }
            await MainActor.run { [weak self] in
                guard let self = self, gen == self.generation else { return }
                switch result {
                case .success(let l): self.apply(l)
                case .failure(let e): self.fail("\(e)")
                }
            }
        }
    }

    nonisolated private static func read(_ source: Source, delimiter: CSVDelimiter, revision: Int, textBytes: Int, url: URL?) throws -> Loaded {
        let t0 = Date()
        let table: CSVTable
        var stamp: DiskStamp?
        var fileBytes = textBytes
        let fromDisk: Bool
        switch source {
        case .text(let text):
            table = CSVParser.parse(text, delimiter: delimiter)
            fromDisk = false
            if let url = url, let s = DiskStamp.read(url) { fileBytes = s.size }
        case .disk(let file):
            stamp = DiskStamp.read(file)
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: CSVParser.byteLimit) ?? Data()
            fileBytes = stamp?.size ?? data.count
            table = CSVParser.parse(data, delimiter: delimiter, isCut: fileBytes > data.count)
            fromDisk = true
        }
        let t1 = Date()
        let numeric = CSVColumns.numericColumns(of: table)
        let widths = CSVSizer.autoWidths(table)
        let t2 = Date()
        return Loaded(table: table, numeric: numeric, autoWidths: widths, fileBytes: fileBytes, fromDisk: fromDisk, revision: revision, stamp: stamp,
                      parseSeconds: t1.timeIntervalSince(t0), measureSeconds: t2.timeIntervalSince(t1))
    }

    private func apply(_ l: Loaded) {
        var widths = l.autoWidths
        // The same columns as before: the widths the person dragged stay; anything else starts over from the new content.
        if layout.count == widths.count {
            for c in userSized where c < widths.count { widths[c] = layout.widths[c] }
        } else {
            userSized = []
        }
        layout = CSVColumnLayout(widths: widths)
        selection = selection?.clamped(rows: l.table.dataRowCount, columns: l.table.columnCount)
        loaded = l
        phase = .ready
        showsProgress = false
        version += 1
        // SwiftUI does not call `updateNSView` for a representable whose own value did not change, and the model is one reference: the grid is told directly.
        grid?.refresh()
    }

    private func fail(_ why: String) {
        loaded = nil
        phase = .failed(why)
        showsProgress = false
        version += 1
        grid?.refresh()
    }

    // MARK: columns

    /// The person dragged a column's border (or asked to fit it): that width stays across reloads.
    func setWidth(_ width: Double, column c: Int) {
        guard layout.count > c, c >= 0 else { return }
        var l = layout
        guard l.setWidth(width, at: c) else { return }
        layout = l
        userSized.insert(c)
        grid?.layoutDidChange()
    }

    /// The width that shows column `c`'s sampled cells whole (a double click on its border).
    func fit(column c: Int) {
        guard let t = table, c >= 0, c < t.columnCount else { return }
        setWidth(CSVSizer.contentWidth(t, column: c), column: c)
    }

    var customWidthColumns: Set<Int> { userSized }

    // MARK: selection and copy

    func setSelection(_ s: CSVSelection?) {
        guard s != selection else { return }
        selection = s
        grid?.selectionDidChange()
    }

    func selectAll() {
        guard let t = table, t.dataRowCount > 0, t.columnCount > 0 else { return }
        setSelection(.all(rows: t.dataRowCount, columns: t.columnCount))
    }

    /// The text Copy would put on the pasteboard for the selection (nil with nothing selected).
    func selectedText() -> String? {
        guard let t = table, let s = selection else { return nil }
        return CSVClipboard.text(of: t, selection: s)
    }

    /// Puts `text` on the pasteboard and says so.
    func copy(_ text: String, what: String) {
        let pb = Self.pasteboard
        pb.clearContents()
        pb.setString(text, forType: .string)
        onNotice?("Copied \(what)", text.count > 60 ? "\(text.count) characters" : nil)
    }

    func copySelection() {
        guard let t = table, let s = selection else { return }
        let cells = s.cellCount
        if cells <= 50_000 {
            copy(CSVClipboard.text(of: t, selection: s), what: cells == 1 ? "the cell" : "\(cells) cells")
            return
        }
        // A selection of this size takes a moment to put into text: it is made off the main thread.
        Task.detached(priority: .userInitiated) { [weak self] in
            let text = CSVClipboard.text(of: t, selection: s)
            await MainActor.run { [weak self] in self?.copy(text, what: "\(cells) cells") }
        }
    }

    // MARK: place

    /// The Text view's top line: the table scrolls to the row that starts at or before it, now if it is on screen, else when it is next drawn.
    func request(line: Int) {
        if let g = grid, g.hasContent { scroll(g, toLine: line) } else { pendingLine = line }
    }

    /// The request that came before the grid had a table to show, once (the grid asks after it has drawn one).
    func takePendingLine() -> Int? { defer { pendingLine = nil }; return pendingLine }

    func scroll(_ grid: CSVGridView, toLine line: Int) {
        guard let t = table else { return }
        // The row that holds the line; the header (row 0 of the file) is always on screen, so the first row of the table is the first one below it.
        grid.scrollRowToTop(max(0, t.row(atLine: line) - 1))
    }

    /// The line of the text where the table's top row starts: the Text view lands there. The table scrolled to its start is at the header, line 0.
    var topLine: Int {
        guard let t = table else { return 0 }
        let y = grid?.scrollY ?? scrollOffset.y
        if y <= 0 { return 0 }
        return t.line(ofRow: Int(y / CSVGridView.rowHeight) + 1)
    }

    func focus() { grid?.focusGrid() }

    // MARK: words for the status line

    private func n(_ v: Int) -> String { Self.number.string(from: NSNumber(value: v)) ?? "\(v)" }

    /// "1,203 rows" (the rows below the header).
    var rowsText: String {
        guard let t = table else { return "" }
        return "\(n(t.dataRowCount)) row\(t.dataRowCount == 1 ? "" : "s")"
    }

    var columnsText: String {
        guard let t = table else { return "" }
        return "\(n(t.columnCount)) column\(t.columnCount == 1 ? "" : "s")"
    }

    /// "1,203 rows × 9 columns"; for a table that does not hold the whole file, "First 580,123 rows × 9 columns".
    var countsText: String {
        guard let t = table else { return "" }
        if t.isEmpty { return "Empty" }
        return "\(t.isCut ? "First " : "")\(rowsText) × \(columnsText)"
    }

    var sizeText: String {
        guard let l = loaded else { return "" }
        let size = EditorPage.size(l.fileBytes)
        return l.table.isCut ? "\(EditorPage.size(l.table.byteCount)) of \(size)" : size
    }

    private static let number: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()
}
