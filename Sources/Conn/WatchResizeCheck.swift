// `--ui-check` steps for resizing a Watch column (README "Resizing a column"): the border between two columns is dragged with the mouse events a hand makes (a down, moves, an up, delivered
// to the window itself, so the strip over the border takes them above the pages exactly as it does for a person), a double click on it puts the columns back to equal widths, no column
// goes under the minimum, and the widths a person left are still there after the Editor view and the Herdr client view, another number of columns and back, every page reloaded, a window
// of another size, and a relaunch. The widths are read from the pages on screen (their frames), not from the model. Fixture only (the invented lite page); the hidden-column steps move the
// stand-in Herdr's agent state with its `fake.set_state`.
//
//   CONN_UI_CHECK_ONLY=watch-resize ./run.sh --fixture --ui-check            (also part of the full --ui-check)
//   CONN_UI_CHECK_ONLY=watch-resize-write CONN_UI_CHECK_HANDOFF=FILE ./run.sh --fixture --ui-check
//   CONN_UI_CHECK_ONLY=watch-resize-read  CONN_UI_CHECK_HANDOFF=FILE ./run.sh --fixture --ui-check
//       two launches in a row (a real relaunch: the first drags the borders of three columns and of two, the second reads the widths back from the settings and shows them)
import SwiftUI
import WebKit
import ConnCore

@MainActor
enum WatchResizeCheck {
    static let minimum = WatchModel.minimumColumnWidth

    private static func fake(_ model: AppModel, _ method: String, _ params: [String: Any]) -> Bool {
        guard let sock = UnixLineSocket(path: model.endpoint.socketPath) else { return false }
        defer { sock.close() }
        guard sock.writeLine(["id": "check", "method": method, "params": params]), let reply = sock.readJSON(timeout: 5) else { return false }
        return reply["error"] == nil
    }

    // MARK: what is on screen

    static func rect(_ v: NSView) -> NSRect { v.convert(v.bounds, to: nil) }

    /// The strips over the borders, left to right (there are none when the row scrolls, or Watch is off).
    static func strips(_ win: NSWindow) -> [WatchBorderNSView] {
        var out: [WatchBorderNSView] = []
        func walk(_ v: NSView) { if let s = v as? WatchBorderNSView { out.append(s) }; v.subviews.forEach(walk) }
        if let c = win.contentView { walk(c) }
        return out.sorted { rect($0).minX < rect($1).minX }
    }

    /// The width in points of each column's page on screen, left to right (0 for a column with no page).
    static func widths(_ model: AppModel) -> [Double] {
        model.watch.layout.slots.map { c in c.flatMap { model.watch.boxes[$0.id] }.map { Double(rect($0.webView).width) } ?? 0 }
    }

    /// The view the window gives a click at a point of the window.
    static func hit(_ p: NSPoint, in win: NSWindow) -> NSView? {
        guard let c = win.contentView else { return nil }
        return c.hitTest(c.superview?.convert(p, from: nil) ?? p)
    }

    /// What a click step adds to its line when the window server holds the window scaled, so a failure says whether that was so.
    private static func held(_ win: NSWindow) -> String { CheckClick.skew(of: win).map { ", " + $0 } ?? "" }

    // MARK: the mouse

    private static var eventNumber = 7000

