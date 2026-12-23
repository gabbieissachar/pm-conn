// The drawing of the Editor's table view (README "CSV and TSV files in the Editor"): a grid of the cells of a CSV or TSV file, drawn by hand so that a file of tens of thousands of rows costs what the
// rows on screen cost (about forty rows of cells are drawn at a time; nothing else exists as a view).
//
// Four pieces share one container. The cells (`CSVGridCanvas`) are the document of a scroll view. The titles of the columns (`CSVGridHeader`) stay at the top and the row numbers (`CSVGridGutter`)
// stay at the left: neither is in the scroll view, each follows the scroll view's position, so they are always on screen whatever the table is scrolled to. The corner (`CSVGridCorner`) selects
// everything. Cells are read-only; a click selects (a cell, with shift a range, a drag a rectangle), the row numbers select rows and the titles select columns, Copy puts the selection on the
// pasteboard as tab-separated text, and a border between two titles is dragged to change a column's width (a double click fits it to its content).
import AppKit
import ConnCore

@MainActor
final class CSVGridView: NSView {
    static let rowHeight: CGFloat = 24
    static let headerHeight: CGFloat = 28
    static let cellPadding: CGFloat = 8
    static let minGutterWidth: CGFloat = 40
    /// How far from a column's right border a press still grabs it.
    static let grabDistance = 4.0

    let scroll = NSScrollView()
    let canvas = CSVGridCanvas()
    let header = CSVGridHeader()
    let gutter = CSVGridGutter()
    let corner = CSVGridCorner()

    private(set) weak var model: CSVViewModel?
    private(set) var shownVersion = -1
    private(set) var hasContent = false
    private(set) var gutterWidth = CSVGridView.minGutterWidth
    private var restored = false
    private var observer: NSObjectProtocol?
    /// What a drag that began on the cells, a row number or a title is extending.
    private enum Drag { case cells, rows(anchor: Int), columns(anchor: Int) }
    private var drag: Drag?

