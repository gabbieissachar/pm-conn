// `--ui-check` steps for the width of a Watch column that is on its own (README "Watch focus", "Only this column"; the owner, 2026-11-27, answered "A"): the column the target button keeps is twice as wide as
// each of the others, which share the rest equally, and showing the others again gives the widths the person chose back exactly. The widths are read from the pages' frames on screen, not from the model.
//
//   CONN_UI_CHECK_ONLY=watch-solo-wider ./run.sh --fixture --ui-check            (also part of the full --ui-check)
//   CONN_UI_CHECK_ONLY=watch-solo-wider-write CONN_UI_CHECK_HANDOFF=FILE ./run.sh --fixture --ui-check
//   CONN_UI_CHECK_ONLY=watch-solo-wider-read  CONN_UI_CHECK_HANDOFF=FILE ./run.sh --fixture --ui-check
//       two launches in a row (a real relaunch: the first drags the borders, puts a column on its own and quits; the second finds it wide, and the widths the person chose behind it)
import SwiftUI
import ConnCore

@MainActor
enum WatchSoloWiderCheck {
    static let minimum = WatchModel.minimumColumnWidth
    private static func shot(_ name: String) async { await WatchFocusCheck.shot(name) }

    private static func setUp(_ model: AppModel, _ win: NSWindow, count: Int, sessions: [String], width: CGFloat = 1500, wait: (Double) async -> Void) async {
        win.setContentSize(NSSize(width: width, height: 900))
        model.mode = .agent; model.showWeb = true; model.webTab = .reader
        model.watch.openAskTurnID = { _ in nil }
        model.setWatchCount(count); model.watchOn = true; await WatchFocusCheck.settle(model, wait: wait)
        model.watch.emptyColumns()
        for s in sessions.prefix(count) { model.watch.open(session: s) }
        await WatchFocusCheck.settle(model, wait: wait)
        await wait(0.4)
    }

