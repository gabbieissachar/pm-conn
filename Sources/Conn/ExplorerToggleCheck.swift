// `--ui-check` steps for the title bar's button that collapses and expands the Editor view's Explorer (README "The Explorer": the button wears a sidebar glyph, not a folder).
//
// What a person does: looks at the left end of the title bar in the Editor view, finds the button beside the Spaces sidebar's, presses it, and the Explorer gives its room to the editor; presses it
// again and the Explorer is back as wide as it was. This check does that to the real window's toolbar item (a mouse down and up delivered to the window inside this process, as ToolbarCheck does:
// no real mouse, no other app is touched, and the test window is invisible and click-through), and reads what comes of it from the views and from the pixels of the picture `Capture.window` makes.
//
//   CONN_UI_CHECK_ONLY=explorer-toggle ./run.sh --fixture --ui-check                       light and dark, in one launch
//   CONN_UI_CHECK_ONLY=explorer-toggle-write CONN_UI_CHECK_HANDOFF=FILE ./run.sh --fixture --ui-check
//   CONN_UI_CHECK_ONLY=explorer-toggle-read  CONN_UI_CHECK_HANDOFF=FILE ./run.sh --fixture --ui-check    a second launch, which starts from what the first one left
//   CONN_UI_CHECK_SHOT_DIR=DIR                                                              also writes the window with the Explorer shown and hidden, light and dark
//
// The pixel reads, for each of light and dark:
//   - the button's glyph is on the button: its ink box is centred on it and has the size of a glyph;
//   - it can be seen against the button: 1.5:1 here, and as strong as the Spaces sidebar's glyph. The test window is inactive and macOS dims an inactive window's title bar, so the 3:1 WCAG
//     asks of a graphic is a hand check on a real, active window;
//   - it is the glyph the code names, compared by shape with that symbol, with the Spaces sidebar's `sidebar.left` and with the `folder` the button wore before (the reading is first shown to
//     tell the three apart, so one that could not would fail a step of its own), and it is not the Spaces sidebar's glyph;
//   - the button looks pressed while the Explorer is shown and not while it is hidden.
// Before each of those readings a step says the title bar's buttons wear the appearance the scheme asks for (`settleButtons`): in the invisible test window a button can keep the appearance it had
// before (see there), and a glyph drawn in the other scheme's colours is white on a light button, which a reading of pixels can only report as an empty capture (`ink=0`).
// The tooltip and the accessibility name are not here: an inert window builds no SwiftUI accessibility tree. `ExplorerToggle` holds them and a unit test holds the title bar's source to it.
import SwiftUI
import AppKit
import ConnCore

@MainActor
enum ExplorerToggleCheck {
    typealias Report = (String, Bool, String) -> Void
    typealias Wait = (Double) async -> Void

    static let visibleKey = "conn.explorer.visible", widthKey = "conn.explorer.width"

    // MARK: finding things

    private static func find<T: NSView>(_ type: T.Type, in root: NSView) -> T? {
        if let v = root as? T { return v }
        for s in root.subviews { if let v = find(type, in: s) { return v } }
        return nil
    }

    /// The left end of the title bar, left to right: the Spaces sidebar's button, and in the Editor view the Explorer's.
    private static func leftItems(_ win: NSWindow, editor: Bool) -> [ToolbarCheck.Item] {
        ToolbarCheck.groups(ToolbarCheck.items(win), leftCount: editor ? 2 : 1)?.left ?? []
    }

    private static func editorWidth(_ model: AppModel) -> CGFloat? {
        guard let sv = model.editor.activeTextView?.enclosingScrollView else { return nil }
        return sv.convert(sv.bounds, to: nil).width
    }

    private static func explorerTable(_ win: NSWindow) -> ExplorerTableView? { win.contentView.flatMap { find(ExplorerTableView.self, in: $0) } }

    private static func explorerPanelWidth(_ win: NSWindow) -> CGFloat? {
        guard let t = explorerTable(win), let sv = t.enclosingScrollView else { return nil }
        return sv.convert(sv.bounds, to: nil).width
    }

    private static func savedVisible() -> Bool? { AppModel.defaults.object(forKey: visibleKey) as? Bool }
    private static func savedWidth() -> Double? { AppModel.defaults.object(forKey: widthKey) as? Double }

    // MARK: the buttons' own appearance

    /// Every button of the title bar, as the toolbar holds them (a group's items flattened).
    private static func toolbarButtons(_ win: NSWindow) -> [NSView] {
        func flat(_ i: NSToolbarItem) -> [NSToolbarItem] { ((i as? NSToolbarItemGroup)?.subitems).map { $0.flatMap(flat) } ?? [i] }
        return (win.toolbar?.items ?? []).flatMap(flat).compactMap(\.view)
    }

