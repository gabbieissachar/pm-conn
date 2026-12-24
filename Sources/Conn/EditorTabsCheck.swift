// `--ui-check` steps for the Editor's tab actions (README "Editor tabs"): Close All, Close All to the Left, Close All to the Right, Pin and Unpin, and moving a tab one place left or right.
// They run on invented files in the temp directory, on the app's own Editor model, through the same methods the right-click menu and the File and Layout menu items call; the menu items
// are found in the real menu bar and run, a real click (a mouse event sent to the window) lands on the pin of a pinned tab, a tab with unsaved edits is asked about as a single close
// asks (the answer is given by the check, because a real alert waits for a click), and the pinned tabs are remembered with the open files, in this launch and across a relaunch.
//
//   CONN_UI_CHECK_ONLY=editor-tabs ./run.sh --fixture --ui-check                                  (also part of the full --ui-check)
//   CONN_UI_CHECK_ONLY=editor-tabs-write CONN_UI_CHECK_HANDOFF=FILE CONN_TEST_DEFAULTS=NAME ./run.sh --fixture --ui-check
//   CONN_UI_CHECK_ONLY=editor-tabs-read  CONN_UI_CHECK_HANDOFF=FILE CONN_TEST_DEFAULTS=NAME ./run.sh --fixture --ui-check
//       two launches in a row (a real relaunch: the first opens files, pins two and moves one, the second finds the tabs and the pins as they were left)
//   CONN_UI_CHECK_SHOT_DIR=DIR (with --fixture) also writes pictures of the strip, light and dark, at three window widths.
import SwiftUI
import AppKit
import ConnCore

@MainActor
enum EditorTabsCheck {
    typealias Report = (String, Bool, String) -> Void
    typealias Wait = (Double) async -> Void

    static let names = ["Checkout.swift", "Cart.swift", "Pricing.swift", "Payments.swift", "Refunds.swift", "Receipts.swift", "Taxes.swift", "Notes.txt"]
    static let extras = ["Draft.swift", "Scratch.swift"]