    /// What the rule gives for `count` columns with `index` alone, in the row these pages share.
    private static func expected(_ model: AppModel, count: Int, index: Int) -> [Double] {
        WatchWidths.alone(count: count, index: index, available: WatchResizeCheck.sum(WatchResizeCheck.widths(model)), minimum: minimum)
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.endpoint.isStandIn, let win = Capture.mainWindow(), let all = WatchSetupsCheck.pick(model) else { print("ui-check: SKIP the width of a Watch column on its own (needs the stand-in Herdr and a window)"); return }
        let saved = (count: model.watch.count, mode: model.mode, web: model.showWeb, tab: model.webTab, size: win.contentView?.frame.size ?? NSSize(width: 1500, height: 900), appearance: model.appearance)
        defer {
            model.watch.forgetWidths(); model.watchOn = false; model.watch.forgetEverything()
            model.setWatchCount(saved.count); model.mode = saved.mode; model.showWeb = saved.web; model.webTab = saved.tab; model.appearance = saved.appearance
            win.setContentSize(saved.size)
        }
        let mine = [all[9], all[4], all[7], all[6]]
        let W = WatchResizeCheck.self
        func column(_ i: Int) -> WatchColumn? { model.watch.layout.slots[i] }
        func hiddenState() -> [Bool] { (0..<model.watch.layout.slots.count).map { i in column(i).map { model.watch.isHidden($0) } ?? false } }
        func w() -> [Double] { W.widths(model) }
        func pretty(_ x: [Double]) -> String { W.fmt(x) }
        model.watch.forgetEverything(); model.watch.forgetWidths()

        // 1. Three equal columns: the middle one on its own is half the row, the others a quarter each.
        await setUp(model, win, count: 3, sessions: mine, wait: wait)
        guard model.watch.layout.sessions == Array(mine.prefix(3)) else { report("Watch solo width: three columns showing three agents", false, "columns=\(WatchFocusCheck.tails(model.watch.layout.slots.map { $0?.session }))"); return }
        let even = w(); let total = W.sum(even)
        report("setup: three equal columns that fill the row, a strip over each of the two borders", even.count == 3 && W.equal(even, 1.5) && W.strips(win).count == 2, "widths=\(pretty(even)) strips=\(W.strips(win).count)")
        _ = model.watch.focusColumn(1)
        await WatchFocusCheck.settle(model, wait: wait)
        let a1 = w()
        report("the middle column on its own is twice as wide as each of the other two, which are equal; together they fill the row",
               hiddenState() == [true, false, true] && W.near(a1[1], 2 * a1[0], 3) && W.near(a1[0], a1[2], 1.5) && W.near(W.sum(a1), total, 1.5) && W.same(a1, [total / 4, total / 2, total / 4], 3), "widths=\(pretty(a1)) row=\(String(format: "%.1f", total))")
        report("no border to drag while a column is on its own (a drag would change what the person chose without showing it)", W.strips(win).isEmpty, "strips=\(W.strips(win).count)")
        await shot("watch-solo-wider-1-middle-light.png")
        model.appearance = .dark; await wait(0.8)
        await shot("watch-solo-wider-1-middle-dark.png")
        model.appearance = saved.appearance; await wait(0.5)
        _ = model.watch.focusColumn(0); await WatchFocusCheck.settle(model, wait: wait)
        let a1b = w()
        report("the target button on the first column moves it: the first is twice as wide, the others equal", hiddenState() == [false, true, true] && W.same(a1b, [total / 2, total / 4, total / 4], 3), "widths=\(pretty(a1b))")
        _ = model.watch.focusColumn(0); await WatchFocusCheck.settle(model, wait: wait)
        let a1c = w()
        report("pressed again, the others come back and the three columns are equal again, with their borders", hiddenState() == [false, false, false] && W.equal(a1c, 1.5) && W.near(W.sum(a1c), total, 1.5) && W.strips(win).count == 2, "widths=\(pretty(a1c)) strips=\(W.strips(win).count)")

        // 2. Widths the person chose: not touched, and back exactly.
        _ = await WatchResizeCheck.drag(0, by: 70, in: win, wait: wait)
        _ = await WatchResizeCheck.drag(1, by: 50, in: win, wait: wait)
        let mineW = w(); let kept = W.settings()
        report("two drags give three columns that are not equal, kept in the settings", !W.equal(mineW, 3) && kept.isCustom(count: 3), "widths=\(pretty(mineW))")
        _ = model.watch.focusColumn(2); await WatchFocusCheck.settle(model, wait: wait)
        let a2 = w()
        report("the last column on its own is twice as wide as each of the others whatever widths the person chose, and the settings are as they were",
               hiddenState() == [true, true, false] && W.same(a2, [total / 4, total / 4, total / 2], 3) && W.settings() == kept, "widths=\(pretty(a2)) settingsSame=\(W.settings() == kept)")
        // The even-widths button and Layout > Even Column Widths (072a) are for the widths the person chose, which are not what is on screen now: off, and running the item changes nothing.
        let evenOff = !model.watch.canEqualizeWidths && W.menuEnabled("Layout", "Even Column Widths") == false
        _ = W.menuRun("Layout", "Even Column Widths")
        report("while a column is on its own the even-widths button and Layout > Even Column Widths are off, and running the item leaves the widths the person chose in the settings", evenOff && W.settings() == kept, "off=\(evenOff) settingsSame=\(W.settings() == kept)")
        _ = model.watch.focusColumn(2); await WatchFocusCheck.settle(model, wait: wait)
        let back = w()
        report("... and with the others shown again they are on again, for the widths the person chose", model.watch.canEqualizeWidths && W.menuEnabled("Layout", "Even Column Widths") == true, "can=\(model.watch.canEqualizeWidths)")
        report("pressed again, the widths the person chose are back exactly, and so are the borders", W.same(back, mineW, 1.5) && W.strips(win).count == 2 && W.settings() == kept, "now=\(pretty(back)) expected=\(pretty(mineW))")

        // 3. It follows the state, not the button: the others hidden one by one with their eye buttons.
        _ = model.watch.toggleHidden(column: 0); await WatchFocusCheck.settle(model, wait: wait)
        let oneHidden = w()
        report("one column hidden by its eye button is not a column on its own: the widths are the ones the person chose", W.same(oneHidden, mineW, 1.5) && !model.watch.isFocused(column: 1), "widths=\(pretty(oneHidden))")
        _ = model.watch.toggleHidden(column: 2); await WatchFocusCheck.settle(model, wait: wait)
        let byHand = w()
        report("with the other two hidden by their eye buttons the middle column is on its own and is wide", model.watch.isFocused(column: 1) && W.same(byHand, [total / 4, total / 2, total / 4], 3), "widths=\(pretty(byHand))")
        _ = model.watch.toggleHidden(column: 0); await WatchFocusCheck.settle(model, wait: wait)
        let shownAgain = w()
        report("showing one of them again gives the person's widths back", !model.watch.isFocused(column: 1) && W.same(shownAgain, mineW, 1.5), "widths=\(pretty(shownAgain))")
        _ = model.watch.toggleHidden(column: 2); await WatchFocusCheck.settle(model, wait: wait)

        // 4. A column closed or replaced while another is on its own.
        _ = model.watch.focusColumn(1); await WatchFocusCheck.settle(model, wait: wait)
        model.watch.close(column: 2); await WatchFocusCheck.settle(model, wait: wait)
        // A free column has no page to measure, so the widths come from the model here; the middle column's page is measured against them.
        let afterClose = model.watch.columnWidths(available: total)
        report("with the third column closed (a free column) the middle one is still on its own: twice as wide as each of the others, the free one counting as one",
               model.watch.isFocused(column: 1) && W.same(afterClose, [total / 4, total / 2, total / 4], 3) && W.near(w()[1], afterClose[1], 1.5), "widths=\(pretty(afterClose)) page=\(pretty(w())) hidden=\(hiddenState())")
        model.watch.close(column: 0); await WatchFocusCheck.settle(model, wait: wait)
        let onlyOne = w()
        let ownWidths = model.watch.columnWidths(available: total)
        report("with the other columns closed there is no other column to hide: the one that is left is not on its own, and the widths are the person's own again", !model.watch.isFocused(column: 1) && W.same(ownWidths, mineW, 1.5) && W.near(onlyOne[1], mineW[1], 1.5), "widths=\(pretty(ownWidths)) page=\(pretty(onlyOne))")
        model.watch.forgetEverything(); model.watch.forgetWidths()

        // 5. Two columns and four, and a wider window.
        await setUp(model, win, count: 2, sessions: mine, wait: wait)
        let two = w(); let t2 = W.sum(two)
        _ = model.watch.focusColumn(0); await WatchFocusCheck.settle(model, wait: wait)
        let a5 = w()
        report("two columns: the one on its own is two thirds of the row, the other a third", W.same(a5, [t2 * 2 / 3, t2 / 3], 3) && W.strips(win).isEmpty, "widths=\(pretty(a5)) row=\(String(format: "%.1f", t2))")
        _ = model.watch.focusColumn(0); await WatchFocusCheck.settle(model, wait: wait)
        model.watch.forgetEverything(); model.watch.forgetWidths()

        await setUp(model, win, count: 4, sessions: mine, wait: wait)
        let four = w(); let t4 = W.sum(four)
        _ = model.watch.focusColumn(2); await WatchFocusCheck.settle(model, wait: wait)
        let a6 = w()
        let rule6 = expected(model, count: 4, index: 2)
        report("four columns in this window: a fifth of the row is under the minimum, so the three others take the minimum and the column on its own the rest", W.same(a6, rule6, 3) && a6.enumerated().allSatisfy { $0.offset == 2 || W.near($0.element, minimum, 1.5) } && W.near(W.sum(a6), t4, 1.5), "widths=\(pretty(a6)) rule=\(pretty(rule6))")
        await shot("watch-solo-wider-2-four-columns.png")
        _ = model.watch.focusColumn(2); await WatchFocusCheck.settle(model, wait: wait)
        model.watch.forgetEverything(); model.watch.forgetWidths()

        await setUp(model, win, count: 4, sessions: mine, width: 1900, wait: wait)
        _ = model.watch.focusColumn(0); await WatchFocusCheck.settle(model, wait: wait)
        let a7 = w(); let t7 = W.sum(a7)
        report("four columns in a 1900 point window: the first is twice as wide as each of the other three", W.same(a7, [t7 * 2 / 5, t7 / 5, t7 / 5, t7 / 5], 3) && a7.dropFirst().allSatisfy { $0 >= minimum - 1.5 }, "widths=\(pretty(a7))")
        await shot("watch-solo-wider-3-four-columns-wide-window.png")
        _ = model.watch.focusColumn(0); await WatchFocusCheck.settle(model, wait: wait)
        model.watch.forgetEverything(); model.watch.forgetWidths()

        // 6. A window with no room for the minimum in every column: nothing to give, the row scrolls as before.
        await setUp(model, win, count: 3, sessions: mine, width: 900, wait: wait)
        _ = model.watch.focusColumn(1); await WatchFocusCheck.settle(model, wait: wait)
        let a8 = w()
        report("a window with no room for the minimum in every column: each column is the minimum and the row scrolls, with the column on its own or not", a8.allSatisfy { W.near($0, minimum, 1.5) } && W.strips(win).isEmpty, "widths=\(pretty(a8))")
        _ = model.watch.focusColumn(1); await WatchFocusCheck.settle(model, wait: wait)
        win.setContentSize(NSSize(width: 1500, height: 900)); await wait(0.6)

        // 7. Leaving Watch and coming back, and every page reloaded, with a column on its own.
        await setUp(model, win, count: 3, sessions: mine, wait: wait)
        _ = model.watch.focusColumn(1); await WatchFocusCheck.settle(model, wait: wait)
        let before = w()
        model.mode = .editor; await wait(1.0)
        model.pressHerdrArea(); await WatchFocusCheck.settle(model, wait: wait)
        let viaEditor = w()
        report("after the Editor view and back the column is still on its own and wide", model.watch.isFocused(column: 1) && W.same(viaEditor, before, 1.5), "now=\(pretty(viaEditor)) before=\(pretty(before))")
        model.watch.reloadAll(); await WatchFocusCheck.settle(model, wait: wait)
        let viaReload = w()
        report("after every page is reloaded it is the same", W.same(viaReload, before, 1.5), "now=\(pretty(viaReload))")
        _ = model.watch.focusColumn(1); await WatchFocusCheck.settle(model, wait: wait)
    }