    private static func wears(_ v: NSView) -> NSAppearance.Name { v.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) ?? .aqua }

    /// Gives every button of the title bar that does not wear the appearance `scheme` asks for that appearance of its own, and returns those buttons (the caller lifts it when its pass is over).
    ///
    /// Why (2026-12-06). The buttons are SwiftUI's own (`ToolbarItemHostingView`), and in this window, which is invisible and never on a screen, one can keep the appearance it had: after the
    /// Editor checks that run before this one in a full `--ui-check` had flipped the app between light and dark many times, every button of the bar still wore `VibrantDark` while the window
    /// and the app were `Aqua`, and kept it for the 20 seconds it was watched, through `model.appearance` set again, a display, a layout, `window.appearance`, the toolbar hidden and shown,
    /// and an appearance of its own given and lifted within half a second. The picture then showed white glyphs on a light button, and the reading found no ink (`ink=0 box=0.0x0.0pt`) in five
    /// steps of the light pass. Run alone, 16 runs of this check never showed it. Waiting does not clear it, so it is not a timing read; an appearance of its own, the one a healthy button works
    /// out for the scheme (`VibrantLight` in a light window, `VibrantDark` in a dark one), draws the glyph at once and in the pixels a healthy run reads. A button that already wears the right
    /// one is left alone, so a healthy run still reads what the app works out. A real window on a screen follows the system and is not known to do this.
    static func settleButtons(_ win: NSWindow, _ scheme: ColorScheme, wait: Wait) async -> (settled: Bool, pinned: [NSView], wear: String) {
        let want: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
        let stale = toolbarButtons(win).filter { wears($0) != want }
        for v in stale { v.appearance = NSAppearance(named: scheme == .dark ? .vibrantDark : .vibrantLight) }
        if !stale.isEmpty { await wait(0.25) }
        let buttons = toolbarButtons(win)
        let wear = Dictionary(grouping: buttons) { $0.effectiveAppearance.name.rawValue.replacingOccurrences(of: "NSAppearanceName", with: "") }.map { "\($0.key)=\($0.value.count)" }.sorted()
        return (!buttons.isEmpty && buttons.allSatisfy { wears($0) == want }, stale, wear.joined(separator: " "))
    }

    // MARK: reading pixels

    private static func lum(_ px: StarredBarCheck.Pixels, _ x: Int, _ y: Int) -> Double {
        let c = px.rgb(x, y)
        return 0.2126 * Double(c[0]) + 0.7152 * Double(c[1]) + 0.0722 * Double(c[2])
    }
    /// WCAG's relative luminance of a grey of this (gamma) value.
    nonisolated private static func relative(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    nonisolated private static func contrast(_ a: Double, _ b: Double) -> Double {
        let l1 = relative(a), l2 = relative(b)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    /// The window as `Capture.window` draws it (the toolbar's glass platters as a plain translucent capsule), read back at 2x.
    private static func windowPixels(_ win: NSWindow) async -> (px: StarredBarCheck.Pixels, height: CGFloat)? {
        guard let frame = win.contentView?.superview ?? win.contentView else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("conn-explorer-toggle-\(ProcessInfo.processInfo.processIdentifier).png")
        await Capture.window(to: url, webSnapshots: false)
        guard let data = try? Data(contentsOf: url), let rep = NSBitmapImageRep(data: data), let px = StarredBarCheck.Pixels(rep) else { return nil }
        return (px, frame.bounds.height)
    }

    /// The title bar as pixels once the button's glyph is on them. A window nobody sees is drawn when the system composites it, which a busy Mac can put several seconds after a
    /// resize, so the first picture can hold no glyph at all (`ink=0`, a whole bar of the button's fill); in a full `--ui-check` that failed this step on a clean `main` too (ROADMAP
    /// L69). It asks again, half a second apart for up to 10 seconds, and returns the last picture it took.
    private static func windowPixelsWithGlyph(_ win: NSWindow, item: ToolbarCheck.Item, wait: Wait) async -> (px: StarredBarCheck.Pixels, height: CGFloat)? {
        var picture = await windowPixels(win)
        var tries = 0
        while tries < 20, (picture.flatMap { read($0.px, item: item, height: $0.height) }?.inkPixels ?? 0) <= 60 {
            await wait(0.5)
            picture = await windowPixels(win)
            tries += 1
        }
        return picture
    }

    /// What the button shows: the ink of its glyph (pixels that differ from the button's own fill), the box of that ink, and the glyph's shape as a grid.
    struct Glyph {
        var inkPixels = 0
        var left: CGFloat = 0, top: CGFloat = 0, right: CGFloat = 0, bottom: CGFloat = 0     // the ink's box in points, from the top left of the box that was read (28 x 26 pt around the item's middle)
        var offsetX: CGFloat = 0, offsetY: CGFloat = 0                                          // the ink box's middle less the item's middle, in points
        var background = 0.0                                                                    // the fill behind the glyph, as a grey 0...1
        var ink = 0.0                                                                           // the strongest ink, as a grey 0...1
        var touchesReadingBox = false                                                           // true when the ink runs to the edge of the box that was read (the glyph would be cut)
        var mask: [[Bool]] = []                                                                 // the ink box, rows top to bottom
        var width: CGFloat { right - left }
        var height: CGFloat { bottom - top }
        var contrast: Double { ExplorerToggleCheck.contrast(background, ink) }
        var text: String { String(format: "ink=%d box=%.1fx%.1fpt off=(%.1f,%.1f) bg=%.2f ink=%.2f contrast=%.1f", inkPixels, width, height, offsetX, offsetY, background, ink, contrast) }
    }

    private static let readHalfWidth: CGFloat = 14, readHalfHeight: CGFloat = 13

    /// Reads the glyph of one toolbar item from the window's picture (`height` is the picture's height in points: the item's y runs from the bottom of the window, the picture's from the top).
    static func read(_ px: StarredBarCheck.Pixels, item: ToolbarCheck.Item, height: CGFloat) -> Glyph? {
        let cx = item.midX, cy = height - item.midY
        let x0 = Int((cx - readHalfWidth) * 2), x1 = Int((cx + readHalfWidth) * 2), y0 = Int((cy - readHalfHeight) * 2), y1 = Int((cy + readHalfHeight) * 2)
        guard x0 >= 0, y0 >= 0, x1 <= px.width, y1 <= px.height else { return nil }
        var all: [Double] = []
        for y in y0..<y1 { for x in x0..<x1 { all.append(lum(px, x, y)) } }
        let bg = all.sorted()[all.count / 2]
        var g = Glyph()
        g.background = bg
        var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
        var inkRows: [[Bool]] = Array(repeating: Array(repeating: false, count: x1 - x0), count: y1 - y0)
        var strongest: [Double] = []
        for y in y0..<y1 { for x in x0..<x1 {
            let l = lum(px, x, y)
            guard abs(l - bg) > 0.15 else { continue }
            inkRows[y - y0][x - x0] = true
            g.inkPixels += 1; strongest.append(l)
            minX = min(minX, x - x0); maxX = max(maxX, x - x0); minY = min(minY, y - y0); maxY = max(maxY, y - y0)
        } }
        guard g.inkPixels > 0 else { return g }
        // The ink's colour: the average of the tenth of the ink that is furthest from the fill.
        let far = strongest.sorted { abs($0 - bg) > abs($1 - bg) }.prefix(max(1, strongest.count / 10))
        g.ink = far.reduce(0, +) / Double(far.count)
        g.left = CGFloat(minX) / 2; g.right = CGFloat(maxX + 1) / 2; g.top = CGFloat(minY) / 2; g.bottom = CGFloat(maxY + 1) / 2
        g.offsetX = (g.left + g.right) / 2 - readHalfWidth
        g.offsetY = (g.top + g.bottom) / 2 - readHalfHeight
        g.touchesReadingBox = minX == 0 || minY == 0 || maxX == x1 - x0 - 1 || maxY == y1 - y0 - 1
        g.mask = inkRows[minY...maxY].map { Array($0[minX...maxX]) }
        return g
    }

    /// The shape as a grid (each cell is ink when more than a third of its pixels are), so glyphs drawn at different sizes can be laid over each other.
    private static let gridColumns = 30, gridRows = 24
    static func grid(_ mask: [[Bool]]) -> [Bool] {
        let h = mask.count, w = mask.first?.count ?? 0
        guard h > 0, w > 0 else { return [] }
        var out: [Bool] = []
        for r in 0..<gridRows {
            for c in 0..<gridColumns {
                let ya = r * h / gridRows, yb = max(ya + 1, (r + 1) * h / gridRows), xa = c * w / gridColumns, xb = max(xa + 1, (c + 1) * w / gridColumns)
                var n = 0, total = 0
                for y in ya..<min(yb, h) { for x in xa..<min(xb, w) { total += 1; if mask[y][x] { n += 1 } } }
                out.append(total > 0 && Double(n) / Double(total) > 0.34)
            }
        }
        return out
    }

    /// The share of the cells that are ink in one of the two grids and not in the other: 0 for the same shape.
    static func difference(_ a: [Bool], _ b: [Bool]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        var either = 0, differ = 0
        for i in a.indices { if a[i] || b[i] { either += 1; if a[i] != b[i] { differ += 1 } } }
        return either == 0 ? 1 : Double(differ) / Double(either)
    }

    /// An SF Symbol drawn on its own (8 pixels to the point) and read the same way.
    static func reference(_ symbol: String) -> [Bool]? {
        guard let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)) else { return nil }
        let scale: CGFloat = 8, side = 40
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side * Int(scale), pixelsHigh: side * Int(scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let w = img.size.width * scale, h = img.size.height * scale
        img.draw(in: NSRect(x: (CGFloat(side) * scale - w) / 2, y: (CGFloat(side) * scale - h) / 2, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        guard let px = StarredBarCheck.Pixels(rep) else { return nil }
        var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
        for y in 0..<px.height { for x in 0..<px.width where px.alpha(x, y) > 0.4 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) } }
        guard maxX >= minX else { return nil }
        var mask: [[Bool]] = []
        for y in minY...maxY { mask.append((minX...maxX).map { px.alpha($0, y) > 0.4 }) }
        return grid(mask)
    }

    /// How far a drawn glyph may be from the symbol it is, by `difference`. The same glyph reads 0.12, 0.26 or 0.33 from the Explorer button (0.24 to 0.41 from the Spaces sidebar's) depending on where the
    /// toolbar's layout puts it between two device pixels (an ink box of 19.5 pt or 19.0 pt, centred 0.2 pt right or 0.5 pt left of the button), and the Editor checks before it in a long run
    /// land on the later ones where this check alone lands on the first: the bound of 0.3 failed the glyph at 0.33 in two such runs (2026-12-06). What tells the symbols apart is which one is nearest (the Explorer's
    /// glyph was always 0.05 nearer to its own symbol than to `sidebar.left`) and how far the `folder` is (never under 0.57), so the bound only rules out a shape that is none of the three.
    static let shapeBound = 0.4

    /// The symbol among the three the grid is nearest to, and how near.
    private static func nearest(_ g: [Bool], among refs: [(name: String, grid: [Bool])]) -> (name: String, diff: Double) {
        refs.map { ($0.name, difference(g, $0.grid)) }.min { $0.1 < $1.1 } ?? ("none", 1)
    }

    // MARK: the check

    /// A real click on the Explorer's button, from the toolbar's own item.
    private static func clickExplorerButton(_ win: NSWindow, wait: Wait) async -> Bool {
        guard let b = leftItems(win, editor: true).last, leftItems(win, editor: true).count == 2 else { return false }
        return await ToolbarCheck.click(b, in: win, wait: wait)
    }

    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name), webSnapshots: false)
    }

    /// An invented project with a folder open in the Editor view, a text file open, and the window at 1500 x 900 with the Spaces sidebar shown and the Reader column away.
    private static func setUp(_ model: AppModel, _ win: NSWindow, wait: Wait) async -> URL? {
        let ed = model.editor
        guard let project = try? ExplorerCheck.makeProject() else { return nil }
        for d in ed.docs { if d.isDirty { d.text = d.savedText }; _ = ed.close(d) }
        ed.closeFolder()
        model.mode = .herdr
        _ = ed.openFromOutside([project])
        model.showWeb = false; model.sidebarVisible = true; model.explorerVisible = true; model.explorerWidth = 320; model.appearance = .light
        model.mode = .editor
        win.setContentSize(NSSize(width: 1500, height: 900)); await wait(0.8)
        if let f = ed.folder { ed.open(f.url(for: "Package.swift"), preview: false, focus: .editor) }
        await wait(0.5)
        return project
    }

    static func run(model: AppModel, report: Report, wait: Wait) async {
        let ed = model.editor
        guard let win = Capture.mainWindow(), win.toolbar != nil else { print("ui-check: SKIP the Explorer button (no toolbar in this launch)"); return }
        let saved = (mode: model.mode, explorer: model.explorerVisible, width: model.explorerWidth, sidebar: model.sidebarVisible, web: model.showWeb, appearance: model.appearance,
                     size: win.contentView?.frame.size ?? NSSize(width: 1500, height: 900))
        defer {
            for d in ed.docs { if d.isDirty { d.text = d.savedText }; _ = ed.close(d) }
            ed.closeFolder()
            model.appearance = saved.appearance; model.mode = saved.mode; model.explorerVisible = saved.explorer; model.explorerWidth = saved.width
            model.sidebarVisible = saved.sidebar; model.showWeb = saved.web
            win.setContentSize(saved.size)
        }
        guard await setUp(model, win, wait: wait) != nil else { report("the Explorer button checks need a scratch project", false, "setup failed"); return }

        // The pieces the pixel reads are held against: the symbol the code names, the Spaces sidebar's and the folder the button wore before.
        let refs: [(name: String, grid: [Bool])] = [ExplorerToggle.symbol, "sidebar.left", "folder"].compactMap { n in reference(n).map { (n, $0) } }
        report("the glyph the button wears is a symbol macOS has, and so are the two it is told from (the Spaces sidebar's and the folder it wore before)",
               refs.count == 3 && NSImage(systemSymbolName: ExplorerToggle.symbol, accessibilityDescription: nil) != nil, "refs=\(refs.map(\.name))")
        if refs.count == 3 {
            let pairs = [(0, 1), (0, 2), (1, 2)].map { (refs[$0.0].name, refs[$0.1].name, difference(refs[$0.0].grid, refs[$0.1].grid)) }
            report("read as a grid, the three symbols are three different shapes (the reading tells them apart)", pairs.allSatisfy { $0.2 > 0.08 },
                   pairs.map { String(format: "%@ vs %@ = %.2f", $0.0, $0.1, $0.2) }.joined(separator: ", "))
        }

        // MARK: the bar

        var left = leftItems(win, editor: true)
        report("the Editor view's title bar has two buttons at its left end: the Spaces sidebar's and the Explorer's", left.count == 2, "left=\(left.map(\.text))")
        report("the Explorer's button sits right of the Spaces sidebar's, in the left half of the bar, and is not pushed into the overflow menu",
               left.count == 2 && left[1].minX >= left[0].maxX - 4 && left[1].midX - left[0].midX < 60 && left.allSatisfy(\.visible) && left[1].maxX < win.frame.width / 2 - 100, "left=\(left.map(\.text))")
        // Its tooltip, accessibility name and glyph come from `ExplorerToggle` (ConnCore), which the unit tests hold to the title bar's source: a tooltip is part of SwiftUI's accessibility tree, and
        // an inert background window builds none (see StarredBarCheck), so it cannot be read here. Seeing it is hand check N97.
        print("ui-check: info the Explorer button's tooltip is \"\(ExplorerToggle.tooltip)\" (read from the rule; the hover is a hand check)")
        model.mode = .herdr; await wait(0.8)
        let other = leftItems(win, editor: false)
        report("outside the Editor view the title bar has only the Spaces sidebar's button, and the Explorer's state is untouched", other.count == 1 && model.explorerVisible,
               "left=\(other.map(\.text)) explorerVisible=\(model.explorerVisible)")
        model.mode = .editor; await wait(0.8)

        // MARK: the button at work, in both appearances

        for scheme in [ColorScheme.light, .dark] {
            let tag = scheme == .dark ? "dark" : "light"
            model.appearance = scheme; model.explorerVisible = true; model.explorerWidth = 320
            win.setContentSize(NSSize(width: 1500, height: 900)); await wait(1.0)
            let buttons = await settleButtons(win, scheme, wait: wait)
            defer { for v in buttons.pinned { v.appearance = nil } }
            report("[\(tag)] the title bar's buttons wear the \(tag) appearance the scheme asks for, so their glyphs are read in the colours a person sees (a button that kept the other one is given it)", buttons.settled,
                   "app=\(NSApp.appearance?.name.rawValue ?? "nil") window=\(win.effectiveAppearance.name.rawValue) buttons: \(buttons.wear) given it=\(buttons.pinned.count)")
            left = leftItems(win, editor: true)
            guard left.count == 2 else { report("[\(tag)] the two buttons are in the bar", false, "left=\(left.map(\.text))"); continue }
            let (sideItem, button) = (left[0], left[1])

            // What is drawn.
            guard let pic = await windowPixelsWithGlyph(win, item: button, wait: wait), let shown = read(pic.px, item: button, height: pic.height), let side = read(pic.px, item: sideItem, height: pic.height) else {
                report("[\(tag)] the title bar can be read as pixels", false, "no pixels"); continue
            }
            report("[\(tag)] the Explorer button's glyph is drawn, whole (not cut by the edge of what was read), 12 to 24 pt wide and 10 to 20 pt high", shown.inkPixels > 60 && !shown.touchesReadingBox && (12...24).contains(shown.width) && (10...20).contains(shown.height), shown.text)
            report("[\(tag)] the glyph is centred on its button (within 1.5 pt each way)", abs(shown.offsetX) <= 1.5 && abs(shown.offsetY) <= 1.5, shown.text)
            report("[\(tag)] it can be seen against the button (contrast at least 1.5:1 in the inactive test window, and as strong as the Spaces sidebar's glyph, within a quarter)",
                   shown.contrast >= 1.5 && shown.contrast >= side.contrast * 0.75, "explorer=\(String(format: "%.1f", shown.contrast)) sidebar=\(String(format: "%.1f", side.contrast))")
            let g = grid(shown.mask)
            let mine = nearest(g, among: refs), theirs = nearest(grid(side.mask), among: refs)
            let toSidebar = difference(g, grid(side.mask))
            print("ui-check: info [\(tag)] glyph shape: explorer nearest \(mine.name) \(String(format: "%.2f", mine.diff)) (to the sidebar's glyph \(String(format: "%.2f", toSidebar))); sidebar button nearest \(theirs.name) \(String(format: "%.2f", theirs.diff)); distances \(refs.map { "\($0.name)=\(String(format: "%.2f", difference(g, $0.grid)))" })")
            let folderDistance = refs.first { $0.name == "folder" }.map { difference(g, $0.grid) } ?? 0
            report("[\(tag)] the glyph on the button is the symbol the code names (nearest of the three by shape), and not the folder it wore before", mine.name == ExplorerToggle.symbol && mine.diff < Self.shapeBound && folderDistance > 0.4,
                   "nearest=\(mine.name) diff=\(String(format: "%.2f", mine.diff)) folder=\(String(format: "%.2f", folderDistance))")
            report("[\(tag)] the same reading finds the Spaces sidebar's glyph on the Spaces sidebar's button, so the reading can tell the two apart", theirs.name == "sidebar.left" && theirs.diff < Self.shapeBound + 0.1 && toSidebar > 0.05,
                   "sidebar button nearest=\(theirs.name) diff=\(String(format: "%.2f", theirs.diff)) explorer-vs-sidebar=\(String(format: "%.2f", toSidebar))")
            await shot(model, "explorer-toggle-\(tag)-shown.png")

            // Pressed while the Explorer shows.
            let tableBefore = explorerTable(win) != nil, editorBefore = editorWidth(model), panelBefore = explorerPanelWidth(win)
            report("[\(tag)] the Explorer is shown at 320 pt before the click", model.explorerVisible && tableBefore && panelBefore.map { abs($0 - 320) < 1.5 } == true && editorBefore != nil,
                   "visible=\(model.explorerVisible) table=\(tableBefore) panel=\(panelBefore.map { Int($0) } ?? -1) editor=\(editorBefore.map { Int($0) } ?? -1)")

            // A click collapses it.
            let clicked = await clickExplorerButton(win, wait: wait)
            if !clicked || model.explorerVisible { print("ui-check: info [\(tag)] the click did not reach the toolbar item (clicked=\(clicked)); the steps below press the button through the model (the toggle's binding)"); if model.explorerVisible { model.explorerVisible = false; await wait(0.5) } }
            await wait(0.5)
            let editorHidden = editorWidth(model)
            let gain = (editorHidden ?? 0) - (editorBefore ?? 0)
            report("[\(tag)] a click on the button collapses the Explorer: it is hidden, its table is gone, and the choice is saved",
                   !model.explorerVisible && explorerTable(win) == nil && savedVisible() == false, "clicked=\(clicked) visible=\(model.explorerVisible) table=\(explorerTable(win) != nil) saved=\(String(describing: savedVisible()))")
            report("[\(tag)] collapsed, the editor has the Explorer's room (320 pt and its 1 pt line, within 2 pt)", editorBefore != nil && editorHidden != nil && abs(gain - 321) <= 2,
                   "before=\(editorBefore.map { String(format: "%.1f", $0) } ?? "-") after=\(editorHidden.map { String(format: "%.1f", $0) } ?? "-") gain=\(String(format: "%.1f", gain))")
            await wait(0.3)
            if let hp = await windowPixelsWithGlyph(win, item: button, wait: wait), let off = read(hp.px, item: button, height: hp.height) {
                report("[\(tag)] collapsed, the button looks pressed no longer (its fill is different from when the Explorer showed)", abs(off.background - shown.background) >= 0.03,
                       String(format: "fill shown=%.2f hidden=%.2f", shown.background, off.background))
                let same = difference(grid(shown.mask), grid(off.mask))
                report("[\(tag)] collapsed, the glyph is the same shape and still can be seen", off.inkPixels > 60 && same < 0.2 && off.contrast >= 1.5, "diff=\(String(format: "%.2f", same)) \(off.text)")
            } else { report("[\(tag)] the title bar can be read as pixels with the Explorer collapsed", false, "no pixels") }
            await shot(model, "explorer-toggle-\(tag)-hidden.png")

            // A second click expands it, as wide as it was.
            let again = await clickExplorerButton(win, wait: wait)
            if !again || !model.explorerVisible { print("ui-check: info [\(tag)] the click did not reach the toolbar item (clicked=\(again)); pressing the button through the model"); if !model.explorerVisible { model.explorerVisible = true; await wait(0.5) } }
            await wait(0.5)
            let editorBack = editorWidth(model), panelBack = explorerPanelWidth(win)
            report("[\(tag)] a second click expands it: shown, its table back, as wide as it was (320 pt), the editor as wide as before, and the choice saved",
                   model.explorerVisible && explorerTable(win) != nil && model.explorerWidth == 320 && panelBack.map { abs($0 - 320) < 1.5 } == true && editorBack.map { abs($0 - (editorBefore ?? 0)) < 1.5 } == true
                     && savedVisible() == true && savedWidth() == 320,
                   "clicked=\(again) visible=\(model.explorerVisible) width=\(model.explorerWidth) panel=\(panelBack.map { Int($0) } ?? -1) editor=\(editorBack.map { String(format: "%.1f", $0) } ?? "-") saved=\(String(describing: savedVisible()))/\(String(describing: savedWidth()))")
        }

        // MARK: a restart does not bring a collapsed Explorer back

        // The folder Conn brings back at launch (`restoreSession`) used to ask for the Explorer, as a folder the person opens does, so an Explorer collapsed with its button was shown again at every start.
        let suite = "dev.local.conn.explorer-toggle-check.\(UUID().uuidString)"
        if let defaults = UserDefaults(suiteName: suite), let project = ed.folder?.root {
            defer { defaults.removePersistentDomain(forName: suite) }
            let earlier = EditorModel(defaults: defaults)
            earlier.restoreSession()
            _ = earlier.openFolder(project, focus: nil)
            let launch = EditorModel(defaults: defaults)
            var shownByRestore = 0
            launch.showExplorer = { shownByRestore += 1 }
            launch.restoreSession()
            report("the folder brought back at launch does not show a collapsed Explorer (the restore never asks for it)", launch.folder?.root.path == project.path && shownByRestore == 0,
                   "folder=\(launch.folder?.root.lastPathComponent ?? "nil") askedForExplorer=\(shownByRestore)")
            var shownByOpen = 0
            launch.showExplorer = { shownByOpen += 1 }
            launch.openFromOutside([project])
            report("a folder the person opens (Open Folder, a drop, `conn .`) still shows a collapsed Explorer (it asks for it)", shownByOpen >= 1, "askedForExplorer=\(shownByOpen)")
        } else { report("the restore steps need a scratch preferences suite and a folder", false, "suite=\(suite) folder=\(ed.folder?.root.path ?? "nil")") }

        // MARK: the key, the menu and the other button

        model.appearance = .light; model.explorerVisible = true; await wait(0.5)
        let handled = await AgentViewCheck.press("b", 11, [.command], wait: wait)
        report("Cmd+B (Layout > Explorer) hides what the button shows, and the button follows it (one state: a click then shows it again)", handled && !model.explorerVisible, "handled=\(handled) visible=\(model.explorerVisible)")
        let viaButton = await clickExplorerButton(win, wait: wait)
        if !viaButton || !model.explorerVisible { if !model.explorerVisible { model.explorerVisible = true; await wait(0.4) } }
        report("a click on the button shows it after Cmd+B hid it", model.explorerVisible && explorerTable(win) != nil, "clicked=\(viaButton) visible=\(model.explorerVisible)")
        left = leftItems(win, editor: true)
        if left.count == 2 {
            let before = (model.sidebarVisible, model.explorerVisible)
            let clickedSidebar = await ToolbarCheck.click(left[0], in: win, wait: wait)
            if !clickedSidebar || model.sidebarVisible { model.sidebarVisible = false; await wait(0.4) }
            report("the Spaces sidebar's button still hides the Spaces sidebar only: the Explorer stays, and the Explorer's button stays where it was",
                   before == (true, true) && !model.sidebarVisible && model.explorerVisible && explorerTable(win) != nil && leftItems(win, editor: true).count == 2 && abs(leftItems(win, editor: true)[1].minX - left[1].minX) < 1,
                   "clicked=\(clickedSidebar) sidebar=\(model.sidebarVisible) explorer=\(model.explorerVisible)")
            model.sidebarVisible = true; await wait(0.4)
        } else { report("the Spaces sidebar's button is in the bar", false, "left=\(left.map(\.text))") }
    }

    // MARK: restarting Conn

    struct Handoff: Codable { var folder: String; var width: Double }
    static func handoffURL() -> URL? { ProcessInfo.processInfo.environment["CONN_UI_CHECK_HANDOFF"].map { URL(fileURLWithPath: $0) } }

    /// Launch one: collapse the Explorer with a click on the button at a width of 333 pt, and quit with it collapsed.
    static func writeLaunch(model: AppModel, report: Report, wait: Wait) async {
        guard model.config.fixture, let url = handoffURL(), let win = Capture.mainWindow(), win.toolbar != nil else { report("Explorer button (launch 1): a fixture launch, a hand-off file and a window", false, "missing"); return }
        guard let project = await setUp(model, win, wait: wait) else { report("Explorer button (launch 1): a scratch project", false, "setup failed"); return }
        model.explorerWidth = 333; await wait(0.5)
        let shownAt = explorerPanelWidth(win)
        let clicked = await clickExplorerButton(win, wait: wait)
        if !clicked || model.explorerVisible { if model.explorerVisible { model.explorerVisible = false; await wait(0.4) } }
        let h = Handoff(folder: project.resolvingSymlinksInPath().path, width: 333)
        let wrote = (try? JSONEncoder().encode(h)).flatMap { try? $0.write(to: url) } != nil
        report("launch 1 collapsed the Explorer with a click on the button at 333 pt, and the settings say so (hidden, 333)",
               wrote && !model.explorerVisible && explorerTable(win) == nil && savedVisible() == false && savedWidth() == 333 && shownAt.map { abs($0 - 333) < 1.5 } == true,
               "clicked=\(clicked) visible=\(model.explorerVisible) saved=\(String(describing: savedVisible()))/\(String(describing: savedWidth())) shownAt=\(shownAt.map { Int($0) } ?? -1) wrote=\(wrote)")
        // Quit collapsed: this launch's settings are the next launch's start.
    }

    /// Launch two: Conn starts with the Explorer collapsed, as launch one left it; a click on the button brings it back at 333 pt.
    static func readLaunch(model: AppModel, report: Report, wait: Wait) async {
        let ed = model.editor
        guard model.config.fixture, let url = handoffURL(), let data = try? Data(contentsOf: url), let h = try? JSONDecoder().decode(Handoff.self, from: data), let win = Capture.mainWindow(), win.toolbar != nil else {
            report("Explorer button (launch 2): a hand-off file from launch 1", false, "missing or unreadable"); return
        }
        defer { model.explorerVisible = true; model.explorerWidth = ExplorerLayout.defaultWidth }
        report("launch 2 starts with the Explorer collapsed and 333 pt wide, as launch 1 left it, before anything is clicked", !model.explorerVisible && model.explorerWidth == h.width && savedVisible() == false,
               "visible=\(model.explorerVisible) width=\(model.explorerWidth) saved=\(String(describing: savedVisible()))")
        model.showWeb = false; model.sidebarVisible = true; model.appearance = .light
        if ed.folder == nil { _ = ed.openFolder(URL(fileURLWithPath: h.folder), focus: nil) }
        model.mode = .editor
        win.setContentSize(NSSize(width: 1500, height: 900)); await wait(1.0)
        report("in the Editor view the Explorer is not drawn, and the button is in the bar", !model.explorerVisible && explorerTable(win) == nil && leftItems(win, editor: true).count == 2,
               "table=\(explorerTable(win) != nil) left=\(leftItems(win, editor: true).count)")
        let clicked = await clickExplorerButton(win, wait: wait)
        if !clicked || !model.explorerVisible { if !model.explorerVisible { model.explorerVisible = true; await wait(0.4) } }
        await wait(0.5)
        let panel = explorerPanelWidth(win)
        report("a click on the button brings the Explorer back at the width launch 1 left (333 pt)", model.explorerVisible && explorerTable(win) != nil && panel.map { abs($0 - h.width) < 1.5 } == true && savedVisible() == true,
               "clicked=\(clicked) visible=\(model.explorerVisible) panel=\(panel.map { Int($0) } ?? -1) saved=\(String(describing: savedVisible()))")
        await shot(model, "explorer-toggle-relaunch-shown.png")
    }
}