    static func makeFiles(in dir: URL, _ list: [String]) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for n in list { try Data("// \(n)\n// An invented file for Conn's checks.\n".utf8).write(to: dir.appendingPathComponent(n)) }
    }

    // MARK: the window

    private static func find<T: NSView>(_ type: T.Type, in root: NSView) -> T? {
        if let v = root as? T { return v }
        for s in root.subviews { if let v = find(type, in: s) { return v } }
        return nil
    }

    private static func rect(_ v: NSView) -> NSRect { v.convert(v.bounds, to: nil) }

    private static func menuItem(_ menu: String, _ title: String) -> NSMenuItem? {
        NSApp.mainMenu?.items.first { $0.title == menu }?.submenu?.items.first { $0.title == title }
    }

    private static func keys(_ i: NSMenuItem?) -> String {
        guard let i = i else { return "missing" }
        let m = i.keyEquivalentModifierMask
        return "\(m.contains(.control) ? "^" : "")\(m.contains(.option) ? "~" : "")\(m.contains(.shift) ? "$" : "")\(m.contains(.command) ? "@" : "")\(i.keyEquivalent)"
    }

    /// Runs a menu item's action the way a click on it does, and says whether the item was enabled when it ran. The menu is first asked to bring its items up to date, as it is just before it is
    /// shown (SwiftUI sets an item's enabled state from the app's state then, which a check never causes by itself).
    private static func perform(_ menu: String, _ title: String) -> (ran: Bool, enabled: Bool) {
        guard let sub = NSApp.mainMenu?.items.first(where: { $0.title == menu })?.submenu else { return (false, false) }
        sub.delegate?.menuNeedsUpdate?(sub)
        sub.update()
        guard let i = sub.items.firstIndex(where: { $0.title == title }) else { return (false, false) }
        let enabled = sub.items[i].isEnabled
        sub.performActionForItem(at: i)
        return (true, enabled)
    }

    /// Whether a menu item is enabled once its menu has been brought up to date, as it is just before it is shown.
    private static func isEnabled(_ menu: String, _ title: String) -> Bool? {
        guard let sub = NSApp.mainMenu?.items.first(where: { $0.title == menu })?.submenu else { return nil }
        sub.delegate?.menuNeedsUpdate?(sub)
        sub.update()
        return sub.items.first { $0.title == title }?.isEnabled
    }

    /// What a right click at one point of the tab strip shows: the menu SwiftUI builds for the tab under the point. A right click sent to the window is answered, by the view under it or the
    /// window's hosting view, with that menu (the same items, enabled states and keys a person gets); the click itself is opened by SwiftUI's own event handling, which a check cannot read.
    private static func menu(at p: NSPoint, in win: NSWindow) -> NSMenu? {
        guard let c = win.contentView else { return nil }
        eventNumber += 1
        guard let e = NSEvent.mouseEvent(with: .rightMouseDown, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                                         eventNumber: eventNumber, clickCount: 1, pressure: 1) else { return nil }
        var v: NSView? = c.hitTest(c.superview?.convert(p, from: nil) ?? p)
        while let vv = v { if let m = vv.menu(for: e) { return m }; v = vv.superview }
        return nil
    }

    /// One tab's right-click menu as read at the moment: the titles in order ("-" for a divider, "(off) " before a disabled item), and the titles that show a key.
    struct TabMenu { var x: CGFloat; var y: CGFloat; var lines: [String]; var keyed: [String] }

    /// The right-click menus of the tabs on the strip, left to right: the strip is swept in 2 point steps and each run of points that answers with a menu is one tab.
    private static func tabMenus(in win: NSWindow) -> [TabMenu] {
        guard let c = win.contentView, let scroll = textScroll(in: c) else { return [] }
        let r = rect(scroll)
        let y = r.maxY + 1 + 18
        var runs: [[CGFloat]] = []
        var inRun = false
        var x = r.minX + 2
        while x < r.maxX - 60 {
            if menu(at: NSPoint(x: x, y: y), in: win) != nil {
                if inRun { runs[runs.count - 1].append(x) } else { runs.append([x]); inRun = true }
            } else { inRun = false }
            x += 2
        }
        return runs.compactMap { run in
            let mid = run[run.count / 2]
            guard let m = menu(at: NSPoint(x: mid, y: y), in: win) else { return nil }
            return TabMenu(x: mid, y: y,
                           lines: m.items.map { $0.isSeparatorItem ? "-" : ($0.isEnabled ? "" : "(off) ") + $0.title },
                           keyed: m.items.filter { !$0.keyEquivalent.isEmpty }.map(\.title))
        }
    }

    /// Runs the item of that title in the menu a right click at the tab's place shows, as a click on it does. False when the item is missing or off.
    private static func choose(_ title: String, in tab: TabMenu, win: NSWindow) -> Bool {
        guard let m = menu(at: NSPoint(x: tab.x, y: tab.y), in: win), let i = m.items.firstIndex(where: { $0.title == title }), m.items[i].isEnabled else { return false }
        m.performActionForItem(at: i)
        return true
    }

    /// The scroll view that holds the text of the open file (the strip of tabs is the 36 points above it).
    private static func textScroll(in root: NSView) -> NSScrollView? {
        if let s = root as? NSScrollView, s.documentView is NSTextView { return s }
        for v in root.subviews { if let s = textScroll(in: v) { return s } }
        return nil
    }

    private static var eventNumber = 9000

    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    /// No chord of the tab items is on another menu item.
    /// Reads the whole menu bar, so `agent-menus` runs it again on the menus of a launch with the Agent view on.
    static func keyClash(report: Report) {
        var chordOwners: [String: [String]] = [:]
        func walk(_ m: NSMenu) {
            for i in m.items {
                if let sub = i.submenu { walk(sub); continue }
                guard !i.keyEquivalent.isEmpty, !i.keyEquivalentModifierMask.contains(.function), !i.keyEquivalent.unicodeScalars.contains(where: { $0.value >= 0xF000 }) else { continue }
                let mask = i.keyEquivalentModifierMask.intersection([.command, .option, .shift, .control])
                chordOwners["\(mask.rawValue):\(i.keyEquivalent.lowercased())", default: []].append(i.title)
            }
        }
        if let main = NSApp.mainMenu { walk(main) }
        let mine: Set<String> = ["Close All Documents", "Pin Tab", "Unpin Tab", "Move Tab Left", "Move Tab Right"]
        let clashes = chordOwners.values.filter { $0.count > 1 && !mine.isDisjoint(with: $0) }
        report("none of the new keys is on another menu item", clashes.isEmpty && chordOwners.values.contains { !mine.isDisjoint(with: $0) }, "clashes=\(clashes) chords=\(chordOwners.count)")
    }

    // MARK: one launch

    static func run(model: AppModel, report: Report, wait: Wait) async {
        let ed = model.editor
        guard let win = Capture.mainWindow() else { report("the editor tab checks need a window", false, "no window"); return }
        func until(_ timeout: Double = 30, _ done: () -> Bool) async { var t = 0.0; while t < timeout, !done() { await wait(0.1); t += 0.1 } }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("conn-ui-check-\(UUID().uuidString)/tabs-project", isDirectory: true)
        do { try makeFiles(in: root, names + extras) } catch { report("the editor tab checks need scratch files", false, "\(error)"); return }
        let saved = (mode: model.mode, explorer: model.explorerVisible, sidebar: model.sidebarVisible, appearance: model.appearance, size: win.contentView?.frame.size ?? NSSize(width: 1500, height: 900), ask: ed.askToSave)
        func clearTabs() { for d in ed.docs { if d.isDirty { d.text = d.savedText }; _ = ed.close(d) } }
        clearTabs()
        ed.closeFolder()
        model.mode = .editor; model.sidebarVisible = true; model.explorerVisible = true
        win.setContentSize(NSSize(width: 1500, height: 900)); await wait(0.6)
        defer {
            ed.askToSave = saved.ask
            clearTabs()
            ed.closeFolder()
            model.appearance = saved.appearance
            model.mode = saved.mode; model.explorerVisible = saved.explorer; model.sidebarVisible = saved.sidebar
            win.setContentSize(saved.size)
        }
        guard ed.openFolder(root, focus: nil) else { report("the scratch folder opens in the Explorer", false, "alert=\(ed.alert ?? "nil")"); return }

        func url(_ n: String) -> URL { root.appendingPathComponent(n) }
        @discardableResult func open(_ n: String, preview: Bool = false) -> TextFile? { ed.open(url(n), preview: preview, focus: .editor) }
        func titles() -> [String] { ed.docs.map(\.title) }
        func pinnedTitles() -> [String] { ed.docs.filter { ed.isPinned($0) }.map(\.title) }
        /// The open tab of that name (a stand-in that is not in the strip when there is none, so a missing tab fails its step instead of stopping the run).
        func tab(_ n: String) -> TextFile { ed.docs.first { $0.title == n } ?? TextFile() }
        func openAll() { for n in names { open(n) } }
        func select(_ n: String) { ed.selectedID = tab(n).id }
        func selectedTitle() -> String { ed.current?.title ?? "none" }
        func sameList(_ a: [String], _ b: [String]) -> Bool { a == b }

        // MARK: the menus and their keys
        let wanted: [(String, String, String)] = [
            ("File", "Close All Documents", "~@w"), ("File", "Close All Documents to the Left", "@"), ("File", "Close All Documents to the Right", "@"),
            ("Layout", "Pin Tab", "~@p"), ("Layout", "Move Tab Left", "^$@["), ("Layout", "Move Tab Right", "^$@]"),
        ]
        let wrongKeys = wanted.filter { keys(menuItem($0.0, $0.1)) != $0.2 && !($0.2 == "@" && menuItem($0.0, $0.1)?.keyEquivalent == "") }.map { "\($0.1)=\(keys(menuItem($0.0, $0.1))) wanted \($0.2)" }
        report("File has Close All Documents (Opt+Cmd+W) and the two to the left and right (no key), Layout has Pin Tab (Opt+Cmd+P) and Move Tab Left and Right (Ctrl+Shift+Cmd+[ and ])",
               wrongKeys.isEmpty, "wrong=\(wrongKeys)")
        let fileTitles = (NSApp.mainMenu?.items.first { $0.title == "File" }?.submenu?.items ?? []).map(\.title)
        let layoutTitles = (NSApp.mainMenu?.items.first { $0.title == "Layout" }?.submenu?.items ?? []).map(\.title)
        report("the three Close All items follow Close Document, and the pin and move items follow Previous Editor Tab",
               fileTitles.firstIndex(of: "Close Document").map { Array(fileTitles[($0 + 1)...].prefix(3)) } == ["Close All Documents", "Close All Documents to the Left", "Close All Documents to the Right"]
                 && layoutTitles.firstIndex(of: "Previous Editor Tab").map { Array(layoutTitles[($0 + 1)...].prefix(3)) } == ["Pin Tab", "Move Tab Left", "Move Tab Right"],
               "file=\(fileTitles) layout=\(layoutTitles)")
        keyClash(report: report)

        // MARK: pin
        openAll(); await wait(0.4)
        report("eight kept tabs open in the order they were opened, none pinned", sameList(titles(), names) && pinnedTitles().isEmpty && selectedTitle() == "Notes.txt", "tabs=\(titles()) pinned=\(pinnedTitles())")
        select("Pricing.swift"); await wait(0.2)
        ed.pin(tab("Pricing.swift"))
        report("pinning a tab moves it to the front and keeps it selected", sameList(titles(), ["Pricing.swift", "Checkout.swift", "Cart.swift", "Payments.swift", "Refunds.swift", "Receipts.swift", "Taxes.swift", "Notes.txt"])
               && pinnedTitles() == ["Pricing.swift"] && selectedTitle() == "Pricing.swift", "tabs=\(titles()) pinned=\(pinnedTitles()) selected=\(selectedTitle())")
        ed.pin(tab("Notes.txt")); ed.pin(tab("Cart.swift")); await wait(0.2)
        report("each next pin goes to the end of the pinned block", sameList(titles().prefix(3).map { $0 }, ["Pricing.swift", "Notes.txt", "Cart.swift"]) && pinnedTitles() == ["Pricing.swift", "Notes.txt", "Cart.swift"]
               && sameList(Array(titles().dropFirst(3)), ["Checkout.swift", "Payments.swift", "Refunds.swift", "Receipts.swift", "Taxes.swift"]), "tabs=\(titles())")
        ed.unpin(tab("Notes.txt")); await wait(0.2)
        report("unpinning moves the tab to the front of the other tabs", sameList(titles(), ["Pricing.swift", "Cart.swift", "Notes.txt", "Checkout.swift", "Payments.swift", "Refunds.swift", "Receipts.swift", "Taxes.swift"])
               && pinnedTitles() == ["Pricing.swift", "Cart.swift"], "tabs=\(titles()) pinned=\(pinnedTitles())")
        ed.pin(tab("Notes.txt")); await wait(0.2)
        let state = AppModel.defaults
        let rememberedOpen = state.stringArray(forKey: EditorModel.Keys.openFiles) ?? []
        let rememberedPinned = state.stringArray(forKey: EditorModel.Keys.pinnedFiles) ?? []
        report("the open files and the pinned ones are remembered, pinned first", rememberedOpen == ed.docs.compactMap { $0.url?.path } && rememberedPinned == ed.docs.prefix(3).compactMap { $0.url?.path } && rememberedPinned.count == 3,
               "open=\(rememberedOpen.map { ($0 as NSString).lastPathComponent }) pinned=\(rememberedPinned.map { ($0 as NSString).lastPathComponent })")

        // MARK: preview tabs
        open("Draft.swift", preview: true); await wait(0.2)
        report("a preview tab opens at the end, after the unpinned tabs (italic: a preview)", titles().last == "Draft.swift" && tab("Draft.swift").isPreview && titles().count == 9, "tabs=\(titles())")
        open("Scratch.swift", preview: true); await wait(0.2)
        report("the next preview replaces the preview tab and no pinned tab", titles().count == 9 && !titles().contains("Draft.swift") && titles().last == "Scratch.swift" && pinnedTitles() == ["Pricing.swift", "Cart.swift", "Notes.txt"], "tabs=\(titles()) pinned=\(pinnedTitles())")
        ed.pin(tab("Scratch.swift")); await wait(0.2)
        report("pinning a preview tab keeps it (no longer a preview) and moves it into the pinned block", !tab("Scratch.swift").isPreview && pinnedTitles() == ["Pricing.swift", "Cart.swift", "Notes.txt", "Scratch.swift"] && titles().prefix(4).last == "Scratch.swift", "tabs=\(titles()) preview=\(tab("Scratch.swift").isPreview)")
        open("Draft.swift", preview: true); await wait(0.2)
        report("with a pinned tab that was a preview, the next preview is a new tab and the pinned one stays", titles().count == 10 && titles().last == "Draft.swift" && tab("Scratch.swift").isPreview == false && ed.isPinned(tab("Scratch.swift")), "tabs=\(titles())")
        open("Pricing.swift", preview: true); await wait(0.2)
        report("opening a pinned tab's file again as a preview leaves it pinned, kept and selected", ed.isPinned(tab("Pricing.swift")) && !tab("Pricing.swift").isPreview && selectedTitle() == "Pricing.swift" && titles().count == 10, "tabs=\(titles()) selected=\(selectedTitle())")
        ed.unpin(tab("Scratch.swift")); _ = ed.close(tab("Scratch.swift")); _ = ed.close(tab("Draft.swift")); await wait(0.2)
        report("back to eight tabs, three of them pinned", titles().count == 8 && pinnedTitles() == ["Pricing.swift", "Cart.swift", "Notes.txt"], "tabs=\(titles())")
        select("Payments.swift"); await wait(0.2)
        await shot(model, "editor-tabs-0-before-actions.png")

        // MARK: move
        func can(_ n: String, _ s: TabStep) -> Bool { ed.canMove(tab(n), s) }
        report("the first tab cannot move left, a pinned tab cannot move right past the pinned block, an unpinned one cannot move left into it",
               !can("Pricing.swift", .left) && can("Pricing.swift", .right) && can("Cart.swift", .right) && !can("Notes.txt", .right) && !can("Checkout.swift", .left) && can("Checkout.swift", .right) && !can("Taxes.swift", .right) && can("Taxes.swift", .left),
               "pricingL=\(can("Pricing.swift", .left)) pricingR=\(can("Pricing.swift", .right)) notesR=\(can("Notes.txt", .right)) checkoutL=\(can("Checkout.swift", .left)) taxesR=\(can("Taxes.swift", .right))")
        report("a move across the border is refused and changes nothing", !ed.move(tab("Notes.txt"), .right) && !ed.move(tab("Checkout.swift"), .left) && !ed.move(tab("Pricing.swift"), .left) && !ed.move(tab("Taxes.swift"), .right) && titles() == ["Pricing.swift", "Cart.swift", "Notes.txt", "Checkout.swift", "Payments.swift", "Refunds.swift", "Receipts.swift", "Taxes.swift"],
               "tabs=\(titles())")
        report("Move Left swaps a pinned tab with its pinned neighbour", ed.move(tab("Cart.swift"), .left) && titles().prefix(3).map { $0 } == ["Cart.swift", "Pricing.swift", "Notes.txt"] && pinnedTitles() == ["Cart.swift", "Pricing.swift", "Notes.txt"], "tabs=\(titles())")
        report("Move Right puts it back", ed.move(tab("Cart.swift"), .right) && titles().prefix(3).map { $0 } == ["Pricing.swift", "Cart.swift", "Notes.txt"], "tabs=\(titles())")
        let selectedBefore = ed.selectedID
        report("Move Left on an unpinned tab swaps it with the one before, and the open tab stays the open one", ed.move(tab("Payments.swift"), .left) && Array(titles().dropFirst(3)) == ["Payments.swift", "Checkout.swift", "Refunds.swift", "Receipts.swift", "Taxes.swift"] && ed.selectedID == selectedBefore && selectedTitle() == "Payments.swift" && pinnedTitles().count == 3,
               "tabs=\(titles()) selected=\(selectedTitle())")
        let revealed = ed.reveal
        report("a move asks the strip to scroll that tab into view", revealed?.id == tab("Payments.swift").id, "reveal=\(revealed != nil)")
        _ = ed.move(tab("Payments.swift"), .right); _ = ed.move(tab("Payments.swift"), .right)
        report("Move Right twice goes two places", Array(titles().dropFirst(3)) == ["Checkout.swift", "Refunds.swift", "Payments.swift", "Receipts.swift", "Taxes.swift"], "tabs=\(titles())")
        _ = ed.move(tab("Payments.swift"), .left)
        let order1 = ed.docs.compactMap { $0.url?.path }
        report("the new order is remembered", (state.stringArray(forKey: EditorModel.Keys.openFiles) ?? []) == order1, "open=\((state.stringArray(forKey: EditorModel.Keys.openFiles) ?? []).map { ($0 as NSString).lastPathComponent })")

        // MARK: the pin button, a real click
        // The tab strip is the 36 pt above the text view; the first tab is the pinned one at the left end, so a click that sweeps in from the left reaches its pin.
        let pricing = tab("Pricing.swift")
        select("Pricing.swift"); await wait(0.5)
        if let content = win.contentView, let scroll = textScroll(in: content) {
            let r = rect(scroll)
            let y = r.maxY + 1 + 18
            var x = r.minX + 4
            var found: CGFloat?
            while x < r.minX + 360 {
                let p = NSPoint(x: x, y: y)
                // A click on a push button (the SwiftUI ones are AppKit buttons) is waited for: the button's effect is read when it has happened, not after a fixed pause. A click on a tab only selects it.
                let onButton = content.hitTest(content.superview?.convert(p, from: nil) ?? p) is NSControl
                CheckClick.press(at: p, in: win)
                if onButton { await until(1) { !ed.isPinned(pricing) } } else { await wait(0.05) }
                if !ed.isPinned(pricing) { found = x - r.minX; break }
                x += 3
            }
            report("a real click on a pinned tab's pin unpins it, and does not close it", found != nil && ed.docs.contains(where: { $0 === pricing }) && !ed.isPinned(pricing),
                   "click at +\(found.map { "\(Int($0))" } ?? "none") pt, tabs=\(titles()), pinned=\(pinnedTitles())\(CheckClick.skew(of: win).map { ", " + $0 } ?? "")")
        } else {
            report("a real click on a pinned tab's pin unpins it, and does not close it", false, "no text view to place the strip by")
        }
        // Pricing is now the first of the unpinned tabs, right after the pinned block.
        report("the unpinned tab sits right after the pinned block", Array(titles().prefix(3)) == ["Cart.swift", "Notes.txt", "Pricing.swift"] && pinnedTitles() == ["Cart.swift", "Notes.txt"], "tabs=\(titles()) pinned=\(pinnedTitles())")
        ed.pin(pricing); _ = ed.move(pricing, .left); _ = ed.move(pricing, .left); await wait(0.2)
        report("pinned again and moved to the front, the three pinned tabs are as at the start", pinnedTitles() == ["Pricing.swift", "Cart.swift", "Notes.txt"] && titles().count == 8, "tabs=\(titles())")

        // MARK: close actions on tabs with nothing unsaved
        // tabs now: Pricing Cart Notes (pinned) | Checkout Payments Refunds Receipts Taxes
        select("Taxes.swift"); await wait(0.2)
        report("the tabs before the close actions", titles() == ["Pricing.swift", "Cart.swift", "Notes.txt", "Checkout.swift", "Payments.swift", "Refunds.swift", "Receipts.swift", "Taxes.swift"] && selectedTitle() == "Taxes.swift", "tabs=\(titles())")
        report("Close All to the Right of Refunds closes Receipts and Taxes and selects the tab acted on (the open one was closed)", ed.closeTabs(.toTheRight, around: tab("Refunds.swift")) && titles() == ["Pricing.swift", "Cart.swift", "Notes.txt", "Checkout.swift", "Payments.swift", "Refunds.swift"] && selectedTitle() == "Refunds.swift",
               "tabs=\(titles()) selected=\(selectedTitle())")
        select("Refunds.swift")
        report("Close All to the Left of Payments closes Checkout and keeps the three pinned tabs", ed.closeTabs(.toTheLeft, around: tab("Payments.swift")) && titles() == ["Pricing.swift", "Cart.swift", "Notes.txt", "Payments.swift", "Refunds.swift"] && selectedTitle() == "Refunds.swift",
               "tabs=\(titles()) selected=\(selectedTitle())")
        report("nothing to close: only pinned tabs to the left of Payments, nothing to the right of Refunds", !ed.canClose(.toTheLeft, around: tab("Payments.swift")) && !ed.canClose(.toTheRight, around: tab("Refunds.swift")) && ed.canClose(.all, around: tab("Notes.txt")) && ed.closeTabs(.toTheLeft, around: tab("Payments.swift")) && titles().count == 5,
               "left=\(ed.canClose(.toTheLeft, around: tab("Payments.swift"))) right=\(ed.canClose(.toTheRight, around: tab("Refunds.swift"))) tabs=\(titles())")
        report("Close All to the Right of a pinned tab closes every unpinned tab on its right and not the pinned one beside it", ed.closeTabs(.toTheRight, around: tab("Cart.swift")) && titles() == ["Pricing.swift", "Cart.swift", "Notes.txt"] && selectedTitle() == "Cart.swift",
               "tabs=\(titles()) selected=\(selectedTitle())")
        for n in ["Checkout.swift", "Payments.swift", "Refunds.swift", "Receipts.swift", "Taxes.swift"] { open(n) }
        await wait(0.3)
        report("the files opened again are new tabs after the pinned ones", titles() == ["Pricing.swift", "Cart.swift", "Notes.txt", "Checkout.swift", "Payments.swift", "Refunds.swift", "Receipts.swift", "Taxes.swift"] && selectedTitle() == "Taxes.swift", "tabs=\(titles())")
        report("Close All closes every unpinned tab and leaves the pinned ones, selecting the pinned tab nearest to the one that was open", ed.closeTabs(.all, around: tab("Payments.swift")) && titles() == ["Pricing.swift", "Cart.swift", "Notes.txt"] && selectedTitle() == "Notes.txt" && pinnedTitles().count == 3,
               "tabs=\(titles()) selected=\(selectedTitle())")
        let afterAll = AppModel.defaults
        report("the remembered open files are the three pinned ones", (afterAll.stringArray(forKey: EditorModel.Keys.openFiles) ?? []).map { ($0 as NSString).lastPathComponent } == ["Pricing.swift", "Cart.swift", "Notes.txt"] && (afterAll.stringArray(forKey: EditorModel.Keys.pinnedFiles) ?? []).count == 3,
               "open=\((afterAll.stringArray(forKey: EditorModel.Keys.openFiles) ?? []).map { ($0 as NSString).lastPathComponent })")
        await wait(0.3)
        await shot(model, "editor-tabs-1-after-close-all.png")

        // The menu items, found in the real menu bar and run: they act on the open tab.
        for n in ["Checkout.swift", "Payments.swift", "Refunds.swift", "Receipts.swift", "Taxes.swift"] { open(n) }
        select("Refunds.swift"); await wait(0.3)
        let ranRight = perform("File", "Close All Documents to the Right"); await wait(0.3)
        report("File > Close All Documents to the Right acts on the open tab", ranRight.ran && titles() == ["Pricing.swift", "Cart.swift", "Notes.txt", "Checkout.swift", "Payments.swift", "Refunds.swift"], "ran=\(ranRight.ran) enabled=\(ranRight.enabled) tabs=\(titles())")
        let ranLeft = perform("File", "Close All Documents to the Left"); await wait(0.3)
        report("File > Close All Documents to the Left acts on the open tab and keeps the pinned ones", ranLeft.ran && titles() == ["Pricing.swift", "Cart.swift", "Notes.txt", "Refunds.swift"], "ran=\(ranLeft.ran) enabled=\(ranLeft.enabled) tabs=\(titles())")
        let ranPin = perform("Layout", "Pin Tab"); await wait(0.3)
        report("Layout > Pin Tab pins the open tab", ranPin.ran && pinnedTitles() == ["Pricing.swift", "Cart.swift", "Notes.txt", "Refunds.swift"], "ran=\(ranPin.ran) enabled=\(ranPin.enabled) pinned=\(pinnedTitles())")
        let unpinTitled = perform("Layout", "Unpin Tab")
        let ranUnpin = unpinTitled.ran ? unpinTitled : perform("Layout", "Pin Tab"); await wait(0.3)
        report("the same item, run again, unpins it (Unpin Tab once the open tab is pinned)", ranUnpin.ran && pinnedTitles() == ["Pricing.swift", "Cart.swift", "Notes.txt"], "ran=\(ranUnpin.ran) enabled=\(ranUnpin.enabled) pinned=\(pinnedTitles())")
        open("Checkout.swift"); open("Payments.swift"); select("Checkout.swift"); await wait(0.3)
        let ranMove = perform("Layout", "Move Tab Right"); await wait(0.3)
        report("Layout > Move Tab Right moves the open tab one place", ranMove.ran && Array(titles().suffix(3)) == ["Refunds.swift", "Payments.swift", "Checkout.swift"] && selectedTitle() == "Checkout.swift", "ran=\(ranMove.ran) enabled=\(ranMove.enabled) tabs=\(titles())")
        let ranMoveLeft = perform("Layout", "Move Tab Left"); await wait(0.3)
        report("Layout > Move Tab Left moves it back", ranMoveLeft.ran && Array(titles().suffix(3)) == ["Refunds.swift", "Checkout.swift", "Payments.swift"], "ran=\(ranMoveLeft.ran) enabled=\(ranMoveLeft.enabled) tabs=\(titles())")
        let ranAll = perform("File", "Close All Documents"); await wait(0.3)
        report("File > Close All Documents closes all but the pinned tabs", ranAll.ran && titles() == ["Pricing.swift", "Cart.swift", "Notes.txt"], "ran=\(ranAll.ran) enabled=\(ranAll.enabled) tabs=\(titles())")

        // MARK: unsaved edits
        for n in ["Checkout.swift", "Payments.swift", "Refunds.swift"] { open(n) }
        // Pricing Cart Notes (pinned) | Checkout Payments Refunds
        tab("Payments.swift").text += "// edit"
        tab("Refunds.swift").text += "// edit"
        tab("Cart.swift").text += "// edit"
        select("Checkout.swift"); await wait(0.3)
        var asked: [String] = []
        var answers: [SaveChoice] = []
        ed.askToSave = { d in asked.append(d.title); return answers.isEmpty ? .cancel : answers.removeFirst() }
        asked = []; answers = [.cancel]
        let cancelled = ed.closeTabs(.all, around: tab("Checkout.swift"))
        report("Cancel on the first unsaved tab stops Close All: nothing is closed, only that tab was asked about, and the open tab is the one that was open",
               !cancelled && asked == ["Payments.swift"] && titles().count == 6 && selectedTitle() == "Checkout.swift", "result=\(cancelled) asked=\(asked) tabs=\(titles()) selected=\(selectedTitle())")
        asked = []; answers = [.discard, .cancel]
        let cancelledLater = ed.closeTabs(.all, around: tab("Checkout.swift"))
        report("Cancel on a later tab leaves every tab open, the earlier answer (Don't Save) included; both unsaved tabs were asked about, in the strip's order",
               !cancelledLater && asked == ["Payments.swift", "Refunds.swift"] && titles().count == 6 && tab("Payments.swift").isDirty && tab("Refunds.swift").isDirty, "result=\(cancelledLater) asked=\(asked) tabs=\(titles())")
        let diskBefore = (try? String(contentsOf: url("Refunds.swift"), encoding: .utf8)) ?? ""
        asked = []; answers = [.save, .discard]
        let done = ed.closeTabs(.all, around: tab("Checkout.swift"))
        let paymentsOnDisk = (try? String(contentsOf: url("Payments.swift"), encoding: .utf8)) ?? ""
        let refundsOnDisk = (try? String(contentsOf: url("Refunds.swift"), encoding: .utf8)) ?? ""
        report("Save writes the file and Don't Save does not; then every unpinned tab is closed and the pinned ones stay",
               done && asked == ["Payments.swift", "Refunds.swift"] && paymentsOnDisk.hasSuffix("// edit") && refundsOnDisk == diskBefore && !refundsOnDisk.contains("// edit") && titles() == ["Pricing.swift", "Cart.swift", "Notes.txt"],
               "result=\(done) asked=\(asked) tabs=\(titles()) paymentsSaved=\(paymentsOnDisk.hasSuffix("// edit")) refundsUnchanged=\(refundsOnDisk == diskBefore)")
        report("a pinned tab with unsaved edits is not closed and not asked about", tab("Cart.swift").isDirty && ed.isPinned(tab("Cart.swift")) && !asked.contains("Cart.swift"), "asked=\(asked) cartDirty=\(tab("Cart.swift").isDirty)")
        asked = []; answers = [.cancel]
        report("a single close of an unsaved tab still asks, and Cancel keeps it", !ed.close(tab("Cart.swift")) && asked == ["Cart.swift"] && titles().contains("Cart.swift"), "asked=\(asked) tabs=\(titles())")
        asked = []; answers = [.discard]
        report("and Don't Save closes it, pinned or not", ed.close(tab("Cart.swift")) && asked == ["Cart.swift"] && !titles().contains("Cart.swift") && pinnedTitles() == ["Pricing.swift", "Notes.txt"], "asked=\(asked) tabs=\(titles())")
        open("Cart.swift"); for n in ["Checkout.swift", "Payments.swift", "Refunds.swift"] { open(n) }
        tab("Refunds.swift").text += "// edit again"
        select("Payments.swift"); asked = []; answers = []
        let leftDone = ed.closeTabs(.toTheLeft, around: tab("Payments.swift"))
        report("Close All to the Left does not ask about an unsaved tab on the other side", leftDone && asked.isEmpty && !titles().contains("Checkout.swift") && titles().contains("Refunds.swift") && tab("Refunds.swift").isDirty, "asked=\(asked) tabs=\(titles())")
        if let r = ed.docs.first(where: { $0.title == "Refunds.swift" }) { r.text = r.savedText }
        ed.askToSave = saved.ask
        clearTabs()

        // MARK: the menu bar items are on only where they can act
        await wait(0.5)
        let sixOff = [("File", "Close All Documents"), ("File", "Close All Documents to the Left"), ("File", "Close All Documents to the Right"), ("Layout", "Pin Tab"), ("Layout", "Move Tab Left"), ("Layout", "Move Tab Right")]
        report("with no tab open, none of the six menu items is enabled", sixOff.allSatisfy { isEnabled($0.0, $0.1) == false }, "docs=\(ed.docs.count) enabled=\(sixOff.map { "\($0.1)=\(String(describing: isEnabled($0.0, $0.1)))" })")
        for n in ["Pricing.swift", "Cart.swift", "Checkout.swift", "Payments.swift", "Refunds.swift"] { open(n) }
        ed.pin(tab("Pricing.swift")); ed.pin(tab("Cart.swift"))
        select("Pricing.swift"); await wait(0.5)
        // Pricing Cart (pinned) | Checkout Payments Refunds, Pricing open
        func on(_ m: String, _ t: String) -> String { isEnabled(m, t).map { $0 ? "on" : "off" } ?? "missing" }
        let firstTab = "\(on("File", "Close All Documents")) \(on("File", "Close All Documents to the Left")) \(on("File", "Close All Documents to the Right")) \(on("Layout", "Move Tab Left")) \(on("Layout", "Move Tab Right"))"
        report("on the first (pinned) tab: Close All and to the Right are on, to the Left is off (nothing there), Move Left is off and Move Right is on", firstTab == "on off on off on", "got=\(firstTab)")
        select("Refunds.swift"); await wait(0.4)
        let lastTab = "\(on("File", "Close All Documents")) \(on("File", "Close All Documents to the Left")) \(on("File", "Close All Documents to the Right")) \(on("Layout", "Move Tab Left")) \(on("Layout", "Move Tab Right"))"
        report("on the last tab: to the Left is on, to the Right is off, Move Right is off", lastTab == "on on off on off", "got=\(lastTab)")
        select("Checkout.swift"); await wait(0.4)
        let afterPinned = "\(on("File", "Close All Documents to the Left")) \(on("Layout", "Move Tab Left")) \(on("Layout", "Move Tab Right"))"
        report("on the first unpinned tab: nothing but pinned tabs on its left, so to the Left and Move Left are off", afterPinned == "off off on", "got=\(afterPinned)")
        model.mode = .herdr; await wait(0.4)
        report("in another view none of the six is enabled (they act on the Editor's tabs)",
               [("File", "Close All Documents"), ("File", "Close All Documents to the Right"), ("Layout", "Pin Tab"), ("Layout", "Move Tab Right")].allSatisfy { isEnabled($0.0, $0.1) == false }, "mode=\(model.mode.rawValue)")
        model.mode = .editor; await wait(0.6)

        // MARK: the right-click menu of each tab
        select("Payments.swift"); await wait(0.6)
        // Pricing Cart (pinned) | Checkout Payments Refunds, Payments open
        let menus = tabMenus(in: win)
        let plain = menus.map { $0.lines.map { $0.replacingOccurrences(of: "(off) ", with: "") } }
        let pinnedHead = ["Close", "-", "Close All", "Close All to the Left", "Close All to the Right", "-", "Unpin Tab", "Move Left", "Move Right", "-", "Copy Path", "Copy Relative Path", "-", "Reveal in Explorer", "Reveal in Finder"]
        let wantedTitles = ["Unpin Tab", "Unpin Tab", "Pin Tab", "Pin Tab", "Pin Tab"].map { pin -> [String] in var h = pinnedHead; h[6] = pin; return h }
        report("a right click on each of the five tabs gives a menu with Close, Close All, Close All to the Left and Right, Pin Tab or Unpin Tab, Move Left and Right, then the copy and reveal items",
               menus.count == 5 && plain == wantedTitles, "menus=\(menus.count) first=\(menus.first?.lines ?? [])")
        // Close All, to the Left, to the Right, Move Left, Move Right
        func placeState(_ i: Int) -> String { i < menus.count ? [2, 3, 4, 7, 8].map { menus[i].lines[$0].hasPrefix("(off)") ? "off" : "on" }.joined(separator: " ") : "none" }
        report("the items are on or off as the tab's place says: Pricing (first, pinned) off for to the Left and Move Left; Cart (last pinned) off for to the Left and Move Right; Checkout (first unpinned) off for to the Left and Move Left; Payments all on; Refunds (last) off for to the Right and Move Right",
               (0..<5).map(placeState) == ["on off on off on", "on off on on off", "on off on off on", "on on on on on", "on on off on off"], "states=\((0..<5).map(placeState))")
        // The keys show on the open tab's menu only (Payments is open).
        let tabKeys: Set<String> = ["Close All", "Pin Tab", "Unpin Tab", "Move Left", "Move Right"]
        report("only the open tab's menu shows the keys of Close All, Pin Tab and Move Left and Right (as it does those of Copy Path)", menus.count == 5 && menus[3].keyed.filter { tabKeys.contains($0) } == ["Close All", "Pin Tab", "Move Left", "Move Right"] && [0, 1, 2, 4].allSatisfy { menus[$0].keyed.isEmpty }, "keyed=\(menus.map(\.keyed))")
        if menus.count == 5 {
            let moved = choose("Move Left", in: menus[3], win: win); await wait(0.3)
            report("Move Left in Payments' own menu moves it before Checkout", moved && Array(titles().suffix(3)) == ["Payments.swift", "Checkout.swift", "Refunds.swift"] && selectedTitle() == "Payments.swift", "tabs=\(titles())")
        } else { report("Move Left in Payments' own menu moves it before Checkout", false, "menus=\(menus.count)") }
        let again = tabMenus(in: win)
        if again.count == 5 {
            let closed = choose("Close All to the Left", in: again[4], win: win); await wait(0.3)
            report("Close All to the Left in Refunds' own menu closes the two unpinned tabs on its left and keeps the pinned ones", closed && titles() == ["Pricing.swift", "Cart.swift", "Refunds.swift"] && selectedTitle() == "Refunds.swift", "tabs=\(titles()) selected=\(selectedTitle())")
        } else { report("Close All to the Left in Refunds' own menu closes the two unpinned tabs on its left and keeps the pinned ones", false, "menus=\(again.count)") }
        let third = tabMenus(in: win)
        if third.count == 3 {
            let pinned = choose("Pin Tab", in: third[2], win: win); await wait(0.3)
            let after = tabMenus(in: win)
            report("Pin Tab in Refunds' own menu pins it, and its menu then says Unpin Tab", pinned && pinnedTitles() == ["Pricing.swift", "Cart.swift", "Refunds.swift"] && after.last?.lines.contains("Unpin Tab") == true, "pinned=\(pinnedTitles()) menu=\(after.last?.lines ?? [])")
        } else { report("Pin Tab in Refunds' own menu pins it, and its menu then says Unpin Tab", false, "menus=\(third.count)") }
        let last = tabMenus(in: win)
        if last.count == 3 {
            let ran = choose("Close All", in: last[0], win: win); await wait(0.3)
            report("with every tab pinned, Close All is off in the menu and closes nothing", !ran && last[0].lines.contains("(off) Close All") && titles() == ["Pricing.swift", "Cart.swift", "Refunds.swift"], "ran=\(ran) tabs=\(titles()) menu=\(last[0].lines)")
        } else { report("with every tab pinned, Close All is off in the menu and closes nothing", false, "menus=\(last.count)") }
        clearTabs()

        // MARK: the pins come back with the open files (a second Editor model reads what the first remembered)
        let suiteName = "dev.local.conn.tabs-check.\(UUID().uuidString)"
        if let suite = UserDefaults(suiteName: suiteName) {
            let a = EditorModel(defaults: suite)
            a.restoreSession()
            for n in ["Checkout.swift", "Cart.swift", "Pricing.swift", "Payments.swift", "Refunds.swift"] { a.open(url(n), quiet: true) }
            if let d = a.docs.first(where: { $0.title == "Payments.swift" }) { a.pin(d) }
            if let d = a.docs.first(where: { $0.title == "Pricing.swift" }) { a.pin(d) }
            if let d = a.docs.first(where: { $0.title == "Checkout.swift" }) { a.move(d, .right) }
            let want = a.docs.map(\.title), wantPinned = a.docs.filter { a.isPinned($0) }.map(\.title)
            let b = EditorModel(defaults: suite)
            b.restoreSession()
            report("a new Editor model restores the tabs in their order with the same ones pinned", b.docs.map(\.title) == want && b.docs.filter { b.isPinned($0) }.map(\.title) == wantPinned && wantPinned == ["Payments.swift", "Pricing.swift"],
                   "wanted=\(want) pinned=\(wantPinned) got=\(b.docs.map(\.title)) pinned=\(b.docs.filter { b.isPinned($0) }.map(\.title))")
            b.docs.forEach { _ = b.close($0) }
            let c = EditorModel(defaults: suite)
            c.restoreSession()
            report("once the tabs are closed nothing is restored and no pin is left behind", c.docs.isEmpty && (suite.stringArray(forKey: EditorModel.Keys.pinnedFiles) ?? []).isEmpty, "docs=\(c.docs.map(\.title)) pins=\(suite.stringArray(forKey: EditorModel.Keys.pinnedFiles) ?? [])")
            suite.removePersistentDomain(forName: suiteName)
        } else { report("a settings suite of the check's own", false, "none") }

        // MARK: pictures
        await pictures(model: model, ed: ed, win: win, root: root, wait: wait, open: { open($0, preview: $1) })
    }

    /// Pictures of the strip with a mix of pinned, kept, preview and unsaved tabs, light and dark, at three window widths.
    private static func pictures(model: AppModel, ed: EditorModel, win: NSWindow, root: URL, wait: Wait, open: (String, Bool) -> TextFile?) async {
        guard model.config.fixture, ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] != nil else { return }
        for d in ed.docs { _ = ed.close(d) }
        // Six files and the Draft preview: seven tabs, so the italic preview tab is on screen at the widest window and the strip scrolls only at the narrowest.
        for n in names.prefix(6) { _ = open(n, false) }
        if let d = ed.docs.first(where: { $0.title == "Pricing.swift" }) { ed.pin(d) }
        if let d = ed.docs.first(where: { $0.title == "Cart.swift" }) { ed.pin(d) }
        _ = open("Draft.swift", true)
        if let d = ed.docs.first(where: { $0.title == "Refunds.swift" }) { d.text += "// an unsaved edit" }
        if let d = ed.docs.first(where: { $0.title == "Payments.swift" }) { ed.selectedID = d.id }
        for appearance in [ColorScheme.light, ColorScheme.dark] {
            model.appearance = appearance
            for (w, h) in [(1900, 900), (1500, 900), (1000, 700)] {
                win.setContentSize(NSSize(width: w, height: h)); await wait(1.0)
                // The open tab is selected again after each resize, so it is the one the strip scrolls into view at the narrow width.
                if let other = ed.docs.first(where: { $0.title == "Checkout.swift" }), let d = ed.docs.first(where: { $0.title == "Payments.swift" }) {
                    ed.selectedID = other.id; await wait(0.3)
                    ed.selectedID = d.id; await wait(0.6)
                }
                await shot(model, "editor-tabs-2-mixed-\(appearance == .light ? "light" : "dark")-\(w).png")
            }
        }
        win.setContentSize(NSSize(width: 1500, height: 900)); await wait(0.5)
        for d in ed.docs where d.isDirty { d.text = d.savedText }
        for d in ed.docs { _ = ed.close(d) }
    }

    // MARK: two launches in a row

    /// What launch one leaves for launch two: where the files are, the tabs in order, which are pinned and which was open.
    struct Handoff: Codable { var dir: String; var order: [String]; var pinned: [String]; var selected: String }

    static func handoffURL() -> URL? { ProcessInfo.processInfo.environment["CONN_UI_CHECK_HANDOFF"].map { URL(fileURLWithPath: $0) } }

    /// Launch one: open six files, pin two, move one, and quit with the tabs open.
    static func writeLaunch(model: AppModel, report: Report, wait: Wait) async {
        let ed = model.editor
        guard model.config.fixture, let handoff = handoffURL(), let win = Capture.mainWindow() else { report("editor tabs (launch 1): a fixture launch, a hand-off file and a window", false, "missing"); return }
        let dir = handoff.deletingLastPathComponent().appendingPathComponent("tabs-files", isDirectory: true)
        let six = Array(names.prefix(6))
        do { try makeFiles(in: dir, six) } catch { report("editor tabs (launch 1): scratch files", false, "\(error)"); return }
        model.mode = .editor; win.setContentSize(NSSize(width: 1500, height: 900))
        for d in ed.docs { if d.isDirty { d.text = d.savedText }; _ = ed.close(d) }
        for n in six { ed.open(dir.appendingPathComponent(n), focus: .editor) }
        func tab(_ n: String) -> TextFile? { ed.docs.first { $0.title == n } }
        if let d = tab("Pricing.swift") { ed.pin(d) }
        if let d = tab("Checkout.swift") { ed.pin(d) }
        if let d = tab("Receipts.swift") { ed.move(d, .left) }
        if let d = tab("Payments.swift") { ed.selectedID = d.id }
        await wait(0.5)
        let order = ed.docs.compactMap { $0.url?.path }
        let pinned = ed.docs.filter { ed.isPinned($0) }.compactMap { $0.url?.path }
        let h = Handoff(dir: dir.path, order: order, pinned: pinned, selected: ed.current?.url?.path ?? "")
        let wrote = (try? JSONEncoder().encode(h)).flatMap { try? $0.write(to: handoff) } != nil
        let names = ed.docs.map(\.title)
        report("launch 1 left six tabs open, two pinned at the front, one moved", wrote && names == ["Pricing.swift", "Checkout.swift", "Cart.swift", "Payments.swift", "Receipts.swift", "Refunds.swift"] && pinned.count == 2,
               "tabs=\(names) pinned=\(pinned.map { ($0 as NSString).lastPathComponent }) wrote=\(wrote)")
        // The tabs stay open: this launch's settings are the next launch's start.
    }

    /// Launch two: the tabs were restored at launch. They are in the order launch one left, the same two are pinned, the three Close All actions keep them.
    static func readLaunch(model: AppModel, report: Report, wait: Wait) async {
        let ed = model.editor
        guard model.config.fixture, let handoff = handoffURL(), let data = try? Data(contentsOf: handoff), let h = try? JSONDecoder().decode(Handoff.self, from: data), let win = Capture.mainWindow() else {
            report("editor tabs (launch 2): a hand-off file from launch 1", false, "missing or unreadable"); return
        }
        model.mode = .editor; win.setContentSize(NSSize(width: 1500, height: 900)); await wait(0.6)
        let now = ed.docs.compactMap { $0.url?.path }
        let pinned = ed.docs.filter { ed.isPinned($0) }.compactMap { $0.url?.path }
        func base(_ p: [String]) -> [String] { p.map { ($0 as NSString).lastPathComponent } }
        report("launch 2 starts with the tabs in the order launch 1 left", now == h.order, "wanted=\(base(h.order)) got=\(base(now))")
        report("the same two tabs are pinned, at the front, and the rest are not", pinned == h.pinned && pinned == Array(now.prefix(2)) && pinned.count == 2, "wanted=\(base(h.pinned)) got=\(base(pinned))")
        let remembered = AppModel.defaults.stringArray(forKey: EditorModel.Keys.pinnedFiles) ?? []
        report("the settings hold the pinned paths, and nothing else about the tabs than the paths", remembered == h.pinned, "settings=\(base(remembered))")
        await shot(model, "editor-tabs-3-after-relaunch.png")
        if let first = ed.docs.first { ed.selectedID = first.id }
        let closed = ed.closeTabs(.all, around: ed.docs.first ?? TextFile())
        report("Close All after the relaunch closes the four unpinned tabs and keeps the pinned two", closed && ed.docs.compactMap { $0.url?.path } == h.pinned, "tabs=\(ed.docs.map(\.title))")
        for d in ed.docs { _ = ed.close(d) }
        report("after closing them the settings hold no open file and no pin", (AppModel.defaults.stringArray(forKey: EditorModel.Keys.openFiles) ?? []).isEmpty && (AppModel.defaults.stringArray(forKey: EditorModel.Keys.pinnedFiles) ?? []).isEmpty, "docs=\(ed.docs.count)")
    }
}
