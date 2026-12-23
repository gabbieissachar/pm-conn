// `--ui-check` steps for the title bar's layout and for its one button for the Herdr client view and Watch (README "The one button for the Herdr client and Watch").
//
// Layout: the middle of the bar holds one button per view: the Herdr area (the Herdr client view and Watch are one button, whose icon is the view the window is in and
// whose click switches to the other), the Agent view when its flag is on, and the Editor. There is no separate Watch button, and the tools at the right (Focus, Reader,
// pin, privacy, search) are a group of their own. Read from the real window's toolbar (an inert window still lays its toolbar out), at the widest and at the narrowest
// window, so a button that moved to the middle is shown to be in the middle and not pushed into the overflow menu.
//
// Behaviour: a click on the one button, delivered to the real toolbar item, switches the Herdr client view to Watch and back; from the Editor it brings back the view
// the area was last in; the Editor's button and the menu items and keys (Shift+Cmd+W, Opt+Cmd+1) still switch views. What the button shows and says (icon, tooltip,
// pressed) is `HerdrAreaSwitch`'s; the pure rules are unit-tested (HerdrAreaTests), and this check proves the toolbar is wired to them.
//
//   CONN_UI_CHECK_ONLY=toolbar ./run.sh --fixture --ui-check
import SwiftUI
import ConnCore

@MainActor
enum ToolbarCheck {
    /// One live toolbar item: where it is in the window (points from the window's left edge, and from its bottom) and whether it is on show.
    struct Item {
        var id: String
        var minX: CGFloat
        var maxX: CGFloat
        var minY: CGFloat
        var maxY: CGFloat
        var visible: Bool
        var midX: CGFloat { (minX + maxX) / 2 }
        var midY: CGFloat { (minY + maxY) / 2 }
        var width: CGFloat { maxX - minX }
        var text: String { "\(id.prefix(8)) x=\(Int(minX))...\(Int(maxX)) visible=\(visible)" }
    }

    /// Every toolbar item that has a view, left to right.
    static func items(_ win: NSWindow) -> [Item] {
        guard let tb = win.toolbar else { return [] }
        let visible = tb.visibleItems ?? []
        func flat(_ i: NSToolbarItem) -> [NSToolbarItem] { ((i as? NSToolbarItemGroup)?.subitems).map { $0.flatMap(flat) } ?? [i] }
        var out: [Item] = []
        for top in tb.items {
            for i in flat(top) {
                guard let v = i.view else { continue }
                let r = v.convert(v.bounds, to: nil)
                out.append(Item(id: i.itemIdentifier.rawValue, minX: r.minX, maxX: r.maxX, minY: r.minY, maxY: r.maxY,
                                visible: visible.contains { $0 === top } && !v.isHiddenOrHasHiddenAncestor))
            }
        }
        return out.sorted { $0.minX < $1.minX }
    }

    /// A click on a toolbar item: a left mouse down and up at its middle, delivered to the window the way AppKit would deliver them. They go to the window inside this process and never
    /// to the system, so no real mouse and no other app is touched. False when the events could not be made.
    static func click(_ item: Item, in win: NSWindow, wait: (Double) async -> Void) async -> Bool {
        let p = NSPoint(x: item.midX, y: item.midY)
        let t = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: t, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: p, modifierFlags: [], timestamp: t + 0.05, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
        else { return false }
        win.sendEvent(down)
        await wait(0.1)
        win.sendEvent(up)
        await wait(0.5)
        return true
    }

    /// The layout steps the check cares about: the left group, the view buttons in the middle and the tools at the right, from the items left to right.
    struct Groups {
        var left: [Item], views: [Item], tools: [Item]
    }