    var table: CSVTable? { model?.table }
    var columnLayout: CSVColumnLayout { model?.layout ?? CSVColumnLayout(widths: []) }
    var numeric: [Bool] { model?.numeric ?? [] }
    var selection: CSVSelection? { model?.selection }
    var dataRowCount: Int { table?.dataRowCount ?? 0 }
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        canvas.grid = self
        header.grid = self
        gutter.grid = self
        corner.grid = self
        scroll.documentView = canvas
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        scroll.contentView.postsBoundsChangedNotifications = true
        // Since macOS 14 a view draws outside its bounds unless it is told not to; these four fill their whole dirty rectangle, which a window capture hands them unclipped.
        for v in [self, canvas, header, gutter, corner] as [NSView] { v.clipsToBounds = true }
        addSubview(scroll)
        addSubview(gutter)
        addSubview(header)
        addSubview(corner)
        observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scrolled() }
        }
        setAccessibilityRole(.group)
        setAccessibilityLabel("Table")
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: model

    func attach(_ model: CSVViewModel) {
        self.model = model
        model.grid = self
        refresh()
        if model.wantsKeyboard { model.wantsKeyboard = false; canvas.takeKeyboardWhenAttached() }
    }

    /// The view is going away (its tab was switched or closed): the model stops pointing at it.
    func detach() {
        if model?.grid === self { model?.grid = nil }
        if let o = observer { NotificationCenter.default.removeObserver(o); observer = nil }
    }

    /// The model has something new: draw it.
    func refresh() {
        guard let m = model, shownVersion != m.version else { return }
        shownVersion = m.version
        hasContent = m.table != nil
        let digits = max(3, String(max(1, dataRowCount)).count)
        gutterWidth = max(Self.minGutterWidth, ceil(CSVText.digitsWidth(digits, font: CSVText.numberFont)) + 2 * Self.cellPadding + 1)
        needsLayout = true
        layoutSubtreeIfNeeded()
        updateCanvasSize()
        if !restored, hasContent {
            restored = true
            let o = m.scrollOffset
            setScroll(NSPoint(x: o.x, y: o.y))
        }
        canvas.needsDisplay = true
        header.needsDisplay = true
        gutter.needsDisplay = true
        corner.needsDisplay = true
        header.window?.invalidateCursorRects(for: header)
        if hasContent, let line = m.takePendingLine() { m.scroll(self, toLine: line) }
        updateAccessibility()
    }

    override func layout() {
        super.layout()
        let hh = Self.headerHeight, gw = gutterWidth
        corner.frame = NSRect(x: 0, y: 0, width: gw, height: hh)
        header.frame = NSRect(x: gw, y: 0, width: max(0, bounds.width - gw), height: hh)
        gutter.frame = NSRect(x: 0, y: hh, width: gw, height: max(0, bounds.height - hh))
        scroll.frame = NSRect(x: gw, y: hh, width: max(0, bounds.width - gw), height: max(0, bounds.height - hh))
        updateCanvasSize()
    }

    /// The cells' view is as big as the table, and at least as big as the room it is shown in (so its background fills the room).
    private func updateCanvasSize() {
        let room = scroll.contentSize
        let size = NSSize(width: max(columnLayout.totalWidth, room.width), height: max(CGFloat(dataRowCount) * Self.rowHeight, room.height))
        if canvas.frame.size != size { canvas.setFrameSize(size) }
    }

    /// A column was resized.
    func layoutDidChange() {
        updateCanvasSize()
        canvas.needsDisplay = true
        header.needsDisplay = true
        header.window?.invalidateCursorRects(for: header)
    }

    /// The selection changed.
    func selectionDidChange() {
        canvas.needsDisplay = true
        header.needsDisplay = true
        gutter.needsDisplay = true
        updateAccessibility()
    }

    // MARK: scrolling

    private func scrolled() {
        let o = scroll.contentView.bounds.origin
        header.scrollX = o.x
        gutter.scrollY = o.y
        // Only the view that is on screen records the place: one that is being taken apart is resized and would write a position it was squeezed to.
        if restored, model?.grid === self { model?.scrollOffset = o }
    }

    var scrollY: CGFloat { scroll.contentView.bounds.origin.y }
    var scrollX: CGFloat { scroll.contentView.bounds.origin.x }
    /// The first row (counting from the first below the header) that shows at the top.
    var topRow: Int { max(0, Int((scrollY / Self.rowHeight).rounded(.down))) }
    /// The rows that show, partly or whole.
    var visibleRows: Range<Int> {
        let n = dataRowCount
        guard n > 0 else { return 0..<0 }
        let first = max(0, Int((scrollY / Self.rowHeight).rounded(.down)))
        let last = min(n - 1, Int(((scrollY + scroll.contentSize.height) / Self.rowHeight).rounded(.up)) - 1)
        return first..<max(first, last + 1)
    }

    func setScroll(_ p: NSPoint) {
        let clip = scroll.contentView
        let maxX = max(0, canvas.frame.width - scroll.contentSize.width), maxY = max(0, canvas.frame.height - scroll.contentSize.height)
        clip.scroll(to: NSPoint(x: min(max(0, p.x), maxX), y: min(max(0, p.y), maxY)))
        scroll.reflectScrolledClipView(clip)
        scrolled()
    }

    /// Scrolls so that data row `row` is the first at the top (or as near as the end of the table allows).
    func scrollRowToTop(_ row: Int) { setScroll(NSPoint(x: scrollX, y: CGFloat(max(0, row)) * Self.rowHeight)) }

    func scrollCellToVisible(row: Int, column: Int) {
        let rect = cellRect(row: row, column: column)
        guard rect.width > 0 else { return }
        canvas.scrollToVisible(rect)
    }

    // MARK: cells

    /// A cell's rectangle in the cells' view.
    func cellRect(row: Int, column: Int) -> NSRect {
        let l = columnLayout
        guard column >= 0, column < l.count else { return .zero }
        return NSRect(x: l.offsets[column], y: CGFloat(row) * Self.rowHeight, width: l.widths[column], height: Self.rowHeight)
    }

    /// The cell at `point` of the cells' view; nil beyond the last row or column.
    func cell(at point: NSPoint) -> (row: Int, column: Int)? {
        guard point.y >= 0, let column = columnLayout.column(atX: Double(point.x)) else { return nil }
        let row = Int(point.y / Self.rowHeight)
        return row < dataRowCount ? (row, column) : nil
    }

    func isNumeric(_ column: Int) -> Bool { numeric.indices.contains(column) && numeric[column] }

    /// The whole text of a cell when the cell shows only part of it (it is cut, or holds a line break); nil when what is drawn is all of it.
    func tooltip(row: Int, column: Int) -> String? {
        guard let t = table, row >= 0, row < t.dataRowCount, column >= 0, column < t.columnCount else { return nil }
        return Self.fullText(t.field(row + 1, column), width: columnLayout.widths[column], font: CSVText.cellFont)
    }

    func titleTooltip(column: Int) -> String? {
        guard let t = table, column >= 0, column < t.columnCount else { return nil }
        return Self.fullText(t.field(0, column), width: columnLayout.widths[column], font: CSVText.titleFont)
    }

    private static func fullText(_ text: String, width: Double, font: NSFont) -> String? {
        guard !text.isEmpty else { return nil }
        let oneLine = CSVText.oneLine(text)
        let inner = CGFloat(width) - 2 * cellPadding
        if oneLine == text, CSVText.width(text, font: font) <= inner { return nil }
        return text.count > 1500 ? String(text.prefix(1500)) + "…" : text
    }

    // MARK: selecting

    func pointerDown(row: Int, column: Int, extending: Bool) {
        guard let m = model else { return }
        drag = .cells
        if extending, let s = m.selection { m.setSelection(s.extended(toRow: row, column: column)) } else { m.setSelection(.cell(row: row, column: column)) }
        scrollCellToVisible(row: row, column: column)
    }

    /// A drag over the cells: the selection extends to the cell under `point` (held inside the table, so a drag past an edge goes to the edge).
    func pointerDragged(to point: NSPoint) {
        guard let m = model, let t = table, t.dataRowCount > 0, t.columnCount > 0 else { return }
        let l = columnLayout
        let column = l.column(atX: min(max(Double(point.x), 0), l.totalWidth - 0.01)) ?? 0
        let row = min(max(Int((point.y / Self.rowHeight).rounded(.down)), 0), t.dataRowCount - 1)
        switch drag {
        case .cells: if let s = m.selection { m.setSelection(s.extended(toRow: row, column: column)) }
        case .rows(let anchor): m.setSelection(.rows(from: anchor, to: row, columns: t.columnCount))
        case .columns(let anchor): m.setSelection(.columns(from: anchor, to: column, rows: t.dataRowCount))
        case nil: break
        }
    }

    func pointerUp() { drag = nil }

    /// A press on a row number: the row (with shift, the rows from the selection's anchor to it).
    func selectRow(_ row: Int, extending: Bool) {
        guard let m = model, let t = table, row >= 0, row < t.dataRowCount, t.columnCount > 0 else { return }
        drag = .rows(anchor: row)
        if extending, let s = m.selection { m.setSelection(.rows(from: s.anchorRow, to: row, columns: t.columnCount)); drag = .rows(anchor: s.anchorRow) } else { m.setSelection(.rows(from: row, to: row, columns: t.columnCount)) }
    }

    /// A press on a title: the column's cells.
    func selectColumn(_ column: Int, extending: Bool) {
        guard let m = model, let t = table, column >= 0, column < t.columnCount, t.dataRowCount > 0 else { return }
        drag = .columns(anchor: column)
        if extending, let s = m.selection { m.setSelection(.columns(from: s.anchorColumn, to: column, rows: t.dataRowCount)); drag = .columns(anchor: s.anchorColumn) } else { m.setSelection(.columns(from: column, to: column, rows: t.dataRowCount)) }
    }

    /// A drag across the row numbers or titles continues what the press began.
    func dragOverGutter(y: CGFloat) { pointerDragged(to: NSPoint(x: 0, y: y + scrollY)) }
    func dragOverHeader(x: CGFloat) { pointerDragged(to: NSPoint(x: x + scrollX, y: 0)) }

    func moveSelection(rows dRow: Int, columns dColumn: Int, extending: Bool) {
        guard let m = model, let t = table, t.dataRowCount > 0, t.columnCount > 0 else { return }
        let start = m.selection ?? .cell(row: 0, column: 0)
        let next = start.moved(rows: dRow, columns: dColumn, extending: extending, rowCount: t.dataRowCount, columnCount: t.columnCount)
        m.setSelection(next)
        scrollCellToVisible(row: next.focusRow, column: next.focusColumn)
    }

    /// A move to the edge of the table or a page of rows.
    func moveSelection(toRow row: Int?, column: Int?, extending: Bool) {
        guard let m = model, let t = table, t.dataRowCount > 0, t.columnCount > 0 else { return }
        let start = m.selection ?? .cell(row: 0, column: 0)
        let r = row.map { min(max($0, 0), t.dataRowCount - 1) } ?? start.focusRow
        let c = column.map { min(max($0, 0), t.columnCount - 1) } ?? start.focusColumn
        let next = extending ? start.extended(toRow: r, column: c) : .cell(row: r, column: c)
        m.setSelection(next)
        scrollCellToVisible(row: r, column: c)
    }

    var pageRows: Int { max(1, Int(scroll.contentSize.height / Self.rowHeight) - 1) }

    // MARK: resizing

    func resize(column: Int, to width: Double) { model?.setWidth(width, column: column) }
    func fit(column: Int) { model?.fit(column: column) }

    // MARK: keyboard and accessibility

    func focusGrid() { window?.makeFirstResponder(canvas) }
    /// The keyboard goes to the cells as soon as the view is in its window (a file opened from the Editor's own side).
    func takeKeyboard() { model?.wantsKeyboard = false; canvas.takeKeyboardWhenAttached() }
    var hasKeyboard: Bool { window?.firstResponder === canvas }

    private func updateAccessibility() {
        guard let t = table else { setAccessibilityLabel("Table"); return }
        let label = "Table, \(t.dataRowCount) rows, \(t.columnCount) columns"
        setAccessibilityLabel(label)
        canvas.setAccessibilityLabel(label)
        if let s = selection {
            let r = s.focusRow, c = s.focusColumn
            let title = t.field(0, c)
            canvas.setAccessibilityValue("Row \(r + 1), \(title.isEmpty ? "column \(c + 1)" : title): \(t.field(r + 1, c))")
        } else {
            canvas.setAccessibilityValue(nil)
        }
    }
}

