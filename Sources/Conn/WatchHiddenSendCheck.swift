// `--ui-check` steps for sending a message to a hidden Watch column (README "Hiding a column", "A hidden column can still be sent a message"). Three columns of the stand-in Herdr's agents; the
// middle one is hidden (the eye button's hide) and a real mouse click, delivered to the window as a hand makes it, is sent to the page: on its conversation it lands on nothing (the page is
// blurred and inert), on its message bar it focuses the box, a message goes in and a click on Send hands it to the page's own send. A shown column takes the same click on its conversation (the
// control that says a click can land at all). Fixture only: the invented lite page keeps its message bar as a child of body with the id the reader's own page gives it (`dock`), keeps what is
// sent in `window.__sent` and sends nothing; the reader's own page is checked in a browser by `setup/transcript-reader/e2e/hidden-send-check.js` (its Send reaches a lab pane).
//
//   CONN_UI_CHECK_ONLY=watch-hidden-send ./run.sh --fixture --ui-check            (also part of the full --ui-check)
import SwiftUI
import WebKit
import ConnCore

@MainActor
enum WatchHiddenSendCheck {
    private static func shot(_ name: String) async { await WatchFocusCheck.shot(name) }

    /// A point of a page (CSS pixels from its top left) as a point of the window.
    private static func windowPoint(_ box: WebBox, _ x: Double, _ y: Double) -> NSPoint {
        let v = box.webView
        let local = NSPoint(x: x, y: v.isFlipped ? y : Double(v.bounds.height) - y)
        return v.convert(local, to: nil)
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.endpoint.isStandIn, let win = Capture.mainWindow() else { print("ui-check: SKIP a hidden Watch column's message bar (needs the stand-in Herdr and a window)"); return }
        let saved = (count: model.watch.count, mode: model.mode, web: model.showWeb, tab: model.webTab, size: win.contentView?.frame.size ?? NSSize(width: 1500, height: 900), appearance: model.appearance)
        let ids = model.snapshot.prioritized.compactMap(\.sessionID).prefix(3).map { $0 }
        guard ids.count == 3 else { report("Watch hidden send: three agents with a conversation", false, "agents=\(ids.count)"); return }
        defer {
            model.watchOn = false; model.watch.forgetEverything(); model.watch.forgetWidths()
            model.setWatchCount(saved.count); model.mode = saved.mode; model.showWeb = saved.web; model.webTab = saved.tab; model.appearance = saved.appearance
            win.setContentSize(saved.size)
        }
        win.setContentSize(NSSize(width: 1500, height: 900))
        model.mode = .agent; model.showWeb = true; model.webTab = .reader
        model.watch.openAskTurnID = { _ in nil }
        model.watch.forgetEverything(); model.watch.forgetWidths()
        model.setWatchCount(3); model.watchOn = true; await WatchFocusCheck.settle(model, wait: wait)
        model.watch.emptyColumns()
        for s in ids { model.watch.open(session: s) }
        await WatchFocusCheck.settle(model, wait: wait)
        guard model.watch.layout.sessions == ids else { report("Watch hidden send: three columns showing the three agents", false, "sessions=\(model.watch.layout.sessions)"); return }
        func column(_ i: Int) -> WatchColumn? { model.watch.layout.slots[i] }
        func box(_ i: Int) -> WebBox? { column(i).flatMap { model.watch.boxes[$0.id] } }
        func js(_ i: Int, _ script: String) async -> String { guard let b = box(i) else { return "" }; return await ReaderPinCheck.js(b, script) }
        func clicks(_ i: Int) async -> [String] { (await js(i, "(window.__clicks || []).join('|')")).split(separator: "|").map(String.init) }
        /// The centre of an element of the page, as a point of the window; the conversation's point is a little under the header, inside what the page shows.
        func point(_ i: Int, _ id: String, top: Double? = nil) async -> NSPoint? {
            let r = await js(i, "(() => { const e = document.getElementById('\(id)'); if (!e) return ''; const r = e.getBoundingClientRect(); return (r.left + r.width / 2) + ',' + \(top.map { "\($0)" } ?? "(r.top + r.height / 2)"); })()")
            let p = r.split(separator: ",").compactMap { Double($0) }
            guard p.count == 2, let b = box(i) else { return nil }
            return windowPoint(b, p[0], p[1])
        }
        /// A click at a point of the window: delivered to the window, which gives it to the view under the point; when that is a web view (a click delivered to a window nobody looks at does
        /// not always reach the page) the web view is given the down and the up itself.
        var delivery = "window"
        func click(_ p: NSPoint?) async {
            guard let p = p else { return }
            let hit = WatchResizeCheck.hit(p, in: win)
            if let v = hit, v is WKWebView || v.enclosingScrollView != nil || String(describing: type(of: v)).contains("WK") {
                delivery = "web view \(type(of: v))"
                func make(_ t: NSEvent.EventType) -> NSEvent? { NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil, eventNumber: 9100, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1) }
                if let d = make(.leftMouseDown), let u = make(.leftMouseUp) { v.mouseDown(with: d); await wait(0.05); v.mouseUp(with: u) }
            } else { delivery = "window (hit \(hit.map { "\(type(of: $0))" } ?? "nothing"))"; WatchResizeCheck.press(at: p, in: win) }
            await wait(0.5)
        }
        for i in 0..<3 { _ = await js(i, "window.__clicks = []; document.addEventListener('click', (e) => window.__clicks.push(e.target.id || e.target.tagName), true); true") }