    /// Splits the items: the sidebar button (and in the Editor the Explorer button) at the left, the five tools at the right, and what is between them is the views.
    static func groups(_ all: [Item], leftCount: Int, toolCount: Int = 5) -> Groups? {
        guard all.count > leftCount + toolCount else { return nil }
        return Groups(left: Array(all[..<leftCount]), views: Array(all[leftCount..<(all.count - toolCount)]), tools: Array(all[(all.count - toolCount)...]))
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard let win = Capture.mainWindow(), win.toolbar != nil, let frame = win.contentView?.superview ?? win.contentView else {
            print("ui-check: SKIP toolbar layout (no toolbar in this launch)"); return
        }
        let saved = (size: win.contentView?.frame.size ?? NSSize(width: 1500, height: 900), mode: model.mode, watch: model.watchOn, agentView: model.agentViewEnabled)
        defer { win.setContentSize(saved.size); model.agentViewEnabled = saved.agentView; model.mode = saved.mode; model.watchOn = saved.watch }
        func shot(_ name: String) async {
            if let d = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] { await Capture.window(to: URL(fileURLWithPath: d).appendingPathComponent(name), webSnapshots: false) }
        }
        model.watchOn = false
        // The views a person meets: the Herdr client and the Editor (the default), and with the Agent view flag on the Agent view as well (three buttons).
        let layouts: [(name: String, agentView: Bool, mode: CenterMode)] = [("Herdr client view", false, .herdr), ("Editor view", false, .editor), ("Editor view, Agent view flag on", true, .editor)]
        for layout in layouts {
            model.agentViewEnabled = layout.agentView
            model.mode = layout.mode
            for width in [1500.0, 1000.0] {
                let tag = "\(layout.name) @\(Int(width))"
                win.setContentSize(NSSize(width: width, height: 700)); await wait(1.2)
                let all = items(win)
                print("ui-check: info toolbar \(tag) \(all.map(\.text))")
                let windowMid = frame.bounds.width / 2
                let leftCount = layout.mode == .editor ? 2 : 1
                guard let g = groups(all, leftCount: leftCount) else { report("\(tag): the toolbar has the sidebar button, the view buttons and the five tools", false, "items=\(all.map(\.text))"); continue }
                // One button for each view, each one button wide: the Herdr client view and Watch share the first, and there is no Watch button of their own after the Editor.
                let wanted = layout.agentView ? 3 : 2
                report("\(tag): the middle of the bar has \(wanted) view buttons (Herdr client or Watch in one button, \(layout.agentView ? "Agent, " : "")Editor), each one button wide, and no separate Watch button",
                       g.views.count == wanted && g.views.allSatisfy { $0.width < 60 }, "views=\(g.views.map(\.text))")
                guard let first = g.views.first, let last = g.views.last else { continue }
                let groupMid = (first.minX + last.maxX) / 2
                report("\(tag): the view buttons are in the middle of the bar", abs(groupMid - windowMid) < 60, "groupMid=\(Int(groupMid)) windowMid=\(Int(windowMid))")
                // The tools at the right (Focus, Reader, pin, privacy, search) are a group of their own, clear of the view buttons.
                report("\(tag): the five tools (Focus, Reader, pin, privacy, search) sit at the right, clear of the view buttons",
                       g.tools.count == 5 && g.tools.allSatisfy { $0.minX - last.maxX > 60 }, "tools=\(g.tools.map(\.text))")
                report("\(tag): the sidebar button (and in the Editor the Explorer button) stay at the left, clear of the view buttons",
                       g.left.count == leftCount && g.left.allSatisfy { $0.maxX < first.minX - 40 }, "left=\(g.left.map(\.text))")
                report("\(tag): nothing is pushed into the overflow menu", all.allSatisfy(\.visible), "hidden=\(all.filter { !$0.visible }.map(\.text))")
            }
        }

        // The one button at work, in the Herdr client view with the Agent view off, at the widest window. Every step reads the model after a click on the real toolbar item.
        model.agentViewEnabled = false
        model.mode = .herdr
        win.setContentSize(NSSize(width: 1500, height: 700)); await wait(1.2)
        func views() -> [Item] { groups(items(win), leftCount: model.mode == .editor ? 2 : 1)?.views ?? [] }
        let area = model.herdrArea
        report("the Herdr client view: the one button wears the client icon and says where a click goes",
               !model.watchOn && model.mode == .herdr && area.symbol == HerdrAreaView.client.symbol && area.isShowing
                && area.tooltip == "Herdr client view. Click to switch to Watch, several sessions side by side (⇧⌘W)", "tooltip=\(area.tooltip)")
        await shot("toolbar-herdr-client.png")
        guard let one = views().first else { report("the one button can be found", false, "views=\(views().map(\.text))"); return }
        let clicked = await click(one, in: win, wait: wait)
        report("a click on the one button (the real toolbar item) turns Watch on, and the Herdr client view is the view under it",
               clicked && model.watchOn && model.mode == .herdr, "clicked=\(clicked) watchOn=\(model.watchOn) mode=\(model.mode.rawValue)")
        if !(clicked && model.watchOn) {
            print("ui-check: info the click did not reach the toolbar item; the steps below press the button through the model (`pressHerdrArea`, the call the toolbar's toggle makes)")
            if !model.watchOn { model.pressHerdrArea(); await wait(0.5) }
        }
        let inWatch = model.herdrArea
        report("Watch: the same button now wears the Watch icon, is pressed, and says a click switches to the Herdr client view",
               inWatch.symbol == HerdrAreaView.watch.symbol && inWatch.shows(.herdr) && !inWatch.shows(.editor)
                && inWatch.tooltip == "Watch view. Click to switch to the Herdr client view (⌥⌘1)", "tooltip=\(inWatch.tooltip)")
        report("Watch: there is still one button for the two (the same count of view buttons as before the click)", views().count == 2, "views=\(views().map(\.text))")
        await shot("toolbar-watch.png")
        if let again = views().first, clicked {
            let back = await click(again, in: win, wait: wait)
            report("a second click on the same button leaves Watch for the Herdr client view", back && !model.watchOn && model.mode == .herdr, "clicked=\(back) watchOn=\(model.watchOn) mode=\(model.mode.rawValue)")
        } else { model.pressHerdrArea(); await wait(0.4) }
        report("the Herdr client view again: the button wears the client icon and is pressed", model.herdrArea.symbol == HerdrAreaView.client.symbol && model.herdrArea.shows(.herdr) && !model.watchOn, "area=\(model.herdrArea)")