// MARK: - Look

enum CSVLook {
    private static func attributes(font: NSFont, color: NSColor, right: Bool) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        p.alignment = right ? .right : .left
        return [.font: font, .foregroundColor: color, .paragraphStyle: p]
    }
    static let cellLeft = attributes(font: CSVText.cellFont, color: .labelColor, right: false)
    static let cellRight = attributes(font: CSVText.cellFont, color: .labelColor, right: true)
    static let titleLeft = attributes(font: CSVText.titleFont, color: .labelColor, right: false)
    static let titleRight = attributes(font: CSVText.titleFont, color: .labelColor, right: true)
    static let number = attributes(font: CSVText.numberFont, color: .secondaryLabelColor, right: true)
    static let numberSelected = attributes(font: CSVText.numberFont, color: .labelColor, right: true)

    /// The fill of the titles and the row numbers: the text background with a little of the text colour over it, so it reads as a bar in light and dark.
    static func drawBar(_ rect: NSRect) {
        NSColor.textBackgroundColor.setFill(); rect.fill()
        NSColor.labelColor.withAlphaComponent(0.05).setFill(); rect.fill()
    }

    static func hairline(for view: NSView) -> CGFloat { 1 / (view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2) }

    /// The selection's fill: Conn's usual accent at 20% while the table has the keyboard, grey while it has not (the Explorer draws its selection the same way).
    static func selectionFill(emphasized: Bool) -> NSColor { emphasized ? NSColor.controlAccentColor.withAlphaComponent(0.20) : NSColor.labelColor.withAlphaComponent(0.10) }

    static func draw(_ text: String, in rect: NSRect, attributes: [NSAttributedString.Key: Any]) {
        var shown = CSVText.oneLine(text)
        // Nothing past the first screenful of a column's width is ever visible: a cell with thousands of characters is cut before it is laid out.
        let limit = Int(rect.width / 2) + 4
        if shown.utf8.count > limit * 4 { shown = String(shown.prefix(limit)) }
        if shown.contains(CSVText.lineBreakMark) {
            let m = NSMutableAttributedString(string: shown, attributes: attributes)
            let ns = shown as NSString
            var from = 0
            while from < ns.length {
                let r = ns.range(of: CSVText.lineBreakMark, options: [], range: NSRange(location: from, length: ns.length - from))
                if r.location == NSNotFound { break }
                m.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: r)
                from = r.location + r.length
            }
            m.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        } else {
            (shown as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes, context: nil)
        }
    }
}

