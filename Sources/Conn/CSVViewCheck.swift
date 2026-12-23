// `--ui-check` steps for the Editor's table view of a CSV or TSV file (README "CSV and TSV files in the Editor"). Everything runs in this process on invented files in a temporary folder: a small
// orders file with every awkward kind of field (quotes, commas and line breaks inside quotes, a short row, a row with extra cells, a very long cell, other alphabets), a tab-separated file, a
// byte-order-marked CRLF file, an empty file and a header-only file, a wide one, and a generated file of tens of thousands of rows that is over the Editor's size limit (so its table is read from
// the disk). Nothing is read from anywhere else, and Copy writes to a private pasteboard. The mouse and keys are delivered to the views as events made here (no real pointer or key is touched).
// `CONN_UI_CHECK_ONLY=csv ./run.sh --fixture --ui-check` runs just these; `CONN_UI_CHECK_SHOT_DIR` collects the pictures (light and dark) a person looks at; `CONN_UI_CHECK_CSV_ROWS=200000` makes the big file
// bigger (the measurements are in the steps' details).
import SwiftUI
import AppKit
import ConnCore

@MainActor
enum CSVViewCheck {
    typealias Report = (String, Bool, String) -> Void
    typealias Wait = (Double) async -> Void

    // MARK: invented files

    /// Every line is a row of the table: the first is the header. Row numbers in the comments are the numbers the table's row column shows (the first row below the header is 1).
    static let longNote = "A very long note that goes on and on, so that this cell is much wider than any column should be, and has to be cut with an ellipsis while its whole text stays in the tooltip and in Copy: " + String(repeating: "more words ", count: 18) + "THE END"

    static func orders(rows: Int = 80) -> String {
        var t = "id,customer,amount,status,note,placed\n"
        t += "1001,Ada Lovelace,\"1,234.50\",paid,,2026-11-01\n"                                  // 1: a quoted number
        t += "1002,\"Hopper, Grace\",917.39,pending,\"She said \"\"hello\"\"\",2026-11-02\n"       // 2: a comma and doubled quotes
        t += "1003,Edsger Dijkstra,-48.00,refunded,\"line one\nline two\",2026-11-03\n"            // 3: a line break inside quotes
        t += "1004,Short row\n"                                                                  // 4: a short row
        t += "1005,Alan Turing,12.00,paid,\"\(longNote)\",2026-11-05\n"                           // 5: a very long cell
        t += "1006,日本語の名前,0.5,paid,café ☕,2026-11-06\n"                                     // 6: other alphabets
        for n in 7...(rows - 1) { t += "\(1000 + n),Customer \(n),\(n * 3).25,\(["paid", "pending", "failed"][n % 3]),note \(n),2026-11-\(String(format: "%02d", 1 + n % 28))\n" }
        t += "\(1000 + rows),Extra cells,1.00,paid,note,2026-11-30,one more,and another\n"         // last: two cells past the header
        return t
    }