    static func send(_ type: NSEvent.EventType, at p: NSPoint, clicks: Int = 1, in win: NSWindow) {
        eventNumber += 1
        if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                                      eventNumber: eventNumber, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1) { win.sendEvent(e) }
    }

    /// Whether a click on this view (or on what holds it) opens a menu: a pop-up button runs the menu's own event loop from the down, and a click that came and went leaves that menu open,
    /// waiting for the next click or Escape, so a check that clicked one by chance never came back (2026-11-28: a full `--ui-check` stood still for 12 minutes, main thread in
    /// `NSMenuTrackingSession` below `pressEvenWidths`, the sweep that looks for a button that is not there with one column: the pop-up beside it was under one of its clicks).
    static func opensMenu(_ view: NSView?) -> Bool {
        var v = view
        while let x = v { if x is NSPopUpButton { return true }; v = x.superview }
        return false
    }

    /// A click on a point of the window (`CheckClick`: the release is aimed through the window server's hold, without which every button away from the middle is missed while the display is
    /// asleep). A point over a pop-up button is not clicked (`opensMenu`).
    static func press(at p: NSPoint, in win: NSWindow) {
        if opensMenu(hit(p, in: win)) { return }
        CheckClick.press(at: p, in: win)
    }

    /// The buttons a click along a row of the window reaches, left to right, as AppKit's own hit test gives them (every point of the row, one apart; not a pop-up button, which no check clicks): each one's frame in the window and whether it is on.
    /// Found by the hit test and not by clicking, because a click only proves a button works where the button takes one, and that is not all of its frame on every screen (see `pressInside`).
    static func buttons(along y: CGFloat, from x0: CGFloat, to x1: CGFloat, in win: NSWindow) -> [(frame: NSRect, on: Bool)] {
        var seen: [ObjectIdentifier] = []
        var out: [(frame: NSRect, on: Bool)] = []
        var x = x0
        while x <= x1 {
            if let b = hit(NSPoint(x: x, y: y), in: win) as? NSButton, !(b is NSPopUpButton), !seen.contains(ObjectIdentifier(b)) { seen.append(ObjectIdentifier(b)); out.append((rect(b), b.isEnabled)) }
            x += 1
        }
        return out
    }

    /// A real click inside a button's frame that does something: clicks at points of the frame, from its lower left corner along each row and up, until `changed` says one did. The point, or nil.
    /// Not one point of the row: with the screen locked a SwiftUI button took a click only in part of its frame, a different part on a different screen (2026-11-28, ROADMAP L48; `press` has
    /// aimed the release through the window server's hold since 2026-12-18, and whether one point is enough again has not been tried on a Mac).
    static func pressInside(_ frame: NSRect, in win: NSWindow, wait: (Double) async -> Void, changed: () -> Bool) async -> NSPoint? {
        var y = frame.minY + 1
        while y < frame.maxY {
            var x = frame.minX + 1
            while x < frame.maxX {
                press(at: NSPoint(x: x, y: y), in: win); await wait(0.15)
                if changed() { return NSPoint(x: x, y: y) }
                x += 2
            }
            y += 1
        }
        return nil
    }

    /// What a drag of the border right of column `i` did to the strip: whether it was lit while held and after, and the strip's position before and after.
    struct Dragged { var found: Bool; var litDuring: Bool; var litAfter: Bool; var from: CGFloat; var to: CGFloat }

    /// Grab the border right of column `border` and move it `dx` points (right is positive) in steps, as a hand does, then let go.
    static func drag(_ border: Int, by dx: CGFloat, in win: NSWindow, wait: (Double) async -> Void) async -> Dragged {
        let all = strips(win)
        guard all.indices.contains(border) else { return Dragged(found: false, litDuring: false, litAfter: false, from: 0, to: 0) }
        let strip = all[border]
        let r = rect(strip)
        let p = NSPoint(x: r.midX, y: r.midY)
        send(.leftMouseDown, at: p, in: win)
        await wait(0.05)
        var lit = strip.isLit
        let steps = 8
        for k in 1...steps {
            send(.leftMouseDragged, at: NSPoint(x: p.x + dx * CGFloat(k) / CGFloat(steps), y: p.y), in: win)
            await wait(0.04)
            if k == steps / 2 { lit = lit && strip.isLit }
        }
        send(.leftMouseUp, at: NSPoint(x: p.x + dx, y: p.y), in: win)
        await wait(0.5)
        let after = strips(win)
        return Dragged(found: true, litDuring: lit, litAfter: strip.isLit, from: r.minX, to: after.indices.contains(border) ? rect(after[border]).minX : r.minX)
    }

    /// A double click on the border right of column `border`: down, up, down (second click), up.
    static func doubleClick(_ border: Int, in win: NSWindow, wait: (Double) async -> Void) async -> Bool {
        let all = strips(win)
        guard all.indices.contains(border) else { return false }
        let r = rect(all[border])
        let p = NSPoint(x: r.midX, y: r.midY)
        send(.leftMouseDown, at: p, clicks: 1, in: win); await wait(0.03); send(.leftMouseUp, at: p, clicks: 1, in: win); await wait(0.05)
        send(.leftMouseDown, at: p, clicks: 2, in: win); await wait(0.03); send(.leftMouseUp, at: p, clicks: 2, in: win)
        await wait(0.6)
        return true
    }

    static func fmt(_ w: [Double]) -> String { "[" + w.map { String(format: "%.1f", $0) }.joined(separator: ", ") + "]" }
    static func near(_ a: Double, _ b: Double, _ tol: Double = 2.0) -> Bool { abs(a - b) <= tol }
    static func same(_ a: [Double], _ b: [Double], _ tol: Double = 2.0) -> Bool { a.count == b.count && zip(a, b).allSatisfy { near($0, $1, tol) } }
    static func equal(_ w: [Double], _ tol: Double = 2.0) -> Bool { !w.isEmpty && (w.max() ?? 0) - (w.min() ?? 0) <= tol }
    static func sum(_ w: [Double]) -> Double { w.reduce(0, +) }
    /// What the settings hold for a count.
    static func settings() -> WatchWidths { WatchWidths.decode(AppModel.defaults.data(forKey: WatchModel.widthsKey)) }

    static func shot(_ name: String) async { await WatchFocusCheck.shot(name) }

    // MARK: the even-widths button and menu item

    private static func find<T: NSView>(_ type: T.Type, in root: NSView) -> T? {
        if let v = root as? T { return v }
        for s in root.subviews { if let v = find(type, in: s) { return v } }
        return nil
    }

    /// Whether a menu item is enabled once its menu has been brought up to date, as it is just before it is shown (SwiftUI sets the state then, which a check never causes by itself).
    static func menuEnabled(_ menu: String, _ title: String) -> Bool? {
        guard let sub = NSApp.mainMenu?.items.first(where: { $0.title == menu })?.submenu else { return nil }
        sub.delegate?.menuNeedsUpdate?(sub)
        sub.update()
        return sub.items.first { $0.title == title }?.isEnabled
    }

    /// Runs a menu item's action the way a click on it does; whether the item was enabled when it ran.
    static func menuRun(_ menu: String, _ title: String) -> (ran: Bool, enabled: Bool) {
        guard let sub = NSApp.mainMenu?.items.first(where: { $0.title == menu })?.submenu else { return (false, false) }
        sub.delegate?.menuNeedsUpdate?(sub)
        sub.update()
        guard let i = sub.items.firstIndex(where: { $0.title == title }) else { return (false, false) }
        let enabled = sub.items[i].isEnabled
        sub.performActionForItem(at: i)
        return (true, enabled)
    }

    /// A real click on the Watch bar's even-widths button: the button is the one the hit test finds just left of the columns control (a real segmented control, whose frame is the anchor), a
    /// click inside its frame that changes what `read` says is the click (`pressInside`), and a click on a button that is off (the columns are equal) is one click at its middle, which must change
    /// nothing. With one column there is no button there (the pop-up of the presets is, and a click on a pop-up button is never made: `press`). The distance in points from the control's left edge to
    /// where the click landed, or nil.
    static func pressEvenWidths(in win: NSWindow, wait: (Double) async -> Void, read: () -> Bool) async -> CGFloat? {
        guard let c = win.contentView, let picker = find(NSSegmentedControl.self, in: c) else { return nil }
        let r = rect(picker)
        guard let b = buttons(along: r.midY, from: r.minX - 30, to: r.minX - 10, in: win).first else { return nil }
        let before = read()
        if !b.on { press(at: NSPoint(x: b.frame.midX, y: b.frame.midY), in: win); await wait(0.15); return nil }
        guard let at = await pressInside(b.frame, in: win, wait: wait, changed: { read() != before }) else { return nil }
        return r.minX - at.x
    }

    private static func setUp(_ model: AppModel, _ win: NSWindow, count: Int, sessions: [String], wait: (Double) async -> Void) async {
        win.setContentSize(NSSize(width: 1500, height: 900))
        model.mode = .agent; model.showWeb = true; model.webTab = .reader
        model.watch.openAskTurnID = { _ in nil }
        model.setWatchCount(count); model.watchOn = true; await WatchFocusCheck.settle(model, wait: wait)
        model.watch.emptyColumns()
        for s in sessions.prefix(count) { model.watch.open(session: s) }
        await WatchFocusCheck.settle(model, wait: wait)
        await wait(0.4)
    }

    // MARK: one launch

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, let win = Capture.mainWindow(), let all = WatchSetupsCheck.pick(model) else { report("Watch resize: a fixture launch with a window and enough agents", false, "missing"); return }
        let saved = (count: model.watch.count, mode: model.mode, web: model.showWeb, tab: model.webTab, size: win.contentView?.frame.size ?? NSSize(width: 1500, height: 900))
        defer {
            model.watch.forgetWidths(); model.watchOn = false; model.watch.forgetEverything()
            model.setWatchCount(saved.count); model.mode = saved.mode; model.showWeb = saved.web; model.webTab = saved.tab
            win.setContentSize(saved.size)
        }
        let mine = [all[9], all[4], all[7], all[6]]
        model.watch.forgetEverything(); model.watch.forgetWidths()
        await setUp(model, win, count: 3, sessions: mine, wait: wait)
        guard model.watch.layout.sessions == Array(mine.prefix(3)) else { report("Watch resize: three columns showing three agents", false, "columns=\(WatchFocusCheck.tails(model.watch.layout.slots.map { $0?.session }))"); return }
        var narrowest = Double.infinity
        func look(_ w: [Double]) { narrowest = min(narrowest, w.min() ?? narrowest) }

        // 1. Nothing dragged yet: equal columns that fill the row; a strip over each border that takes the mouse above the pages.
        let w0 = widths(model); look(w0)
        let total = sum(w0)
        report("never resized: three equal columns that fill the row", w0.count == 3 && equal(w0, 1.5) && total > 900, "widths=\(fmt(w0)) total=\(String(format: "%.1f", total))")
        await shot("watch-resize-1-equal.png")
        let bars = strips(win)
        var grabs: [Bool] = []
        for s in bars {
            let r = rect(s)
            let onBorder = hit(NSPoint(x: r.midX, y: r.midY), in: win) === s
            let lowDown = hit(NSPoint(x: r.midX, y: r.minY + 60), in: win) === s
            let besideL = hit(NSPoint(x: r.minX - 6, y: r.midY), in: win) is WatchBorderNSView
            let besideR = hit(NSPoint(x: r.maxX + 6, y: r.midY), in: win) is WatchBorderNSView
            grabs.append(onBorder && lowDown && !besideL && !besideR)
        }
        report("a strip sits over each of the two borders, the whole height, and takes a click there above the pages (not beside it)", bars.count == 2 && grabs.allSatisfy { $0 }, "strips=\(bars.count) grabs=\(grabs) widths=\(bars.map { String(format: "%.0f", rect($0).width) })")

        // 2. A drag of the first border to the right (the room the second column can give is 115 points: 80 stays clear of the minimum).
        let d1 = await drag(0, by: 80, in: win, wait: wait)
        var a = widths(model); look(a)
        report("dragging the first border 80 points right widens the first column by 80 and narrows the second by 80; the third and the row stay as they were",
               d1.found && near(a[0], w0[0] + 80) && near(a[1], w0[1] - 80) && near(a[2], w0[2]) && near(sum(a), total), "before=\(fmt(w0)) after=\(fmt(a))")
        report("the border is lit while it is held, not after, and its strip followed it by 80 points", d1.litDuring && !d1.litAfter && near(Double(d1.to - d1.from), 80), "litDuring=\(d1.litDuring) litAfter=\(d1.litAfter) moved=\(d1.to - d1.from)")
        await shot("watch-resize-2-dragged-first-border.png")

        // 3. A drag of the second border leaves the first column as it was.
        let before3 = a
        let d2 = await drag(1, by: 60, in: win, wait: wait)
        a = widths(model); look(a)
        report("dragging the second border 60 points right widens the second column by 60 and narrows the third by 60; the first stays",
               d2.found && near(a[0], before3[0]) && near(a[1], before3[1] + 60) && near(a[2], before3[2] - 60) && near(sum(a), total), "before=\(fmt(before3)) after=\(fmt(a))")

        // 4. The minimum: a border dragged as far as it goes leaves the column beside it at the minimum, and never under.
        let pair01 = a[0] + a[1]
        _ = await drag(0, by: -3000, in: win, wait: wait)
        a = widths(model); look(a)
        report("the first border dragged far to the left stops with the first column at the minimum (\(Int(minimum)) points), the second takes the rest, the third stays",
               near(a[0], minimum) && near(a[1], pair01 - minimum) && near(sum(a), total), "widths=\(fmt(a))")
        let pair01b = a[0] + a[1]
        _ = await drag(0, by: 3000, in: win, wait: wait)
        a = widths(model); look(a)
        report("... and far to the right stops with the second column at the minimum, the first takes the rest", near(a[1], minimum) && near(a[0], pair01b - minimum) && near(sum(a), total), "widths=\(fmt(a))")
        await shot("watch-resize-3-minimum.png")
        let pair12 = a[1] + a[2]
        _ = await drag(1, by: 3000, in: win, wait: wait)
        a = widths(model); look(a)
        report("the second border dragged far to the right stops with the third column at the minimum and nothing else moves but the second", near(a[2], minimum) && near(a[1], pair12 - minimum) && near(sum(a), total), "widths=\(fmt(a))")

        // 5. A double click on a border: equal columns again, and the settings forget this count's widths.
        let kept = settings()
        report("the settings hold the widths of the three columns the person left", kept.isCustom(count: 3) && same(kept.widths(count: 3, available: total, minimum: minimum), a, 2.5), "isCustom=\(kept.isCustom(count: 3))")
        let did = await doubleClick(0, in: win, wait: wait)
        a = widths(model); look(a)
        report("a double click on a border puts the three columns back to equal widths and the settings forget them", did && equal(a, 1.5) && near(sum(a), total) && !settings().isCustom(count: 3), "widths=\(fmt(a)) custom=\(settings().isCustom(count: 3))")

        // 6. Widths again, then every move that has to keep them.
        _ = await drag(0, by: 70, in: win, wait: wait)
        _ = await drag(1, by: 50, in: win, wait: wait)
        let mineW = widths(model); look(mineW)
        report("two drags give three columns that are not equal and still add up to the row", !equal(mineW, 3) && near(sum(mineW), total) && settings().isCustom(count: 3), "widths=\(fmt(mineW))")
        func keeps(_ what: String, _ expect: [Double]) { let now = widths(model); look(now); report(what, same(now, expect, 2.5), "now=\(fmt(now)) expected=\(fmt(expect))") }

        model.mode = .editor; await wait(1.0)
        model.pressHerdrArea(); await WatchFocusCheck.settle(model, wait: wait)
        keeps("after the Editor view and back, the three columns have the widths the person left", mineW)
        model.mode = .herdr; await wait(1.0)
        model.pressHerdrArea(); await WatchFocusCheck.settle(model, wait: wait)
        keeps("after the Herdr client view and back, the same widths", mineW)

        // 7. Another number of columns and back: each count keeps its own widths, and a count never resized is equal.
        model.setWatchCount(2); await WatchFocusCheck.settle(model, wait: wait)
        let two0 = widths(model); look(two0)
        report("two columns, never resized, are equal and fill the row", two0.count == 2 && equal(two0, 1.5) && near(sum(two0), total + 1, 2.5), "widths=\(fmt(two0)) total=\(String(format: "%.1f", total))")
        _ = await drag(0, by: -70, in: win, wait: wait)
        let twoW = widths(model); look(twoW)
        report("a drag at two columns moves the one border by 70 points", near(twoW[0], two0[0] - 70) && near(twoW[1], two0[1] + 70), "widths=\(fmt(twoW))")
        model.setWatchCount(3); await WatchFocusCheck.settle(model, wait: wait)
        keeps("back at three columns, the three have the widths they were left with (the drag at two did not touch them)", mineW)
        model.setWatchCount(2); await WatchFocusCheck.settle(model, wait: wait)
        keeps("... and two columns have their own", twoW)
        model.setWatchCount(1); await WatchFocusCheck.settle(model, wait: wait)
        let one = widths(model); look(one)
        report("one column fills the row (no border to drag)", one.count == 1 && near(one[0], total + 2, 2.5) && strips(win).isEmpty, "widths=\(fmt(one)) strips=\(strips(win).count)")
        model.setWatchCount(4); await WatchFocusCheck.settle(model, wait: wait)
        let four = widths(model); look(four)
        let fits = (total + 2 - 3) >= 4 * minimum
        report("four columns, never resized: equal columns with three borders to drag when they fit, else every column at the minimum in a row that scrolls",
               four.count == 4 && (fits ? (equal(four, 1.5) && strips(win).count == 3) : (four.allSatisfy { near($0, minimum, 1.5) } && strips(win).isEmpty)), "fits=\(fits) widths=\(fmt(four)) strips=\(strips(win).count)")
        model.setWatchCount(3); await WatchFocusCheck.settle(model, wait: wait)
        keeps("... and back at three columns, the widths are still the ones the person left", mineW)

        // 8. A reload of every page.
        model.watch.reloadAll(); await WatchFocusCheck.settle(model, wait: wait)
        keeps("after every column's page is reloaded, the widths are the same", mineW)

        // 9. A window of another size keeps the proportions; one with no room for the minimum in every column scrolls and has nothing to drag.
        let shares = mineW.map { $0 / total }
        win.setContentSize(NSSize(width: 1380, height: 900)); await wait(1.0)
        let narrow = widths(model); look(narrow)
        let narrowTotal = sum(narrow)
        report("a narrower window keeps the proportions the person chose", same(narrow.map { $0 / narrowTotal }, shares, 0.01) && narrowTotal < total - 50 && narrow.allSatisfy { $0 >= minimum - 1 } && strips(win).count == 2,
               "widths=\(fmt(narrow)) shares=\(fmt(shares.map { $0 * 100 }))% strips=\(strips(win).count)")
        win.setContentSize(NSSize(width: 900, height: 900)); await wait(1.0)
        let tight = widths(model); look(tight)
        let area = Double(win.contentView?.frame.width ?? 0) - (model.sidebarVisible ? 251 : 0)
        report("a window with no room for the minimum in every column scrolls, every column at the minimum, with no border to drag", tight.allSatisfy { near($0, minimum, 1.5) } && strips(win).isEmpty, "area=\(Int(area)) widths=\(fmt(tight)) strips=\(strips(win).count)")
        win.setContentSize(NSSize(width: 1500, height: 900)); await wait(1.0)
        keeps("the window back at its size, the widths are the same", mineW)

        report("no column was narrower than the minimum at any step", narrowest >= minimum - 1.5, "narrowest=\(String(format: "%.1f", narrowest)) minimum=\(Int(minimum))")

        // 9b. The even-widths button in the Watch bar and Layout > Even Column Widths (the owner, 2026-11-27): the double click as a button, for the columns on screen. Both are off while the columns are
        // equal. The three columns are as left (`mineW`) and two columns have their own widths (`twoW`).
        let savedScheme = model.appearance
        defer { model.appearance = savedScheme }
        report("with the columns as the person left them, the even-widths button and Layout > Even Column Widths are on", model.watch.canEqualizeWidths && menuEnabled("Layout", "Even Column Widths") == true, "can=\(model.watch.canEqualizeWidths) menu=\(String(describing: menuEnabled("Layout", "Even Column Widths")))")
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            model.appearance = scheme; await wait(0.6)
            await shot("watch-even-1-uneven-\(scheme == .light ? "light" : "dark").png")
        }
        model.appearance = savedScheme
        let reach = await pressEvenWidths(in: win, wait: wait) { model.watch.canEqualizeWidths }
        a = widths(model); look(a)
        report("a real click on the even-widths button puts the three columns back to equal widths that fill the row, and the settings forget them",
               reach != nil && equal(a, 1.5) && near(sum(a), total) && !settings().isCustom(count: 3), "reach=\(reach.map { "\($0)" } ?? "nowhere") widths=\(fmt(a)) custom=\(settings().isCustom(count: 3))\(held(win))")
        report("... the button and the menu item are off now, and the two columns kept the widths they had (the button is for the columns on screen)",
               !model.watch.canEqualizeWidths && menuEnabled("Layout", "Even Column Widths") == false && settings().isCustom(count: 2) && settings().isUneven(count: 2), "can=\(model.watch.canEqualizeWidths) menu=\(String(describing: menuEnabled("Layout", "Even Column Widths"))) two=\(settings().isUneven(count: 2))")
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            model.appearance = scheme; await wait(0.6)
            await shot("watch-even-2-even-\(scheme == .light ? "light" : "dark").png")
        }
        model.appearance = savedScheme
        let again = await pressEvenWidths(in: win, wait: wait) { model.watch.canEqualizeWidths }
        a = widths(model); look(a)
        report("a click on the button while the columns are equal changes nothing", again == nil && equal(a, 1.5) && near(sum(a), total), "widths=\(fmt(a))")

        // The menu item does the same, and a window too narrow to show the whole bar keeps the button.
        _ = await drag(0, by: 60, in: win, wait: wait)
        a = widths(model); look(a)
        let ranMenu = menuRun("Layout", "Even Column Widths")
        await wait(0.5)
        a = widths(model); look(a)
        report("Layout > Even Column Widths, run while the columns are not equal, puts them back to equal widths", ranMenu.ran && ranMenu.enabled && equal(a, 1.5) && near(sum(a), total) && !settings().isCustom(count: 3), "enabled=\(ranMenu.enabled) widths=\(fmt(a))")
        let wasOff = menuRun("Layout", "Even Column Widths")
        report("... and run again with the columns equal it is off and does nothing", wasOff.ran && !wasOff.enabled && equal(widths(model), 1.5), "enabled=\(wasOff.enabled)")
        model.setWatchCount(2); await WatchFocusCheck.settle(model, wait: wait)
        keeps("two columns still have the widths they were left with", twoW)
        report("... and with them the button and the menu item are on for the two columns", model.watch.canEqualizeWidths && menuEnabled("Layout", "Even Column Widths") == true, "can=\(model.watch.canEqualizeWidths)")
        let two = await pressEvenWidths(in: win, wait: wait) { model.watch.canEqualizeWidths }
        a = widths(model); look(a)
        report("a click on the button at two columns puts the two columns back to equal widths", two != nil && equal(a, 1.5) && !settings().isCustom(count: 2), "widths=\(fmt(a))\(held(win))")
        model.setWatchCount(1); await WatchFocusCheck.settle(model, wait: wait)
        let oneAgain = await pressEvenWidths(in: win, wait: wait) { model.watch.canEqualizeWidths }
        report("with one column there is no border to move: the item is off and the bar has no button to click", !model.watch.canEqualizeWidths && menuEnabled("Layout", "Even Column Widths") == false && oneAgain == nil, "menu=\(String(describing: menuEnabled("Layout", "Even Column Widths")))")
        model.setWatchCount(3); await WatchFocusCheck.settle(model, wait: wait)
        model.watchOn = false; await wait(0.4)
        report("with Watch off the menu item is off", menuEnabled("Layout", "Even Column Widths") == false, "menu=\(String(describing: menuEnabled("Layout", "Even Column Widths")))")
        model.watchOn = true; await WatchFocusCheck.settle(model, wait: wait)
        _ = await drag(0, by: 40, in: win, wait: wait)
        win.setContentSize(NSSize(width: 1000, height: 900)); await wait(1.0)
        await shot("watch-even-3-narrow-window.png")
        win.setContentSize(NSSize(width: 1500, height: 900)); await wait(1.0)
        model.watch.forgetWidths(); await wait(0.5)

        // 10. The hidden column and its cue strip, at the narrowest.
        await hidden(model, win, mine: Array(mine.prefix(3)), wait: wait, report: report)
    }

    /// A hand moved along one row of the window, clicking every 2 points from `from` to `to` (left to right) until a click changes what `read` says; the x of that click, or nil. The SwiftUI buttons
    /// are not views of their own and the accessibility tree is not built for a window nobody inspects, so where a button is is found the way a hand finds it: by clicking.
    static func sweep(y: CGFloat, from: CGFloat, to: CGFloat, in win: NSWindow, wait: (Double) async -> Void, read: () -> String) async -> CGFloat? {
        var x = from
        while x <= to {
            let before = read()
            press(at: NSPoint(x: x, y: y), in: win); await wait(0.15)
            if read() != before { return x }
            x += 2
        }
        return nil
    }

    /// A hidden column (the eye button) with a cue (its turn ended while hidden), at the narrowest: its page stays blurred and its cue stays, a border beside it still drags, and a real click on
    /// every button at the column's right edge (the cue strip's Show, and the header's solo, eye and close buttons) still lands, a few points from the strip over the border.
    private static func hidden(_ model: AppModel, _ win: NSWindow, mine: [String], wait: (Double) async -> Void, report: (String, Bool, String) -> Void) async {
        guard model.endpoint.isStandIn, let agent = model.snapshot.prioritized.first(where: { $0.sessionID == mine[1] }) else { print("ui-check: SKIP the hidden column's strip with the borders (needs the stand-in Herdr)"); return }
        let first = agent.state
        model.watch.forgetWidths(); await wait(0.5)
        _ = fake(model, "fake.set_state", ["pane_id": agent.pane, "state": "idle"]); await wait(1.0)
        _ = model.watch.toggleHidden(column: 1)
        await WatchFocusCheck.settle(model, wait: wait)
        _ = fake(model, "fake.set_state", ["pane_id": agent.pane, "state": "working"]); await wait(0.8)
        _ = fake(model, "fake.set_state", ["pane_id": agent.pane, "state": "idle"])
        var t = 0.0
        while t < 9, model.watch.cue(model.watch.layout.slots[1]!) == nil { await wait(0.1); t += 0.1 }
        await wait(0.6)
        func column() -> WatchColumn? { model.watch.layout.slots[1] }
        func box() -> WebBox? { column().flatMap { model.watch.boxes[$0.id] } }
        func isHidden() -> Bool { column().map { model.watch.isHidden($0) } ?? false }
        func hasCue() -> Bool { column().map { model.watch.cue($0) == .finished } ?? false }
        let total = sum(widths(model))
        report("setup: the middle column is hidden and holds a cue, the columns are equal", isHidden() && hasCue() && equal(widths(model), 1.5), "widths=\(fmt(widths(model)))")
        await shot("watch-resize-4-hidden-column.png")

        // A border beside the hidden column drags, and the column stays hidden, blurred, with its cue.
        let before = widths(model)
        let d = await drag(1, by: 50, in: win, wait: wait)
        var w = widths(model)
        let blurred1 = await WatchFocusCheck.pageState(box()).blurred
        report("the border right of a hidden column drags, and the column stays hidden, blurred, with its cue", d.found && near(w[1], before[1] + 50) && near(w[2], before[2] - 50) && isHidden() && hasCue() && blurred1, "before=\(fmt(before)) after=\(fmt(w)) blurred=\(blurred1)")
        // The first border to the far right: the hidden middle column is at its minimum.
        _ = await drag(0, by: 3000, in: win, wait: wait)
        w = widths(model)
        let blurred = await WatchFocusCheck.pageState(box()).blurred
        report("the first border dragged far right leaves the hidden middle column at the minimum, still hidden with its cue and its page blurred", near(w[1], minimum) && isHidden() && hasCue() && blurred && near(sum(w), total), "widths=\(fmt(w)) blurred=\(blurred)")
        await shot("watch-resize-5-hidden-column-narrowest.png")

        // The cue strip's Show button: a real click on it, from where the strip's row is.
        guard let b = box() else { report("the hidden column has a page", false, "no box"); return }
        var r = rect(b.webView)
        let showX = await sweep(y: r.maxY + 14, from: r.maxX - 90, to: r.maxX - 3, in: win, wait: wait) { isHidden() ? "hidden" : "shown" }
        report("a click on Show in the narrowest hidden column's cue strip shows the column, and the button is at least 5 points clear of the border's strip", showX.map { r.maxX - $0 >= 5 && !isHidden() } ?? false, "x=\(showX.map { String(format: "%.0f", r.maxX - $0) } ?? "nowhere") points left of the border\(held(win))")
        await WatchFocusCheck.settle(model, wait: wait)
        if isHidden() { _ = model.watch.toggleHidden(column: 1); await WatchFocusCheck.settle(model, wait: wait) }

        // The header's buttons: solo, eye and close, the ones the hit test finds along the row; each clicked inside its frame, told apart by what the click did, and undone through the model before the next.
        r = box().map { rect($0.webView) } ?? r
        func signature() -> String { column().map { "open/\(model.watch.isHidden($0) ? "hidden" : "shown")/\(model.watch.isFocused(column: 1) ? "solo" : "-")" } ?? "closed" }
        let border = r.maxX
        var found: [String: (frame: NSRect, at: NSPoint)] = [:]
        for b in buttons(along: r.maxY + 16, from: border - 100, to: border - 1, in: win) where b.on {
            let was = signature()
            guard let at = await pressInside(b.frame, in: win, wait: wait, changed: { signature() != was }) else { continue }
            let now = signature()
            let kind = now == "closed" ? "close" : now.hasSuffix("solo") != was.hasSuffix("solo") ? "solo" : "eye"
            found[kind] = (b.frame, at)
            switch kind {
            case "close":
                model.watch.open(session: mine[1]); await WatchFocusCheck.settle(model, wait: wait)
                r = box().map { rect($0.webView) } ?? r
                if let c = column(), model.watch.isHidden(c) { _ = model.watch.toggleHidden(column: 1) }
            case "solo": _ = model.watch.focusColumn(1); await wait(0.3)
            default: _ = model.watch.toggleHidden(column: 1); await wait(0.3)
            }
        }
        func clear(_ k: String) -> Bool { found[k].map { border - $0.frame.maxX >= 5 } ?? false }
        let clicked = found.sorted { $0.key < $1.key }.map { "\($0.key) \(String(format: "%.0f", border - $0.value.frame.maxX))...\(String(format: "%.0f", border - $0.value.frame.minX)) pts left of the border, took a click \(String(format: "%.0f", border - $0.value.at.x)) left of it" }.joined(separator: "; ")
        report("a real click lands on the header's solo, eye and close buttons of the narrowest column, each at least 5 points clear of the border's strip (the buttons found by the hit test along the row, a click inside each one's frame)",
               found.count == 3 && clear("solo") && clear("eye") && clear("close"), clicked + held(win))
        report("the column is as it was after those clicks: shown, not alone, in its place, widths unchanged", column()?.session == mine[1] && !isHidden() && !model.watch.isFocused(column: 1) && near(sum(widths(model)), total, 2.5), "signature=\(signature()) widths=\(fmt(widths(model)))")
        await WatchFocusCheck.putBack(model, [(agent.pane, first)], wait: wait)
    }

    // MARK: two launches in a row

    /// What launch one leaves for launch two: the sessions and the shares of the row each column had, for three columns and for two.
    struct Handoff: Codable { var sessions: [String]; var three: [Double]; var two: [Double] }

    static func handoffURL() -> URL? { ProcessInfo.processInfo.environment["CONN_UI_CHECK_HANDOFF"].map { URL(fileURLWithPath: $0) } }

    /// Launch one: drag the borders of three columns and of two to widths that are not equal, then quit on three columns with them in the settings.
    static func writeLaunch(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, let url = handoffURL(), let win = Capture.mainWindow(), let all = WatchSetupsCheck.pick(model) else { report("Watch resize (launch 1): a fixture launch, a hand-off file and enough agents", false, "missing"); return }
        let mine = [all[9], all[4], all[7]]
        model.watch.forgetEverything(); model.watch.forgetWidths()
        await setUp(model, win, count: 2, sessions: mine, wait: wait)
        _ = await drag(0, by: -70, in: win, wait: wait)
        let two = widths(model)
        await setUp(model, win, count: 3, sessions: mine, wait: wait)
        _ = await drag(0, by: 60, in: win, wait: wait)
        _ = await drag(1, by: 40, in: win, wait: wait)
        let three = widths(model)
        let t3 = sum(three), t2 = sum(two)
        let h = Handoff(sessions: mine, three: three.map { $0 / t3 }, two: two.map { $0 / t2 })
        let wrote = (try? JSONEncoder().encode(h)).flatMap { try? $0.write(to: url) } != nil
        let s = settings()
        report("launch 1 left widths that are not equal for three columns and for two, in the settings (and none for four)",
               wrote && !equal(three, 3) && !equal(two, 3) && s.isCustom(count: 3) && s.isCustom(count: 2) && !s.isCustom(count: 4), "three=\(fmt(three)) two=\(fmt(two)) wrote=\(wrote)")
        model.watchOn = false
        // Quit on three columns with the widths kept: this launch's settings are the next launch's start.
    }

    /// Launch two: the settings hold what launch one left. Watch turned on shows three columns as wide as the person left them, two columns the same.
    static func readLaunch(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, let url = handoffURL(), let data = try? Data(contentsOf: url), let h = try? JSONDecoder().decode(Handoff.self, from: data), let win = Capture.mainWindow() else {
            report("Watch resize (launch 2): a hand-off file from launch 1", false, "missing or unreadable"); return
        }
        win.setContentSize(NSSize(width: 1500, height: 900))
        model.mode = .agent; model.showWeb = true; model.webTab = .reader
        model.watch.openAskTurnID = { _ in nil }
        defer { model.watch.forgetWidths(); model.watchOn = false; model.watch.forgetEverything() }
        let s = settings()
        report("launch 2 starts with the widths launch 1 left in the settings (three columns and two, none for four), before Watch is turned on",
               s.isCustom(count: 3) && s.isCustom(count: 2) && !s.isCustom(count: 4) && model.watch.count == 3, "three=\(s.isCustom(count: 3)) two=\(s.isCustom(count: 2)) four=\(s.isCustom(count: 4)) count=\(model.watch.count)")
        model.watchOn = true; await WatchFocusCheck.settle(model, wait: wait)
        await wait(0.5)
        var w = widths(model)
        var total = sum(w)
        report("Watch turned on shows three columns as wide as they were left (the same shares of the row)", w.count == 3 && same(w.map { $0 / total }, h.three, 0.005) && !equal(w, 3) && strips(win).count == 2, "widths=\(fmt(w)) shares=\(fmt(w.map { $0 / total * 100 }))% expected=\(fmt(h.three.map { $0 * 100 }))%")
        await shot("watch-resize-6-after-relaunch.png")
        model.setWatchCount(2); await WatchFocusCheck.settle(model, wait: wait)
        w = widths(model); total = sum(w)
        report("two columns show the widths launch 1 left for two", w.count == 2 && same(w.map { $0 / total }, h.two, 0.005) && !equal(w, 3), "widths=\(fmt(w)) expected=\(fmt(h.two.map { $0 * 100 }))%")
        model.setWatchCount(4); await WatchFocusCheck.settle(model, wait: wait)
        w = widths(model)
        report("four columns, which were never dragged, are equal", w.count == 4 && (equal(w, 1.5) || w.allSatisfy { near($0, minimum, 1.5) }), "widths=\(fmt(w))")
        model.setWatchCount(3); await WatchFocusCheck.settle(model, wait: wait)
        let doubled = await doubleClick(0, in: win, wait: wait)
        w = widths(model)
        report("a double click after a relaunch puts the three columns back to equal widths", doubled && equal(w, 1.5) && !settings().isCustom(count: 3) && settings().isCustom(count: 2), "widths=\(fmt(w))")
    }
}