// MARK: - The cells

final class CSVGridCanvas: NSView, NSViewToolTipOwner, NSUserInterfaceValidations {
    weak var grid: CSVGridView?
    private var keyObservers: [NSObjectProtocol] = []
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityRole(.table)
        setAccessibilityLabel("Table")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        removeAllToolTips()
        addToolTip(bounds, owner: self, userData: nil)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyObservers.forEach { NotificationCenter.default.removeObserver($0) }
        keyObservers = []
        guard let w = window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            keyObservers.append(NotificationCenter.default.addObserver(forName: name, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.keyStateChanged() }
            })
        }
    }

    private func keyStateChanged() { needsDisplay = true; grid?.gutter.needsDisplay = true; grid?.header.needsDisplay = true }
    override func becomeFirstResponder() -> Bool { keyStateChanged(); return true }
    override func resignFirstResponder() -> Bool { keyStateChanged(); return true }

    /// A check sets this to see the selection as it looks when the window has the keyboard (a scripted launch's windows are never key, so it would only ever show the grey one).
    static var emphasisOverride: Bool?
    var emphasized: Bool { Self.emphasisOverride ?? ((window?.isKeyWindow ?? false) && window?.firstResponder === self) }

    // MARK: drawing

    override func draw(_ rect: NSRect) {
        let dirtyRect = rect.intersection(bounds)
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
        drawCells(dirtyRect)
    }

    private func drawCells(_ dirtyRect: NSRect) {
        guard let g = grid, let t = g.table, t.dataRowCount > 0, t.columnCount > 0 else { return }
        let rowHeight = CSVGridView.rowHeight
        let lay = g.columnLayout
        let first = max(0, Int((dirtyRect.minY / rowHeight).rounded(.down)))
        let last = min(t.dataRowCount - 1, Int((dirtyRect.maxY / rowHeight).rounded(.up)) - 1)
        guard first <= last else { return }
        let columns = lay.columns(from: Double(dirtyRect.minX), to: Double(dirtyRect.maxX))
        let top = CGFloat(first) * rowHeight, bottom = CGFloat(last + 1) * rowHeight
        let hairline = CSVLook.hairline(for: self)

        // Every other row is tinted, as the system's lists are (the colours follow light and dark).
        let tints = NSColor.alternatingContentBackgroundColors
        if tints.count > 1 {
            tints[1].setFill()
            for r in first...last where r % 2 == 1 { NSRect(x: dirtyRect.minX, y: CGFloat(r) * rowHeight, width: dirtyRect.width, height: rowHeight).fill() }
        }

        // The selection, under the text.
        let emphasized = self.emphasized
        var selectionRect: NSRect?
        if let s = g.selection?.clamped(rows: t.dataRowCount, columns: t.columnCount) {
            let rows = s.rows, cols = s.columns
            let x = CGFloat(lay.offsets[cols.lowerBound]), right = CGFloat(lay.offsets[cols.upperBound + 1])
            let rect = NSRect(x: x, y: CGFloat(rows.lowerBound) * rowHeight, width: right - x, height: CGFloat(rows.count) * rowHeight)
            selectionRect = rect
            CSVLook.selectionFill(emphasized: emphasized).setFill()
            rect.intersection(dirtyRect).fill()
        }

        // Thin lines between the columns.
        NSColor.separatorColor.setFill()
        for c in columns { NSRect(x: CGFloat(lay.offsets[c + 1]) - hairline, y: top, width: hairline, height: bottom - top).fill() }

        // The text.
        let lineHeight = CSVText.lineHeight(CSVText.cellFont)
        let inset = CSVGridView.cellPadding
        for r in first...last {
            let y = CGFloat(r) * rowHeight + ((rowHeight - lineHeight) / 2).rounded(.down)
            for c in columns {
                let text = t.field(r + 1, c)
                guard !text.isEmpty else { continue }
                let x = CGFloat(lay.offsets[c]) + inset
                let rect = NSRect(x: x, y: y, width: CGFloat(lay.widths[c]) - 2 * inset - hairline, height: lineHeight)
                CSVLook.draw(text, in: rect, attributes: g.isNumeric(c) ? CSVLook.cellRight : CSVLook.cellLeft)
            }
        }

        // The edge of the selection.
        if let rect = selectionRect, emphasized {
            NSColor.controlAccentColor.setStroke()
            let path = NSBezierPath(rect: rect.insetBy(dx: hairline, dy: hairline))
            path.lineWidth = 2 * hairline
            path.stroke()
        }
    }

    // MARK: mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let g = grid, let hit = g.cell(at: convert(event.locationInWindow, from: nil)) else { return }
        g.pointerDown(row: hit.row, column: hit.column, extending: event.modifierFlags.contains(.shift))
    }

    override func mouseDragged(with event: NSEvent) {
        autoscroll(with: event)
        grid?.pointerDragged(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) { grid?.pointerUp() }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let g = grid, let m = g.model, let hit = g.cell(at: convert(event.locationInWindow, from: nil)) else { return nil }
        window?.makeFirstResponder(self)
        // A right click outside the selection selects what was clicked, as a list does.
        let inside = m.selection.map { $0.rows.contains(hit.row) && $0.columns.contains(hit.column) } ?? false
        if !inside { m.setSelection(.cell(row: hit.row, column: hit.column)) }
        let menu = NSMenu()
        let count = m.selection?.cellCount ?? 1
        menu.addItem(withTitle: count == 1 ? "Copy Cell" : "Copy \(count) Cells", action: #selector(copySelection(_:)), keyEquivalent: "").target = self
        let row = menu.addItem(withTitle: "Copy Row", action: #selector(copyClickedRow(_:)), keyEquivalent: "")
        row.target = self; row.tag = hit.row
        let column = menu.addItem(withTitle: "Copy Column", action: #selector(copyClickedColumn(_:)), keyEquivalent: "")
        column.target = self; column.tag = hit.column
        menu.addItem(.separator())
        menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "").target = self
        return menu
    }

    @objc private func copySelection(_ sender: Any?) { grid?.model?.copySelection() }

    @objc private func copyClickedRow(_ sender: NSMenuItem) {
        guard let m = grid?.model, let t = m.table else { return }
        m.copy(CSVClipboard.text(of: t, selection: .rows(from: sender.tag, to: sender.tag, columns: t.columnCount)), what: "row \(sender.tag + 1)")
    }

    @objc private func copyClickedColumn(_ sender: NSMenuItem) {
        guard let m = grid?.model, let t = m.table else { return }
        let name = t.field(0, sender.tag)
        m.copy(CSVClipboard.text(of: t, selection: .columns(from: sender.tag, to: sender.tag, rows: t.dataRowCount)), what: name.isEmpty ? "column \(sender.tag + 1)" : "the column “\(name)”")
    }

    // MARK: tooltips

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let g = grid, let hit = g.cell(at: point) else { return "" }
        return g.tooltip(row: hit.row, column: hit.column) ?? ""
    }

    // MARK: keys

    override func keyDown(with event: NSEvent) {
        guard let g = grid else { return }
        let mods = event.modifierFlags.intersection([.shift, .command, .option, .control])
        let extend = mods.contains(.shift), command = mods.contains(.command)
        switch event.keyCode {
        case 126: command ? g.moveSelection(toRow: 0, column: nil, extending: extend) : g.moveSelection(rows: -1, columns: 0, extending: extend)
        case 125: command ? g.moveSelection(toRow: g.dataRowCount - 1, column: nil, extending: extend) : g.moveSelection(rows: 1, columns: 0, extending: extend)
        case 123: command ? g.moveSelection(toRow: nil, column: 0, extending: extend) : g.moveSelection(rows: 0, columns: -1, extending: extend)
        case 124: command ? g.moveSelection(toRow: nil, column: (g.table?.columnCount ?? 1) - 1, extending: extend) : g.moveSelection(rows: 0, columns: 1, extending: extend)
        case 116: g.moveSelection(rows: -g.pageRows, columns: 0, extending: extend)
        case 121: g.moveSelection(rows: g.pageRows, columns: 0, extending: extend)
        case 115: g.moveSelection(toRow: command ? 0 : nil, column: 0, extending: extend)
        case 119: g.moveSelection(toRow: command ? g.dataRowCount - 1 : nil, column: (g.table?.columnCount ?? 1) - 1, extending: extend)
        case 53: g.model?.setSelection(nil)
        case 48: if mods.contains(.shift) { window?.selectPreviousKeyView(nil) } else { window?.selectNextKeyView(nil) }       // Tab leaves the table, as it leaves any other view
        default: break      // no other key does anything here (and a letter does not beep)
        }
    }

    // MARK: Edit menu

    @objc func copy(_ sender: Any?) { grid?.model?.copySelection() }
    override func selectAll(_ sender: Any?) { grid?.model?.selectAll() }

    @objc func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): return grid?.model?.selection != nil
        case #selector(selectAll(_:)): return (grid?.table?.dataRowCount ?? 0) > 0
        default: return item.action.map { responds(to: $0) } ?? false
        }
    }
}