    // MARK: two launches in a row

    /// What launch one leaves for launch two: the sessions, the shares the person chose, and which column was on its own.
    struct Handoff: Codable { var sessions: [String]; var shares: [Double]; var alone: Int }

    static func handoffURL() -> URL? { ProcessInfo.processInfo.environment["CONN_UI_CHECK_HANDOFF"].map { URL(fileURLWithPath: $0) } }

    /// Launch one: drag the borders of three columns to widths that are not equal, put the middle column on its own, and quit like that.
    static func writeLaunch(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, let url = handoffURL(), let win = Capture.mainWindow(), let all = WatchSetupsCheck.pick(model) else { report("Watch solo width (launch 1): a fixture launch, a hand-off file and enough agents", false, "missing"); return }
        let W = WatchResizeCheck.self
        let mine = [all[9], all[4], all[7]]
        model.watch.forgetEverything(); model.watch.forgetWidths()
        await setUp(model, win, count: 3, sessions: mine, wait: wait)
        _ = await WatchResizeCheck.drag(0, by: 60, in: win, wait: wait)
        _ = await WatchResizeCheck.drag(1, by: 40, in: win, wait: wait)
        let chosen = W.widths(model); let total = W.sum(chosen)
        _ = model.watch.focusColumn(1); await WatchFocusCheck.settle(model, wait: wait)
        let wide = W.widths(model)
        let h = Handoff(sessions: mine, shares: chosen.map { $0 / total }, alone: 1)
        let wrote = (try? JSONEncoder().encode(h)).flatMap { try? $0.write(to: url) } != nil
        report("launch 1 left widths that are not equal in the settings, and the middle column on its own and wide (hidden ids kept)",
               wrote && !W.equal(chosen, 3) && W.settings().isCustom(count: 3) && model.watch.isFocused(column: 1) && W.same(wide, [total / 4, total / 2, total / 4], 3),
               "chosen=\(W.fmt(chosen)) wide=\(W.fmt(wide)) wrote=\(wrote)")
        model.watchOn = false
        // Quit with the middle column on its own: this launch's settings are the next launch's start.
    }