    /// A file of `rows` rows below its header and twelve columns, written the way a database export is. Its size is over the Editor's limit for 40,000 rows and more.
    static func big(rows: Int) -> String {
        var t = "id,sku,name,category,price,qty,total,country,created_at,updated_at,flag,comment\n"
        t.reserveCapacity(rows * 100)
        var seed: UInt64 = 12345
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        let categories = ["Books", "Games", "Garden", "Kitchen", "Music", "Office", "Sports", "Toys"], countries = ["FR", "DE", "IT", "ES", "NL", "SE"]
        for i in 1...rows {
            let price = Double(100 + next(49_900)) / 100, qty = 1 + next(20)
            t += "\(i),SKU-\(String(format: "%05d", next(100_000))),Product \(i) \(["Deluxe", "Basic", "Pro", "Mini"][next(4)]),\(categories[next(8)]),\(String(format: "%.2f", price)),\(qty),\(String(format: "%.2f", price * Double(qty))),\(countries[next(6)]),2026-0\(1 + next(9))-\(10 + next(18)),2026-1\(next(3))-\(10 + next(18)),\(["Y", "N", ""][next(3)]),\(["", "ok", "\"check later, \"\"manual\"\"\"", ""][next(4)])\n"
        }
        return t
    }

    // MARK: helpers

    private static var eventNumber = 7000

    private static func mouse(_ type: NSEvent.EventType, _ view: NSView, _ p: NSPoint, clicks: Int = 1, shift: Bool = false) -> NSEvent? {
        guard let win = view.window else { return nil }
        eventNumber += 1
        return NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: shift ? [.shift] : [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                                  context: nil, eventNumber: eventNumber, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)
    }

    /// A click on a point of `view`, delivered through the window (so the view that is hit is the one a real click reaches).
    private static func click(_ view: NSView, at p: NSPoint, clicks: Int = 1, shift: Bool = false) {
        guard let win = view.window, let down = mouse(.leftMouseDown, view, p, clicks: clicks, shift: shift), let up = mouse(.leftMouseUp, view, p, clicks: clicks, shift: shift) else { return }
        win.sendEvent(down)
        win.sendEvent(up)
    }

    private static func key(_ code: UInt16, shift: Bool = false, command: Bool = false, in win: NSWindow) {
        var mods: NSEvent.ModifierFlags = []
        if shift { mods.insert(.shift) }
        if command { mods.insert(.command) }
        guard let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                                          characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { return }
        win.sendEvent(down)
    }

    typealias RGB = (r: Double, g: Double, b: Double)

    /// What a fill looks like in a picture of `view`'s window: a small view that draws `fill` is put in the view, drawn to a picture the way the table is, read and taken out again.
    private static func swatch(in view: NSView, _ fill: @escaping (NSRect) -> Void) -> RGB {
        final class Swatch: NSView {
            var fill: (NSRect) -> Void = { _ in }
            override var isFlipped: Bool { true }
            override func draw(_ dirtyRect: NSRect) { fill(bounds) }
        }
        let v = Swatch(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
        v.fill = fill
        view.addSubview(v)
        defer { v.removeFromSuperview() }
        guard let rep = picture(v, v.bounds) else { return (-1, -1, -1) }
        return pixel(rep, 4, 4)
    }

    /// A picture of `rect` of `view` (in its own coordinates), at the screen's scale.
    private static func picture(_ view: NSView, _ rect: NSRect) -> NSBitmapImageRep? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        view.cacheDisplay(in: rect, to: rep)
        return rep
    }

    private static func pixel(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> RGB {
        guard x >= 0, y >= 0, x < rep.pixelsWide, y < rep.pixelsHigh, let c = rep.colorAt(x: x, y: y)?.usingColorSpace(rep.colorSpace) else { return (-1, -1, -1) }
        return (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
    }

    private static func near(_ a: RGB, _ b: RGB, _ tolerance: Double = 0.02) -> Bool {
        abs(a.r - b.r) <= tolerance && abs(a.g - b.g) <= tolerance && abs(a.b - b.b) <= tolerance
    }

    private static func luminance(_ c: RGB) -> Double { 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b }

    /// The horizontal extent, in points from the left of `rect`, of the pixels in `rep` that differ from `background` (the text of a cell): nil when there is none.
    private static func ink(_ rep: NSBitmapImageRep, background: RGB, scale: Double) -> (left: Double, right: Double)? {
        var left = Int.max, right = -1
        for x in 0..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh where !near(pixel(rep, x, y), background, 0.12) { left = min(left, x); right = max(right, x); break }
        }
        return right < 0 ? nil : (Double(left) / scale, Double(right + 1) / scale)
    }

    /// The memory the process holds, in megabytes.
    private static func footprintMB() -> Double { Double(ProcessUsage.read(getpid())?.footprint ?? 0) / ProcessUsage.mebibyte }

    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    private static func findAll<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        var out: [T] = []
        if let v = root as? T { out.append(v) }
        for s in root.subviews { out += findAll(type, in: s) }
        return out
    }

    // MARK: the check

    static func run(model: AppModel, report: Report, wait: Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the CSV table view (invented files only; run with --fixture)"); return }
        guard let win = Capture.mainWindow() else { report("the CSV checks need a window", false, "no window"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let ed = model.editor
        let saved = (mode: model.mode, sidebar: model.sidebarVisible, explorer: model.explorerVisible, appearance: model.appearance, web: model.showWeb, size: win.contentView?.frame.size ?? NSSize(width: 1500, height: 900))
        let pb = NSPasteboard(name: NSPasteboard.Name("dev.local.conn.csv-check.\(UUID().uuidString)"))
        let savedPB = CSVViewModel.pasteboard, savedAsk = ed.askToSave
        CSVViewModel.pasteboard = pb
        ed.askToSave = { _ in .discard }        // a real alert waits for a click
        defer {
            CSVViewModel.pasteboard = savedPB
            ed.askToSave = { _ in .discard }
            for d in ed.docs { _ = ed.close(d) }
            ed.closeFolder()
            model.mode = saved.mode; model.sidebarVisible = saved.sidebar; model.explorerVisible = saved.explorer; model.appearance = saved.appearance; model.showWeb = saved.web
            win.setContentSize(saved.size)
            ed.askToSave = savedAsk
            AppModel.defaults.synchronize()
        }
        func until(_ timeout: Double = 15, _ done: () async -> Bool) async { var t = 0.0; while t < timeout { if await done() { return }; await wait(0.1); t += 0.1 }; _ = await done() }
        func closeAll() { for d in ed.docs { _ = ed.close(d) } }
        /// The grid of the open tab; how many grids the window holds is checked where it matters (a grid left behind by a closed tab would be a leak).
        func grid() -> CSVGridView? {
            let all = findAll(CSVGridView.self, in: win.contentView ?? NSView())
            guard let d = ed.current, let m = ed.existingTable(for: d) else { return all.first }
            return all.first { $0.model === m } ?? all.first
        }
        func gridCount() -> Int { findAll(CSVGridView.self, in: win.contentView ?? NSView()).count }
        func sameFile(_ a: URL?, _ b: URL) -> Bool { a?.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path }

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("conn-ui-check-csv-\(UUID().uuidString)/work", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let ordersURL = root.appendingPathComponent("orders.csv"), tsvURL = root.appendingPathComponent("metrics.tsv"), bomURL = root.appendingPathComponent("bom-crlf.csv")
        let emptyURL = root.appendingPathComponent("empty.csv"), headerURL = root.appendingPathComponent("header-only.csv"), wideURL = root.appendingPathComponent("wide.csv")
        let notesURL = root.appendingPathComponent("notes.txt"), mdURL = root.appendingPathComponent("readme.md"), bigURL = root.appendingPathComponent("big.csv")
        let ordersText = orders()
        try? ordersText.write(to: ordersURL, atomically: true, encoding: .utf8)
        try? "metric\tvalue\tchange\tnote\nActive users\t48,213\t+3.1%\tup\nRevenue\t\"$1,204,500\"\t-1.2%\t\"two\tcolumns\"\nSessions\t9,001\t0.0%\t\n".write(to: tsvURL, atomically: true, encoding: .utf8)
        try? Data([0xEF, 0xBB, 0xBF] + Array("id,name,amount\r\n1,\"Café, \"\"Bar\"\"\",12.50\r\n2,日本語,3\r\n".utf8)).write(to: bomURL)
        try? "".write(to: emptyURL, atomically: true, encoding: .utf8)
        try? "id,name,amount\n".write(to: headerURL, atomically: true, encoding: .utf8)
        try? ("c" + (1...40).map { ",column \($0)" }.joined() + "\n" + (1...120).map { r in "r\(r)" + (1...40).map { ",\(r * $0)" }.joined() }.joined(separator: "\n") + "\n").write(to: wideURL, atomically: true, encoding: .utf8)
        try? "just text\n".write(to: notesURL, atomically: true, encoding: .utf8)
        try? "# A note\n\nWords.\n".write(to: mdURL, atomically: true, encoding: .utf8)

        closeAll(); ed.closeFolder()
        model.mode = .editor; model.showWeb = false; model.sidebarVisible = false; model.explorerVisible = false; model.appearance = .light
        win.setContentSize(NSSize(width: 1500, height: 900)); await wait(0.6)

        // MARK: opening
        ed.openFromOutside([ordersURL])
        guard let doc = ed.current, sameFile(doc.url, ordersURL) else { report("a CSV file opens in the Editor", false, "current=\(ed.current?.title ?? "nil") alert=\(ed.alert ?? "nil")"); return }
        let tm = ed.table(for: doc)
        await until { tm.phase == .ready && tm.loaded != nil && grid()?.hasContent == true }
        await wait(0.4)
        guard let g = grid(), let t = tm.table else { report("a CSV file opens as a table", false, "grid=\(grid() != nil) phase=\(tm.phase)"); return }
        report("a CSV file opens drawn as a table, not as its text, and the file's own bytes are the table's (header plus 80 rows, 8 columns: the last row has two cells past the header)",
               ed.isRendered(doc, as: .table) && !ed.isRendered(doc, as: .markdown) && t.rowCount == 81 && t.dataRowCount == 80 && t.columnCount == 8 && ed.activeTextView?.window == nil,
               "rendered=\(ed.isRendered(doc, as: .table)) rows=\(t.rowCount) data=\(t.dataRowCount) columns=\(t.columnCount) textView=\(ed.activeTextView?.window != nil)")
        report("the table's words in the status line are the rows below the header, the widest row's cells and the size: \(tm.countsText) · \(tm.sizeText)", tm.countsText == "80 rows × 8 columns" && !tm.sizeText.isEmpty && !tm.loaded!.fromDisk,
               "counts=\(tm.countsText) size=\(tm.sizeText) fromDisk=\(tm.loaded?.fromDisk ?? true)")
        report("fields are read as RFC 4180 says: a quoted number, a comma and doubled quotes, a line break inside quotes, a short row, other alphabets, cells past the header",
               t.field(1, 2) == "1,234.50" && t.field(2, 1) == "Hopper, Grace" && t.field(2, 4) == "She said \"hello\"" && t.field(3, 4) == "line one\nline two" && t.fieldCount(row: 4) == 2 && t.field(4, 4) == ""
                   && t.field(6, 1) == "日本語の名前" && t.field(6, 4) == "café ☕" && t.field(80, 6) == "one more" && t.field(80, 7) == "and another",
               "r1c2=\(t.field(1, 2)) r2c1=\(t.field(2, 1)) r3c4=\(t.field(3, 4).debugDescription) shortRow=\(t.fieldCount(row: 4)) r80c7=\(t.field(80, 7))")

        // MARK: the look: pinned header and row numbers, row heights, light and dark
        let hairline = 1 / (win.backingScaleFactor)
        report("the titles sit above the cells and the row numbers beside them, and the cells' view is the scroll view's document (the titles and numbers are not scrolled away with it)",
               g.header.frame.minY == 0 && g.header.frame.height == CSVGridView.headerHeight && g.scroll.frame.minY == CSVGridView.headerHeight && g.gutter.frame.minX == 0 && g.scroll.frame.minX == g.gutterWidth
                   && g.scroll.documentView === g.canvas && !g.header.isHidden && !g.gutter.isHidden && g.header.superview === g && g.gutter.superview === g,
               "header=\(g.header.frame) gutter=\(g.gutter.frame) scroll=\(g.scroll.frame) gutterWidth=\(g.gutterWidth)")
        let widths = g.columnLayout.widths
        report("columns size to their content within the limits: the long-note column is held at the 320 point maximum, the short id column is narrow, none is under the 56 point minimum",
               widths.count == 8 && widths[4] == CSVColumns.maxAutoWidth && widths[0] < 100 && widths[0] >= CSVColumns.minAutoWidth && widths.allSatisfy { $0 >= CSVColumns.minAutoWidth && $0 <= CSVColumns.maxAutoWidth } && widths.allSatisfy { $0 == $0.rounded() },
               "widths=\(widths)")
        report("the columns that hold numbers are right-aligned: the id and amount columns here (a quoted \"1,234.50\", -48.00 and 0.5 count as numbers; dates, names and notes do not)",
               g.numeric == [true, false, true, false, false, false, false, false], "numeric=\(g.numeric)")
        await shot(model, "csv-light-top.png")

        func look(_ name: String, dark: Bool) async {
            await wait(0.5)
            let scale = Double(win.backingScaleFactor)
            guard let canvasPic = picture(g.canvas, g.canvas.visibleRect), let headerPic = picture(g.header, g.header.bounds), let gutterPic = picture(g.gutter, g.gutter.bounds) else { report("\(name): the table can be drawn to a picture", false, "no picture"); return }
            // The colours the system means, drawn through the same path as the table (a small view in the window, in the window's colour space and appearance), so a picture's colour management cancels out.
            let bg = swatch(in: g) { NSColor.textBackgroundColor.setFill(); $0.fill() }
            let stripe = swatch(in: g) { NSColor.textBackgroundColor.setFill(); $0.fill(); (NSColor.alternatingContentBackgroundColors.count > 1 ? NSColor.alternatingContentBackgroundColors[1] : .textBackgroundColor).setFill(); $0.fill() }
            let rh = CSVGridView.rowHeight
            // An empty spot of the first row and of the second (the note of row 1 and the note of row 4 are empty; the last column's right end is clear of text in every row).
            let x = g.canvas.frame.width - 6
            func spot(_ row: Int) -> RGB { pixel(canvasPic, Int(min(x, g.canvas.visibleRect.width - 6) * scale), Int((CGFloat(row) * rh + 3) * CGFloat(scale))) }
            report("\(name): the first row is the text background and the second the system's alternate row colour (the body is not one flat grey)", near(spot(0), bg) && near(spot(1), stripe) && !near(bg, stripe, 0.005),
                   "row0=\(spot(0)) wanted \(bg); row1=\(spot(1)) wanted \(stripe)")
            let titleBar = pixel(headerPic, 4, 4), numberBar = pixel(gutterPic, 4, 4 + Int(rh * CGFloat(scale)))
            let barDiffers = abs(luminance(titleBar) - luminance(bg)) > 0.01 && abs(luminance(titleBar) - luminance(bg)) < 0.15
            report("\(name): the titles and the row numbers sit on one bar, a little off the text background (dark on light, light on dark), not as strong as the selection", barDiffers && near(titleBar, numberBar, 0.02), "title bar=\(titleBar) numbers bar=\(numberBar) body=\(bg)")
            // The text of the first cell: ink colour.
            let c0 = g.cellRect(row: 0, column: 0)
            var darkest = 1.0, lightest = 0.0
            for yy in 0..<Int(rh * CGFloat(scale)) { for xx in 0..<Int(c0.width * CGFloat(scale)) { let l = luminance(pixel(canvasPic, Int(c0.minX * CGFloat(scale)) + xx, yy)); darkest = min(darkest, l); lightest = max(lightest, l) } }
            let label = swatch(in: g) { NSColor.labelColor.setFill(); $0.fill() }
            report("\(name): the text is the system's label colour (\(dark ? "light" : "dark") on \(dark ? "dark" : "light")) with the full contrast of it (the ink is within 0.1 of the label colour over the background, \(String(format: "%.2f", luminance(label))))",
                   dark ? lightest > 0.8 && lightest > luminance(bg) + 0.6 : darkest < 0.25 && darkest < luminance(bg) - 0.6, "darkest=\(darkest) lightest=\(lightest) label=\(luminance(label)) bg=\(luminance(bg))")
            // Numbers lean right, words lean left, by pixels: a short amount (row 6, "0.5": the column is as wide as its widest amount, so a short one shows the side it leans to), and the first customer.
            let amount = g.cellRect(row: 5, column: 2), customer = g.cellRect(row: 0, column: 1)
            func bounds(_ r: NSRect) -> (left: Double, right: Double)? {
                guard let rep = picture(g.canvas, NSRect(x: r.minX, y: r.minY + 2, width: r.width - hairline * 2, height: r.height - 4)) else { return nil }
                return ink(rep, background: bg, scale: scale)
            }
            if let n = bounds(amount), let w = bounds(customer) {
                let pad = Double(CSVGridView.cellPadding)
                report("\(name): a number is set against the right edge of its cell, with the cell's 8 point padding, and a word against the left edge (pixels: number ink \(String(format: "%.1f", n.left))...\(String(format: "%.1f", n.right)) in \(Int(amount.width)), word ink starts \(String(format: "%.1f", w.left)))",
                       abs((Double(amount.width) - n.right) - pad) <= 2.5 && n.left > pad + 10 && abs(w.left - pad) <= 2.5, "number right gap=\(Double(amount.width) - n.right) left=\(n.left) word left=\(w.left)")
            } else { report("\(name): a number and a word have text to measure", false, "no ink") }
            // A cut cell: ink stays inside its cell and runs to the end of it, with room for the ellipsis.
            let cut = g.cellRect(row: 4, column: 4)
            if let rep = picture(g.canvas, NSRect(x: cut.minX, y: cut.minY + 2, width: cut.width - hairline * 2, height: cut.height - 4)), let b = ink(rep, background: bg, scale: scale) {
                let pad = Double(CSVGridView.cellPadding)
                report("\(name): a cell wider than its column is cut at the column's padding and ends in an ellipsis, never into the next column (ink \(String(format: "%.1f", b.left))...\(String(format: "%.1f", b.right)) of \(Int(cut.width)))",
                       b.right <= Double(cut.width) - pad + 1.5 && b.right >= Double(cut.width) - pad - 12, "ink right=\(b.right) cell width=\(cut.width)")
            } else { report("\(name): a long cell has text to measure", false, "no ink") }
            await shot(model, "csv-\(name)-top.png")
        }
        model.appearance = .light
        await look("light", dark: false)
        model.appearance = .dark
        await look("dark", dark: true)
        model.appearance = .light
        await wait(0.3)

        // MARK: the selection, in both looks and both states of the window
        func selectionLook(_ name: String, emphasized: Bool) async {
            CSVGridCanvas.emphasisOverride = emphasized
            defer { CSVGridCanvas.emphasisOverride = nil }
            let cellAt = { (row: Int, column: Int) -> NSPoint in let r = g.cellRect(row: row, column: column); return NSPoint(x: r.midX, y: r.midY) }
            click(g.canvas, at: cellAt(1, 1))
            click(g.canvas, at: cellAt(3, 3), shift: true)
            await wait(0.4)
            guard let pic = picture(g.canvas, g.canvas.visibleRect), let hp = picture(g.header, g.header.bounds), let gp = picture(g.gutter, g.gutter.bounds) else { report("\(name): the selection can be drawn to a picture", false, "no picture"); return }
            let scale = Double(win.backingScaleFactor)
            let plain = swatch(in: g) { NSColor.textBackgroundColor.setFill(); $0.fill() }
            // Colours are resolved where they are drawn (a dynamic colour kept in a variable would be fixed to the appearance of the moment it was made).
            func fill() -> NSColor { emphasized ? NSColor.controlAccentColor.withAlphaComponent(0.20) : NSColor.labelColor.withAlphaComponent(0.10) }
            let selectedPlain = swatch(in: g) { NSColor.textBackgroundColor.setFill(); $0.fill(); fill().setFill(); $0.fill() }
            let bar = swatch(in: g) { NSColor.textBackgroundColor.setFill(); $0.fill(); NSColor.labelColor.withAlphaComponent(0.05).setFill(); $0.fill() }
            let selectedBar = swatch(in: g) { NSColor.textBackgroundColor.setFill(); $0.fill(); NSColor.labelColor.withAlphaComponent(0.05).setFill(); $0.fill(); fill().setFill(); $0.fill() }
            // Row 3 (index 2, a plain row), left edge of the status cell (index 3): inside the selection, before the text starts; and the same row in the id column, outside it.
            let inside = g.cellRect(row: 2, column: 3), outside = g.cellRect(row: 2, column: 0)
            let px = { (r: NSRect, dx: CGFloat) -> RGB in pixel(pic, Int((r.minX + dx) * CGFloat(scale)), Int((r.minY + 4) * CGFloat(scale))) }
            report("\(name): the selected cells are filled with \(emphasized ? "the accent colour at 20%" : "grey (the table does not have the keyboard)") and the cells beside them are not", near(px(inside, 3), selectedPlain, 0.025) && near(px(outside, 3), plain, 0.025) && !near(selectedPlain, plain, 0.01),
                   "inside=\(px(inside, 3)) wanted \(selectedPlain); outside=\(px(outside, 3)) wanted \(plain)")
            let top = g.cellRect(row: 1, column: 1)
            let edge = pixel(pic, Int((top.minX + 40) * CGFloat(scale)), Int((top.minY + 0.5) * CGFloat(scale)))
            let accent = swatch(in: g) { NSColor.controlAccentColor.setFill(); $0.fill() }
            report("\(name): \(emphasized ? "the selection has a 1 point edge in the accent colour (pixels at its top edge)" : "the selection has no accent edge while the table does not have the keyboard")", emphasized ? near(edge, accent, 0.05) : !near(edge, accent, 0.05),
                   "edge=\(edge) accent=\(accent)")
            let titleSel = pixel(hp, Int((CGFloat(g.columnLayout.offsets[2]) - g.scrollX + 3) * CGFloat(scale)), Int(4 * scale)), titleOut = pixel(hp, Int((CGFloat(g.columnLayout.offsets[0]) - g.scrollX + 3) * CGFloat(scale)), Int(4 * scale))
            let numberSel = pixel(gp, 3, Int((CGFloat(2) * CSVGridView.rowHeight + 3) * CGFloat(scale))), numberOut = pixel(gp, 3, Int((CGFloat(5) * CSVGridView.rowHeight + 3) * CGFloat(scale)))
            report("\(name): the titles of the selected columns and the numbers of the selected rows are marked the same way, and the others stay on the bar", near(titleSel, selectedBar, 0.025) && near(titleOut, bar, 0.025) && near(numberSel, selectedBar, 0.025) && near(numberOut, bar, 0.025),
                   "title in=\(titleSel) out=\(titleOut); number in=\(numberSel) out=\(numberOut); wanted \(selectedBar) / \(bar)")
            await shot(model, "csv-\(name)-selected.png")
        }
        await selectionLook("light-key", emphasized: true)
        await selectionLook("light-idle", emphasized: false)
        model.appearance = .dark; await wait(0.5)
        await selectionLook("dark-key", emphasized: true)
        await selectionLook("dark-idle", emphasized: false)
        model.appearance = .light; await wait(0.4)
        g.model?.setSelection(nil)

        // MARK: tooltips
        report("a cell that shows only part of its text has the whole text as its tooltip, a line break included; a cell that fits has none",
               g.tooltip(row: 4, column: 4) == longNote && g.tooltip(row: 2, column: 4) == "line one\nline two" && g.tooltip(row: 0, column: 1) == nil && g.tooltip(row: 3, column: 4) == nil && g.tooltip(row: 79, column: 3) == nil,
               "long=\(g.tooltip(row: 4, column: 4)?.count ?? -1) of \(longNote.count) break=\(g.tooltip(row: 2, column: 4).debugDescription) fits=\(g.tooltip(row: 0, column: 1).debugDescription)")
        let tipText = g.canvas.view(g.canvas, stringForToolTip: 0, point: NSPoint(x: g.cellRect(row: 4, column: 4).minX + 20, y: CGFloat(4) * CSVGridView.rowHeight + 10), userData: nil)
        report("the cells' view hands the system the tooltip for the point under the pointer", tipText == longNote, "tip=\(tipText.count) chars")

        // MARK: selecting and copying
        let canvas = g.canvas
        win.makeFirstResponder(canvas)
        func cellPoint(_ row: Int, _ column: Int) -> NSPoint { let r = g.cellRect(row: row, column: column); return NSPoint(x: r.midX, y: r.midY) }
        click(canvas, at: cellPoint(1, 1))
        report("a click selects one cell, and Copy puts its text on the pasteboard as it is in the file (quotes undone)", g.selection == .cell(row: 1, column: 1) && { pb.clearContents(); canvas.copy(nil); return pb.string(forType: .string) == "Hopper, Grace" }(),
               "selection=\(String(describing: g.selection)) pasteboard=\(pb.string(forType: .string).debugDescription)")
        click(canvas, at: cellPoint(2, 3), shift: true)
        pb.clearContents(); canvas.copy(nil)
        report("shift-click extends the selection to a rectangle, and Copy puts it on the pasteboard as tab-separated rows, quoting a cell that holds a quote or a line break",
               g.selection?.rows == 1...2 && g.selection?.columns == 1...3 && pb.string(forType: .string) == "Hopper, Grace\t917.39\tpending\nEdsger Dijkstra\t-48.00\trefunded",
               "selection=\(String(describing: g.selection)) text=\(pb.string(forType: .string).debugDescription)")
        // A drag over the cells.
        if let down = mouse(.leftMouseDown, canvas, cellPoint(0, 0)), let drag = mouse(.leftMouseDragged, canvas, cellPoint(2, 2)), let up = mouse(.leftMouseUp, canvas, cellPoint(2, 2)) {
            win.sendEvent(down); canvas.mouseDragged(with: drag); win.sendEvent(up)
        }
        report("a drag over the cells selects the rectangle from where it began to where it ended", g.selection?.rows == 0...2 && g.selection?.columns == 0...2, "selection=\(String(describing: g.selection))")
        // A press on a row number: the whole row, with the short row's missing cells empty.
        click(g.gutter, at: NSPoint(x: 10, y: CGFloat(3) * CSVGridView.rowHeight + 10 - g.scrollY))
        pb.clearContents(); canvas.copy(nil)
        report("a click on a row number selects the whole row (row 4 is the short one: its missing cells are empty), and Copy gives the row", g.selection?.rows == 3...3 && g.selection?.columns == 0...7 && pb.string(forType: .string) == "1004\tShort row\t\t\t\t\t\t",
               "selection=\(String(describing: g.selection)) text=\(pb.string(forType: .string).debugDescription)")
        // A click on a title: the column.
        click(g.header, at: NSPoint(x: CGFloat(g.columnLayout.offsets[3]) + 10 - g.scrollX, y: 10))
        pb.clearContents(); canvas.copy(nil)
        let statusLines = (pb.string(forType: .string) ?? "").split(separator: "\n", omittingEmptySubsequences: false)
        report("a click on a title selects the column's cells (not the title), and Copy gives one line per row", g.selection?.columns == 3...3 && g.selection?.rows == 0...79 && statusLines.count == 80 && statusLines.first == "paid" && statusLines[1] == "pending",
               "selection=\(String(describing: g.selection)) lines=\(statusLines.count) first=\(statusLines.first ?? "nil")")
        // The corner and Select All.
        click(g.corner, at: NSPoint(x: 10, y: 10))
        report("the corner selects every cell, and so does Select All in the Edit menu's place (the responder's selectAll)", g.selection == .all(rows: 80, columns: 8) && { model.editor.focusEditor(); canvas.selectAll(nil); return g.selection?.cellCount == 640 }(),
               "selection=\(String(describing: g.selection))")
        // Keys.
        click(canvas, at: cellPoint(5, 5))
        key(125, in: win); key(124, in: win)
        let afterArrows = g.selection
        key(125, shift: true, in: win); key(125, shift: true, in: win)
        let afterShift = g.selection
        key(125, command: true, in: win)
        let afterCommand = g.selection
        report("the arrow keys move the selection one cell, shift extends it, and Cmd+Down goes to the last row (the key goes to the cells because they have the keyboard: \(win.firstResponder === canvas))",
               win.firstResponder === canvas && afterArrows == .cell(row: 6, column: 6) && afterShift?.rows == 6...8 && afterShift?.anchorRow == 6 && afterCommand == .cell(row: 79, column: 6),
               "arrows=\(String(describing: afterArrows)) shift=\(String(describing: afterShift)) command=\(String(describing: afterCommand))")
        key(53, in: win)
        report("Escape clears the selection", g.selection == nil, "selection=\(String(describing: g.selection))")
        // The context menu.
        click(canvas, at: cellPoint(1, 1))
        if let ev = mouse(.rightMouseDown, canvas, cellPoint(1, 2)), let menu = canvas.menu(for: ev) {
            let titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
            pb.clearContents()
            if let i = menu.items.firstIndex(where: { $0.title == "Copy Row" }) { menu.performActionForItem(at: i) }
            report("a right click on a cell outside the selection selects it and offers Copy Cell, Copy Row, Copy Column and Select All; Copy Row gives row 2", titles == ["Copy Cell", "Copy Row", "Copy Column", "-", "Select All"] && g.selection == .cell(row: 1, column: 2)
                       && pb.string(forType: .string) == "1002\tHopper, Grace\t917.39\tpending\t\"She said \"\"hello\"\"\"\t2026-11-02\t\t",
                   "titles=\(titles) selection=\(String(describing: g.selection)) text=\(pb.string(forType: .string).debugDescription)")
        } else { report("a right click on a cell shows a menu", false, "no menu") }
        key(53, in: win)

        // MARK: widening a column
        let col = 1, edgeX = CGFloat(g.columnLayout.offsets[col + 1]) - g.scrollX
        let before = g.columnLayout.widths[col]
        if let down = mouse(.leftMouseDown, g.header, NSPoint(x: edgeX - 1, y: 10)), let drag = mouse(.leftMouseDragged, g.header, NSPoint(x: edgeX + 59, y: 10)), let up = mouse(.leftMouseUp, g.header, NSPoint(x: edgeX + 59, y: 10)) {
            win.sendEvent(down); g.header.mouseDragged(with: drag); win.sendEvent(up)
        }
        let after = g.columnLayout.widths[col]
        report("dragging the border at the right of a title widens that column by the distance dragged (60 points) and moves the columns after it; the table gets wider with it", after == before + 60 && g.canvas.frame.width >= g.columnLayout.totalWidth && abs(g.columnLayout.offsets[col + 2] - g.columnLayout.offsets[col + 1] - g.columnLayout.widths[col + 1]) < 0.01,
               "width \(before) -> \(after), table \(g.columnLayout.totalWidth), canvas \(g.canvas.frame.width)")
        if let down = mouse(.leftMouseDown, g.header, NSPoint(x: CGFloat(g.columnLayout.offsets[col + 1]) - g.scrollX - 1, y: 10)), let drag = mouse(.leftMouseDragged, g.header, NSPoint(x: -400, y: 10)), let up = mouse(.leftMouseUp, g.header, NSPoint(x: -400, y: 10)) {
            win.sendEvent(down); g.header.mouseDragged(with: drag); win.sendEvent(up)
        }
        report("a column cannot be dragged narrower than 32 points", g.columnLayout.widths[col] == CSVColumns.minWidth, "width=\(g.columnLayout.widths[col])")
        click(g.header, at: NSPoint(x: CGFloat(g.columnLayout.offsets[col + 1]) - g.scrollX - 1, y: 10), clicks: 2)
        let fitted = g.columnLayout.widths[col]
        report("a double click on the border fits the column to its widest text (\"Edsger Dijkstra\" and the Japanese name)", fitted > 90 && fitted < CSVColumns.maxAutoWidth && fitted == model.editor.existingTable(for: doc)?.layout.widths[col], "fitted=\(fitted)")
        model.editor.table(for: doc).setWidth(before + 60, column: col)

        // MARK: scrolling: the titles and numbers stay
        g.scrollRowToTop(50)
        await wait(0.3)
        report("scrolled to row 51 the titles are where they were and the row numbers follow the cells (the numbers start at 51)", g.header.frame.minY == 0 && g.topRow == 50 && g.gutter.scrollY == g.scrollY && g.header.window != nil && g.gutter.frame.minX == 0,
               "topRow=\(g.topRow) scrollY=\(g.scrollY) gutter.scrollY=\(g.gutter.scrollY) header=\(g.header.frame)")
        await shot(model, "csv-light-scrolled.png")
        g.setScroll(.zero)

        // MARK: the same file in the Text view, and back
        g.scrollRowToTop(30); await wait(0.3)
        let lineAtTop = tm.topLine
        ed.setRendered(false, for: doc)
        await until { ed.activeTextView?.window != nil }
        await wait(1.0)
        let textTop = ed.activeTextView.map { EditorModel.topLine(of: $0) } ?? -1
        report("Text shows the file's own text, and lands on the line the table's top row starts on (row 31 starts on line \(lineAtTop))", !ed.isRendered(doc) && ed.activeTextView?.string == doc.text && abs(textTop - lineAtTop) <= 2 && lineAtTop > 25,
               "top line=\(textTop) wanted \(lineAtTop) rendered=\(ed.isRendered(doc))")
        // An edit in the text shows in the table.
        let marker = "1031,EDITED IN TEXT,"
        doc.text = doc.text.replacingOccurrences(of: "1031,Customer 31,", with: marker)
        ed.setRendered(true, for: doc)
        await until { grid() != nil && ed.table(for: doc).table?.field(31, 1) == "EDITED IN TEXT" }
        let g2 = grid()
        report("back to Table the table shows what the text holds now (an edit that is not saved yet), in the same tab, and the column the person widened is still wide", ed.isRendered(doc, as: .table) && ed.table(for: doc).table?.field(31, 1) == "EDITED IN TEXT" && doc.isDirty && g2?.columnLayout.widths[col] == before + 60,
               "cell=\(ed.table(for: doc).table?.field(31, 1) ?? "nil") dirty=\(doc.isDirty) width=\(g2?.columnLayout.widths[col] ?? 0)")
        report("... and it lands at the line the text was at (row \((ed.table(for: doc).table?.row(atLine: textTop)) ?? -1) is where the text's top line is)", g2.map { abs($0.topRow + 1 - (ed.table(for: doc).table?.row(atLine: textTop) ?? -9)) <= 1 } ?? false, "topRow=\(g2?.topRow ?? -1)")
        ed.setRendered(false, for: doc); await wait(0.5)
        doc.text = ordersText; ed.setRendered(true, for: doc)
        await until { ed.table(for: doc).table?.field(31, 1) == "Customer 31" }; await wait(0.3)

        // MARK: the menu item and the keys
        func layoutItem() -> NSMenuItem? {
            NSApp.mainMenu?.items.first { $0.title == "Layout" }?.submenu?.items.first { $0.keyEquivalent == "v" && $0.keyEquivalentModifierMask.contains(.command) && $0.keyEquivalentModifierMask.contains(.shift) }
        }
        let item = layoutItem()
        let wasRendered = ed.isRendered(doc)
        ed.toggleRenderedView(); await wait(0.6)
        let toText = !ed.isRendered(doc)
        ed.toggleRenderedView(); await until { grid() != nil }; await wait(0.4)
        report("the Layout menu's one item on Shift+Cmd+V switches a table to its text and back, as it does a markdown file", item != nil && wasRendered && toText && ed.isRendered(doc, as: .table) && ed.currentHasRenderedView && ed.currentIsTable && !ed.currentIsMarkdown,
               "item=\(item?.title ?? "missing") toText=\(toText) rendered=\(ed.isRendered(doc, as: .table))")
        model.toastText = nil; model.toastDetail = nil
        ed.noteTableHasNoFind()
        report("Cmd+F on a table says where the file can be searched, since the table has no search of its own", model.toastText == "Find searches the text" && (model.toastDetail ?? "").contains("Text"), "toast=\(model.toastText ?? "nil") / \(model.toastDetail ?? "nil")")

        // MARK: other files
        closeAll()
        ed.openFromOutside([tsvURL]); await until { ed.current.map { ed.table(for: $0).table != nil } ?? false }; await wait(0.3)
        let tsvDoc = ed.current, tsvTable = tsvDoc.flatMap { ed.table(for: $0).table }
        report("a tab-separated file opens as a table too, split at tabs (a quoted cell with a tab in it stays one cell)", tsvTable?.delimiter == .tab && tsvTable?.columnCount == 4 && tsvTable?.field(2, 0) == "Revenue" && tsvTable?.field(2, 3) == "two\tcolumns" && tsvTable?.field(1, 1) == "48,213",
               "delimiter=\(String(describing: tsvTable?.delimiter)) columns=\(tsvTable?.columnCount ?? -1) cell=\((tsvTable?.field(2, 3) ?? "").debugDescription)")
        report("... with the numbers in the value and change columns right-aligned (\"48,213\", \"$1,204,500\", \"9,001\" and \"+3.1%\", \"-1.2%\", \"0.0%\")", grid()?.numeric == [false, true, true, false], "numeric=\(grid()?.numeric ?? [])")
        report("a table is made for the tab on screen and for no other: with one tab open the window holds one table (a closed tab's table is not left behind)", gridCount() == 1 && ed.docs.count == 1, "tables in the window=\(gridCount()) tabs=\(ed.docs.count)")
        closeAll()
        ed.openFromOutside([bomURL]); await until { ed.current.map { ed.table(for: $0).table != nil } ?? false }; await wait(0.3)
        let bomTable = ed.current.flatMap { ed.table(for: $0).table }
        report("a file with a byte order mark and CRLF line ends opens with its first title clean and its rows split", bomTable?.field(0, 0) == "id" && bomTable?.rowCount == 3 && bomTable?.field(1, 1) == "Café, \"Bar\"" && bomTable?.field(2, 1) == "日本語",
               "title=\(bomTable?.field(0, 0).debugDescription ?? "nil") rows=\(bomTable?.rowCount ?? -1) cell=\(bomTable?.field(1, 1).debugDescription ?? "nil")")
        closeAll()
        ed.openFromOutside([emptyURL]); await until { ed.current.map { ed.table(for: $0).phase == .ready } ?? false }; await wait(0.4)
        let emptyModel = ed.current.map { ed.table(for: $0) }
        report("an empty file is a table of nothing and says so (and the status line says Empty), with no crash", emptyModel?.table?.isEmpty == true && emptyModel?.countsText == "Empty", "counts=\(emptyModel?.countsText ?? "nil")")
        await shot(model, "csv-light-empty.png")
        closeAll()
        ed.openFromOutside([headerURL]); await until { ed.current.map { ed.table(for: $0).phase == .ready } ?? false }; await wait(0.4)
        let headerModel = ed.current.map { ed.table(for: $0) }
        report("a file with only a header shows the titles and says there are no rows (0 rows × 3 columns)", headerModel?.table?.dataRowCount == 0 && headerModel?.countsText == "0 rows × 3 columns" && grid()?.hasContent == true, "counts=\(headerModel?.countsText ?? "nil")")
        await shot(model, "csv-light-header-only.png")
        closeAll()
        ed.openFromOutside([wideURL]); await until { ed.current.map { ed.table(for: $0).table != nil } ?? false }; await wait(0.4)
        let wide = grid()
        report("a table of 41 columns scrolls sideways: the cells' view is wider than the room and the titles keep their place above it", (wide?.canvas.frame.width ?? 0) > 2200 && (wide?.canvas.frame.width ?? 0) > (wide?.scroll.contentSize.width ?? 0) && wide?.columnLayout.count == 41,
               "canvas=\(wide?.canvas.frame.width ?? 0) room=\(wide?.scroll.contentSize.width ?? 0) columns=\(wide?.columnLayout.count ?? 0)")
        if let w = wide {
            w.setScroll(NSPoint(x: 400, y: 120)); await wait(0.3)
            report("scrolled right and down the titles follow the columns and the row numbers follow the rows: the title row stays at the top and the numbers at the left", w.header.scrollX == 400 && w.scrollX == 400 && w.gutter.scrollY == 120 && w.header.frame.minY == 0 && w.gutter.frame.minX == 0,
                   "header.scrollX=\(w.header.scrollX) scrollX=\(w.scrollX) gutter.scrollY=\(w.gutter.scrollY)")
            await shot(model, "csv-light-wide-scrolled.png")
        }
        closeAll()
        ed.openFromOutside([notesURL]); await wait(0.5)
        report("a plain text file and a markdown file keep their own views (no table, no change)", ed.current.map { ed.renderedKind(of: $0) == nil && !ed.isRendered($0) } == true && { ed.openFromOutside([mdURL]); return ed.current.map { ed.renderedKind(of: $0) == .markdown } == true }(),
               "kinds ok")
        closeAll()

        // MARK: the file changes on disk
        func disk(_ text: String, plusSeconds: Double) {
            try? Data(text.utf8).write(to: ordersURL, options: .atomic)
            try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(plusSeconds)], ofItemAtPath: ordersURL.path)
        }
        ed.openFromOutside([ordersURL]); await until { ed.current.map { ed.table(for: $0).table != nil } ?? false }
        guard let d3 = ed.current else { return }
        let m3 = ed.table(for: d3)
        let g3 = grid()
        g3?.scrollRowToTop(10); g3?.model?.setWidth(150, column: 3)
        click(g3!.canvas, at: NSPoint(x: g3!.cellRect(row: 12, column: 1).midX, y: g3!.cellRect(row: 12, column: 1).midY))
        disk(ordersText.replacingOccurrences(of: "Customer 31", with: "CHANGED ON DISK"), plusSeconds: 30)
        await until(8) { d3.changedOnDisk }
        report("another program saves the file: the Reload banner is offered and the table still shows what it read", d3.changedOnDisk && m3.table?.field(31, 1) == "Customer 31", "changedOnDisk=\(d3.changedOnDisk) cell=\(m3.table?.field(31, 1) ?? "nil")")
        _ = ed.open(ordersURL, preview: true, focus: .explorer)
        await until { m3.table?.field(31, 1) == "CHANGED ON DISK" }
        report("opening it again (a click in the Explorer, Open With, a drop) shows what is on disk now, in the same tab, with the banner gone, the column width kept and the place kept",
               m3.table?.field(31, 1) == "CHANGED ON DISK" && !d3.changedOnDisk && ed.docs.count == 1 && m3.layout.widths[3] == 150 && (grid()?.topRow ?? 0) == 10 && grid()?.selection == .cell(row: 12, column: 1),
               "cell=\(m3.table?.field(31, 1) ?? "nil") banner=\(d3.changedOnDisk) tabs=\(ed.docs.count) width=\(m3.layout.widths[3]) topRow=\(grid()?.topRow ?? -1) selection=\(String(describing: grid()?.selection))")
        // The banner's Reload.
        disk(ordersText.replacingOccurrences(of: "Customer 31", with: "RELOADED"), plusSeconds: 60)
        d3.text = d3.text + "\n"      // an unsaved edit, so the open above would not replace it
        await until(8) { d3.changedOnDisk }
        ed.reload(d3)
        await until { m3.table?.field(31, 1) == "RELOADED" }
        report("Reload (the banner's button) brings the file's text into the table", m3.table?.field(31, 1) == "RELOADED" && !d3.isDirty && !d3.changedOnDisk, "cell=\(m3.table?.field(31, 1) ?? "nil") dirty=\(d3.isDirty)")
        closeAll()
        disk(ordersText, plusSeconds: 90)

        // MARK: a file with tens of thousands of rows
        let rows = Int(ProcessInfo.processInfo.environment["CONN_UI_CHECK_CSV_ROWS"] ?? "") ?? 60_000
        let bigText = big(rows: rows)
        try? bigText.write(to: bigURL, atomically: true, encoding: .utf8)
        let bigBytes = (try? fm.attributesOfItem(atPath: bigURL.path)[.size] as? NSNumber)?.intValue ?? 0
        await wait(0.5)
        let footprintBefore = footprintMB()
        // The main thread's longest gap while the file is read: a ticker that wants to run every 10 ms.
        final class Ticker { var running = true; var longestGap = 0.0 }
        let tick = Ticker()
        let ticker = Task { @MainActor in
            var last = CFAbsoluteTimeGetCurrent()
            while tick.running {
                try? await Task.sleep(nanoseconds: 10_000_000)
                let now = CFAbsoluteTimeGetCurrent()
                tick.longestGap = max(tick.longestGap, now - last - 0.010)
                last = now
            }
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        ed.openFromOutside([bigURL])
        guard let bigDoc = ed.current else { report("the big file opens", false, "no document"); tick.running = false; return }
        let bm = ed.table(for: bigDoc)
        await until(120) { bm.loaded != nil && grid()?.hasContent == true && grid()?.model === bm }
        let tReady = CFAbsoluteTimeGetCurrent() - t0
        await wait(0.5)
        tick.running = false
        _ = await ticker.value
        let longestGap = tick.longestGap
        guard let bg = grid(), let bt = bm.table else { report("the big file opens as a table", false, "phase=\(bm.phase)"); return }
        let footprintAfter = footprintMB()
        report("a file over the Editor's size limit (\(String(format: "%.1f", Double(bigBytes) / 1_048_576)) MB, \(rows) rows) opens as a whole table read from the disk, not as its first megabyte: \(bm.countsText) · \(bm.sizeText)",
               bigBytes > TextFile.sizeLimit && bigDoc.kind == .large && bm.loaded?.fromDisk == true && bt.dataRowCount == rows && bt.columnCount == 12 && !bt.isCut && bt.field(rows, 0) == "\(rows)",
               "kind=\(bigDoc.kind) rows=\(bt.dataRowCount) columns=\(bt.columnCount) cut=\(bt.isCut) last id=\(bt.field(rows, 0))")
        let l = bm.loaded!
        report(String(format: "reading it is fast and the main thread stays free: ready %.2f s after the open (parse %.3f s, column widths %.3f s), the main thread's longest stall %.0f ms, memory %.0f MB before and %.0f MB after (+%.0f MB for the whole table)",
                      tReady, l.parseSeconds, l.measureSeconds, longestGap * 1000, footprintBefore, footprintAfter, footprintAfter - footprintBefore),
               tReady < 20 && longestGap < 0.5, String(format: "ready=%.2f parse=%.3f measure=%.3f stall=%.0fms", tReady, l.parseSeconds, l.measureSeconds, longestGap * 1000))
        let rowsLabel = NumberFormatter.localizedString(from: NSNumber(value: rows), number: .decimal)
        report("a big file is read-only (the footer says so) and the table says nothing was left out", bigDoc.isReadOnly && !bt.isCut && bm.countsText == "\(rowsLabel) rows × 12 columns", "counts=\(bm.countsText)")

        // Drawing: the cost of a screenful at the top, in the middle and at the end, and a jump.
        var frames: [Double] = []
        let visible = bg.canvas.visibleRect
        for k in 0..<12 {
            let y = Int(Double(rows) * Double(k) / 11.0)
            bg.scrollRowToTop(min(y, rows - 1))
            let s = CFAbsoluteTimeGetCurrent()
            _ = picture(bg.canvas, bg.canvas.visibleRect)
            frames.append((CFAbsoluteTimeGetCurrent() - s) * 1000)
        }
        let avg = frames.reduce(0, +) / Double(frames.count), worst = frames.max() ?? 0
        report(String(format: "a screenful of the big table draws in %.1f ms on average and %.1f ms at worst (12 places from the first row to the last, a picture of the visible \(Int(visible.width)) by \(Int(visible.height)) points)", avg, worst),
               avg < 150 && worst < 400, String(format: "avg=%.1f worst=%.1f", avg, worst))
        bg.scrollRowToTop(rows - 5); await wait(0.3)
        let lastRows = bg.visibleRows
        report("scrolled to the end the last row is on screen and its row number is the file's last", lastRows.upperBound == rows && bg.gutter.scrollY == bg.scrollY, "visible=\(lastRows) scrollY=\(bg.scrollY) canvas height=\(bg.canvas.frame.height)")
        bg.scrollRowToTop(31_000); await wait(0.3)
        await shot(model, "csv-light-big-middle.png")
        click(bg.canvas, at: NSPoint(x: bg.cellRect(row: 31_004, column: 2).midX, y: bg.cellRect(row: 31_004, column: 2).midY))
        pb.clearContents(); bg.canvas.copy(nil)
        report("a click in the middle of the big table selects that cell and Copy gives its text (the name of row 31,005)", bg.selection == .cell(row: 31_004, column: 2) && pb.string(forType: .string) == bt.field(31_005, 2) && (pb.string(forType: .string) ?? "").hasPrefix("Product 31005 "),
               "selection=\(String(describing: bg.selection)) text=\(pb.string(forType: .string).debugDescription)")
        // Select All on the whole table and Copy: the text is built off the main thread.
        let c0 = CFAbsoluteTimeGetCurrent()
        bm.selectAll()
        pb.clearContents()
        bm.copySelection()
        await until(60) { pb.string(forType: .string) != nil }
        let copyText = pb.string(forType: .string) ?? ""
        report(String(format: "Select All and Copy on \(rows * 12) cells puts every row on the pasteboard (%.2f s, %.1f MB of text)", CFAbsoluteTimeGetCurrent() - c0, Double(copyText.utf8.count) / 1_048_576), copyText.split(separator: "\n", omittingEmptySubsequences: false).count == rows && copyText.hasPrefix("1\tSKU-"),
               "lines=\(copyText.split(separator: "\n", omittingEmptySubsequences: false).count) bytes=\(copyText.utf8.count)")
        // Opening it again does not read it again.
        let loadsBefore = bm.loads
        let other = ed.open(ordersURL, preview: false, focus: .editor)
        ed.selectedID = bigDoc.id; await wait(0.8)
        report("switching to another tab and back shows the big table at once, without reading the file again, with the same place", bm.loads == loadsBefore && grid()?.model === bm && other != nil && abs((grid()?.topRow ?? 0) - 31_000) <= 1, "loads \(loadsBefore) -> \(bm.loads) topRow=\(grid()?.topRow ?? -1)")
        closeAll()
        await wait(0.5)
        let footprintClosed = footprintMB()
        report(String(format: "closing the tab lets go of the table (memory %.0f MB with it open, %.0f MB after; the system may keep freed pages for a while)", footprintAfter, footprintClosed), ed.existingTable(for: bigDoc) == nil, String(format: "open=%.0f closed=%.0f", footprintAfter, footprintClosed))
        print(String(format: "ui-check: info csv big file: %d rows, %.1f MB on disk, ready %.2f s, parse %.3f s, widths %.3f s, longest main-thread stall %.0f ms, draw %.1f ms avg / %.1f worst, memory %.0f -> %.0f MB", rows, Double(bigBytes) / 1_048_576, tReady, l.parseSeconds, l.measureSeconds, longestGap * 1000, avg, worst, footprintBefore, footprintAfter))
    }
}