        // 0. The control: a click on a shown column's conversation reaches its page.
        await click(await point(0, "convo", top: 220))
        let shown = await clicks(0)
        report("setup: a real click on a shown column's conversation reaches its page (the control for the steps below)", !shown.isEmpty, "clicks=\(shown) delivery=\(delivery)")
        let st0 = await WatchFocusCheck.pageState(box(1))
        let hasBar = await js(1, "String(!!document.getElementById('dock'))")
        report("setup: the middle column is shown, its page is not blurred, and its message bar is there", !st0.blurred && !st0.inert && st0.clicks && !st0.bar && hasBar == "true", "state=\(st0) bar=\(hasBar)")

        // 1. Hide the middle column: the page is blurred and inert, the message bar is not.
        _ = model.watch.toggleHidden(column: 1)
        await WatchFocusCheck.settle(model, wait: wait)
        let hid = await WatchFocusCheck.pageState(box(1))
        let others = [await WatchFocusCheck.pageState(box(0)), await WatchFocusCheck.pageState(box(2))]
        report("a hidden column's page is blurred and inert and takes no click outside its message bar, and the message bar is sharp and takes clicks; the other columns are untouched",
               model.watch.isHidden(column(1)!) && hid.blurred && hid.inert && !hid.clicks && hid.bar && others.allSatisfy { !$0.blurred && $0.clicks && !$0.bar }, "hidden=\(hid) others=\(others)")
        let hitBox = await js(1, "(() => { const r = document.getElementById('dock-text').getBoundingClientRect(); const t = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); return t ? t.id : ''; })()")
        let hitConvo = await js(1, "(() => { const t = document.elementFromPoint(150, 220); return t ? (document.getElementById('convo').contains(t) ? 'convo' : (t.id || t.tagName)) : ''; })()")
        report("a point on the box lands on the box and a point on the conversation lands on nothing inside it", hitBox == "dock-text" && hitConvo != "convo", "box=\(hitBox) conversation=\(hitConvo)")
        await shot("watch-hidden-send-1-hidden.png")

        // 2. A real click on the conversation does nothing; a real click on the box focuses it.
        await click(await point(1, "convo", top: 220))
        let onConvo = await clicks(1)
        report("a real click on a hidden column's conversation reaches nothing in it (it falls to the page's body, as a click beside the page does)", onConvo.allSatisfy { $0 == "BODY" || $0 == "HTML" }, "clicks=\(onConvo)")
        await click(await point(1, "dock-text"))
        let focused = await js(1, "document.activeElement ? document.activeElement.id : ''")
        let onBox = await clicks(1)
        report("a real click on its message box reaches the page and focuses the box", onBox.contains("dock-text") && focused == "dock-text", "clicks=\(onBox) focused=\(focused)")

        // 3. A message: typed (real key events), then Send clicked.
        func key(_ chars: String, code: UInt16) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) { win.sendEvent(e) }
            }
        }
        key("h", code: 4); key("i", code: 34)
        await wait(0.6)
        var typed = await js(1, "document.getElementById('dock-text').value")
        var typedBy = "real keys"
        if typed != "hi" {
            // Keys sent to a window nobody looks at may not reach the page's text input: the box is filled by the page's own script then, and the click on Send is the real part.
            _ = await js(1, "(() => { const b = document.getElementById('dock-text'); b.value = 'hi'; b.dispatchEvent(new Event('input', { bubbles: true })); return true; })()")
            typed = await js(1, "document.getElementById('dock-text').value"); typedBy = "the page's script (real keys did not reach it)"
        }
        report("a message is in the hidden column's box", typed == "hi", "typed by \(typedBy): '\(typed)'")
        await shot("watch-hidden-send-2-typed-light.png")
        model.appearance = .dark; await wait(0.8)
        await shot("watch-hidden-send-2-typed-dark.png")
        model.appearance = saved.appearance; await wait(0.5)
        await click(await point(1, "dock-send"))
        let sent = await js(1, "JSON.stringify(window.__sent || [])")
        let left = await js(1, "document.getElementById('dock-text').value")
        let after = await WatchFocusCheck.pageState(box(1))
        report("a real click on Send hands the message to the page's own send, which empties the box, and the column stays hidden", sent == "[\"hi\"]" && left.isEmpty && model.watch.isHidden(column(1)!) && after.blurred && after.inert && after.bar, "sent=\(sent) box='\(left)' after=\(after)")
        await shot("watch-hidden-send-3-sent.png")
        let otherSent = [await js(0, "JSON.stringify(window.__sent || [])"), await js(2, "JSON.stringify(window.__sent || [])")]
        report("the other two columns were not sent anything", otherSent == ["[]", "[]"], "sent=\(otherSent)")

        // 4. A page that loads while the column is hidden takes the same treatment, and showing the column gives everything back.
        box(1)?.reload()
        await WatchFocusCheck.settle(model, wait: wait)
        await wait(0.5)
        let reloaded = await WatchFocusCheck.pageState(box(1))
        report("a page reloaded in a hidden column is hidden the same way (the box still sharp)", model.watch.isHidden(column(1)!) && reloaded.blurred && reloaded.inert && !reloaded.clicks && reloaded.bar, "state=\(reloaded)")
        _ = model.watch.toggleHidden(column: 1)
        await WatchFocusCheck.settle(model, wait: wait)
        let back = await WatchFocusCheck.pageState(box(1))
        let marks = await js(1, "String(document.querySelectorAll('[data-conn-hidden]').length)")
        report("showing the column gives the page back: no blur, nothing inert, every click lands, no leftover mark", !model.watch.isHidden(column(1)!) && !back.blurred && !back.inert && back.clicks && !back.bar && marks == "0", "state=\(back) marks=\(marks)")
    }
}