        // The Editor, with Watch last: the button is not pressed, its tooltip names the Editor view, and a click brings Watch back with its columns.
        model.pressHerdrArea(); await wait(0.5)          // Watch on
        let columns = model.watch.layout.slots.map { $0?.session }
        if let editor = views().last { _ = await click(editor, in: win, wait: wait) }
        report("a click on the Editor's button leaves Watch for the Editor view", model.mode == .editor && !model.watchOn, "mode=\(model.mode.rawValue) watchOn=\(model.watchOn)")
        let away = model.herdrArea
        report("the Editor view: the Herdr area's button is not pressed, wears the Watch icon (where the area was last) and says a click switches to Watch",
               !away.isShowing && !away.shows(.herdr) && away.shows(.editor) && away.symbol == HerdrAreaView.watch.symbol
                && away.tooltip == "Editor view. Click to switch to Watch, several sessions side by side (⇧⌘W)", "tooltip=\(away.tooltip)")
        await shot("toolbar-editor.png")
        if let one = views().first { _ = await click(one, in: win, wait: wait) }
        report("a click on the button from the Editor brings Watch back with the same columns", model.watchOn && model.watch.layout.slots.map { $0?.session } == columns, "watchOn=\(model.watchOn)")

        // The keys and menu items that switch views still do. A synthetic Shift+Cmd+letter event is not matched by AppKit's key-equivalent search in this inert window (WatchCheck says the
        // same), so the Watch item is found by its key and modifiers and run through its menu, as WatchCheck does; Opt+Cmd+1 has no Shift and is pressed as a key.
        func watchItem() -> (menu: NSMenu, index: Int, item: NSMenuItem)? {
            guard let layout = NSApp.mainMenu?.items.first(where: { $0.title == "Layout" })?.submenu,
                  let i = layout.items.firstIndex(where: { $0.keyEquivalent.lowercased() == "w" }) else { return nil }
            return (layout, i, layout.items[i])
        }
        let wi = watchItem()
        report("Layout > Watch Several Sessions is still on Shift+Cmd+W and enabled",
               wi.map { $0.item.keyEquivalentModifierMask.intersection([.command, .shift, .control, .option]) == [.command, .shift] && $0.item.isEnabled } ?? false, "item=\(wi?.item.title ?? "none")")
        wi?.menu.performActionForItem(at: wi!.index); await wait(0.6)
        report("Shift+Cmd+W still turns Watch off (and the button follows)", !model.watchOn && model.mode == .editor && model.herdrArea.shows(.editor), "watchOn=\(model.watchOn) mode=\(model.mode.rawValue)")
        wi?.menu.performActionForItem(at: wi!.index); await wait(0.6)
        report("Shift+Cmd+W still turns Watch on, over the Editor view (the Editor's button is then not pressed)", model.watchOn && model.mode == .editor && !model.herdrArea.shows(.editor) && model.herdrArea.shows(.herdr), "watchOn=\(model.watchOn) mode=\(model.mode.rawValue)")
        let h1 = await AgentViewCheck.press("1", 18, [.command, .option], wait: wait)
        report("Opt+Cmd+1 still shows the Herdr client view, leaving Watch", h1 && model.mode == .herdr && !model.watchOn && model.herdrArea.symbol == HerdrAreaView.client.symbol, "handled=\(h1) mode=\(model.mode.rawValue) watchOn=\(model.watchOn)")
    }
}