// MARK: - The titles

final class CSVGridHeader: NSView, NSViewToolTipOwner {
    weak var grid: CSVGridView?
    var scrollX: CGFloat = 0 {
        didSet {
            guard scrollX != oldValue else { return }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    private var resizing: (column: Int, startX: CGFloat, startWidth: Double)?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        removeAllToolTips()
        addToolTip(bounds, owner: self, userData: nil)
    }

    override func draw(_ rect: NSRect) {
        let dirtyRect = rect.intersection(bounds)
        CSVLook.drawBar(dirtyRect)
        drawTitles(dirtyRect)
    }

    private func drawTitles(_ dirtyRect: NSRect) {
        guard let g = grid, let t = g.table else { return }
        let lay = g.columnLayout
        let hairline = CSVLook.hairline(for: self)
        let selected = g.selection?.columns
        let columns = lay.columns(from: Double(scrollX + dirtyRect.minX), to: Double(scrollX + dirtyRect.maxX))
        let lineHeight = CSVText.lineHeight(CSVText.titleFont)
        let inset = CSVGridView.cellPadding
        for c in columns {
            let x = CGFloat(lay.offsets[c]) - scrollX, w = CGFloat(lay.widths[c])
            if let s = selected, s.contains(c), g.selection != nil {
                CSVLook.selectionFill(emphasized: g.canvas.emphasized).setFill()
                NSRect(x: x, y: 0, width: w, height: bounds.height).fill()
            }
            let text = t.field(0, c)
            if !text.isEmpty {
                let rect = NSRect(x: x + inset, y: ((bounds.height - lineHeight) / 2).rounded(.down), width: w - 2 * inset - hairline, height: lineHeight)
                CSVLook.draw(text, in: rect, attributes: g.isNumeric(c) ? CSVLook.titleRight : CSVLook.titleLeft)
            }
            NSColor.separatorColor.setFill()
            NSRect(x: x + w - hairline, y: 0, width: hairline, height: bounds.height).fill()
        }
        NSColor.separatorColor.setFill()
        NSRect(x: dirtyRect.minX, y: bounds.height - hairline, width: dirtyRect.width, height: hairline).fill()
    }

    override func resetCursorRects() {
        guard let g = grid else { return }
        let lay = g.columnLayout
        let visible = lay.columns(from: Double(scrollX), to: Double(scrollX + bounds.width))
        for c in visible {
            let x = CGFloat(lay.offsets[c + 1]) - scrollX
            addCursorRect(NSRect(x: x - CGFloat(CSVGridView.grabDistance), y: 0, width: 2 * CGFloat(CSVGridView.grabDistance), height: bounds.height), cursor: .resizeLeftRight)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(grid?.canvas)
        guard let g = grid else { return }
        let x = convert(event.locationInWindow, from: nil).x
        let lay = g.columnLayout
        if let c = lay.borderColumn(nearX: Double(x + scrollX), tolerance: CSVGridView.grabDistance) {
            if event.clickCount >= 2 { g.fit(column: c); return }
            resizing = (c, x, lay.widths[c])
        } else if let c = lay.column(atX: Double(x + scrollX)) {
            g.selectColumn(c, extending: event.modifierFlags.contains(.shift))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        if let r = resizing { grid?.resize(column: r.column, to: r.startWidth + Double(x - r.startX)) } else { grid?.dragOverHeader(x: x) }
    }

    override func mouseUp(with event: NSEvent) {
        resizing = nil
        grid?.pointerUp()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let g = grid, let t = g.table else { return nil }
        let x = convert(event.locationInWindow, from: nil).x
        guard let c = g.columnLayout.column(atX: Double(x + scrollX)), c < t.columnCount else { return nil }
        let menu = NSMenu()
        let name = menu.addItem(withTitle: "Copy Column Name", action: #selector(copyName(_:)), keyEquivalent: "")
        name.target = self; name.tag = c; name.isEnabled = !t.field(0, c).isEmpty
        let values = menu.addItem(withTitle: "Copy Column", action: #selector(copyColumn(_:)), keyEquivalent: "")
        values.target = self; values.tag = c; values.isEnabled = t.dataRowCount > 0
        menu.addItem(.separator())
        let fit = menu.addItem(withTitle: "Fit Column to Its Content", action: #selector(fitColumn(_:)), keyEquivalent: "")
        fit.target = self; fit.tag = c
        return menu
    }

    @objc private func copyName(_ sender: NSMenuItem) {
        if let t = grid?.table { grid?.model?.copy(t.field(0, sender.tag), what: "the column name") }
    }

    @objc private func copyColumn(_ sender: NSMenuItem) {
        guard let m = grid?.model, let t = m.table else { return }
        m.copy(CSVClipboard.text(of: t, selection: .columns(from: sender.tag, to: sender.tag, rows: t.dataRowCount)), what: "the column")
    }

    @objc private func fitColumn(_ sender: NSMenuItem) { grid?.fit(column: sender.tag) }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let g = grid, let c = g.columnLayout.column(atX: Double(point.x + scrollX)) else { return "" }
        return g.titleTooltip(column: c) ?? ""
    }
}

// MARK: - The row numbers

final class CSVGridGutter: NSView {
    weak var grid: CSVGridView?
    var scrollY: CGFloat = 0 {
        didSet { if scrollY != oldValue { needsDisplay = true } }
    }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ rect: NSRect) {
        let dirtyRect = rect.intersection(bounds)
        CSVLook.drawBar(dirtyRect)
        drawNumbers(dirtyRect)
    }

    private func drawNumbers(_ dirtyRect: NSRect) {
        guard let g = grid, let t = g.table, t.dataRowCount > 0 else { return }
        let hairline = CSVLook.hairline(for: self)
        let rowHeight = CSVGridView.rowHeight
        let first = max(0, Int(((scrollY + dirtyRect.minY) / rowHeight).rounded(.down)))
        let last = min(t.dataRowCount - 1, Int(((scrollY + dirtyRect.maxY) / rowHeight).rounded(.up)) - 1)
        let selected = g.selection?.rows
        let lineHeight = CSVText.lineHeight(CSVText.numberFont)
        let inset = CSVGridView.cellPadding
        if first <= last {
            for r in first...last {
                let y = CGFloat(r) * rowHeight - scrollY
                let isSelected = selected?.contains(r) ?? false
                if isSelected {
                    CSVLook.selectionFill(emphasized: g.canvas.emphasized).setFill()
                    NSRect(x: 0, y: y, width: bounds.width, height: rowHeight).fill()
                }
                let rect = NSRect(x: inset, y: y + ((rowHeight - lineHeight) / 2).rounded(.down), width: bounds.width - 2 * inset - hairline, height: lineHeight)
                ("\(r + 1)" as NSString).draw(with: rect, options: [.usesLineFragmentOrigin], attributes: isSelected ? CSVLook.numberSelected : CSVLook.number, context: nil)
            }
        }
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.width - hairline, y: dirtyRect.minY, width: hairline, height: dirtyRect.height).fill()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(grid?.canvas)
        guard let g = grid else { return }
        let y = convert(event.locationInWindow, from: nil).y + scrollY
        g.selectRow(Int((y / CSVGridView.rowHeight).rounded(.down)), extending: event.modifierFlags.contains(.shift))
    }

    override func mouseDragged(with event: NSEvent) {
        grid?.dragOverGutter(y: convert(event.locationInWindow, from: nil).y)
    }

    override func mouseUp(with event: NSEvent) { grid?.pointerUp() }
}

// MARK: - The corner

final class CSVGridCorner: NSView {
    weak var grid: CSVGridView?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        CSVLook.drawBar(bounds)
        let hairline = CSVLook.hairline(for: self)
        let text = "#"
        let lineHeight = CSVText.lineHeight(CSVText.numberFont)
        let inset = CSVGridView.cellPadding
        (text as NSString).draw(with: NSRect(x: inset, y: ((bounds.height - lineHeight) / 2).rounded(.down), width: bounds.width - 2 * inset - hairline, height: lineHeight),
                                options: [.usesLineFragmentOrigin], attributes: CSVLook.number, context: nil)
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.width - hairline, y: 0, width: hairline, height: bounds.height).fill()
        NSRect(x: 0, y: bounds.height - hairline, width: bounds.width, height: hairline).fill()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(grid?.canvas)
        grid?.model?.selectAll()
    }
}