    /// Launch two: the settings hold the shares and the hidden ids launch one left. Watch turned on shows the middle column wide; showing the others gives the shares back.
    static func readLaunch(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, let url = handoffURL(), let data = try? Data(contentsOf: url), let h = try? JSONDecoder().decode(Handoff.self, from: data), let win = Capture.mainWindow() else {
            report("Watch solo width (launch 2): a hand-off file from launch 1", false, "missing or unreadable"); return
        }
        let W = WatchResizeCheck.self
        win.setContentSize(NSSize(width: 1500, height: 900))
        model.mode = .agent; model.showWeb = true; model.webTab = .reader
        model.watch.openAskTurnID = { _ in nil }
        defer { model.watch.forgetWidths(); model.watchOn = false; model.watch.forgetEverything() }
        report("launch 2 starts with the shares launch 1 left, and the two other sessions hidden, before Watch is turned on",
               W.settings().isCustom(count: 3) && h.sessions.indices.allSatisfy { $0 == h.alone || model.watch.attention.isHidden(h.sessions[$0]) } && !model.watch.attention.isHidden(h.sessions[h.alone]), "shares=\(W.settings().isCustom(count: 3))")
        model.watchOn = true; await WatchFocusCheck.settle(model, wait: wait)
        await wait(0.5)
        let wide = W.widths(model); let total = W.sum(wide)
        report("Watch turned on shows the middle column on its own, twice as wide as each of the others, with no border to drag",
               model.watch.layout.sessions == h.sessions && model.watch.isFocused(column: h.alone) && W.same(wide, [total / 4, total / 2, total / 4], 3) && W.strips(win).isEmpty, "widths=\(W.fmt(wide))")
        await shot("watch-solo-wider-4-after-relaunch.png")
        _ = model.watch.focusColumn(h.alone); await WatchFocusCheck.settle(model, wait: wait)
        let back = W.widths(model); let t2 = W.sum(back)
        report("pressing the button again shows the others and gives the widths launch 1 chose back, with their borders", !model.watch.isFocused(column: h.alone) && W.same(back.map { $0 / t2 }, h.shares, 0.005) && W.strips(win).count == 2, "widths=\(W.fmt(back)) expected=\(W.fmt(h.shares.map { $0 * 100 }))%")
    }
}
