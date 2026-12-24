// `--ui-check` steps for the system-wide key to the newest ask (README "A key that works from any app"):
//
//   CONN_UI_CHECK_ONLY=newestask CONN_TEST_DEFAULTS=<name> ./run.sh --fixture --ui-check
//
// The key is registered with the system for real (Carbon, no permission, no window), but with a combination no keyboard has (Control Option Shift Command F19), and it is given back before the
// check ends. No key is pressed and no event is synthesised: `pressForCheck` runs what the system would run. The launch is a background one, so nothing can take the keyboard, and every step
// asserts that no window became key. The invented asks are the fixture's (Resources/fixture/open-asks.json): of the unread ones the newest is w01:p2 (a reply), then w01:p4 (an answer sheet),
// w02:p4 (a reply), w05:p3 (an answer sheet with no reply id); w99:p9 has an ask but no live pane. The recorder dialog is a window that takes the keyboard, so it is never opened here.
import AppKit
import ConnCore

@MainActor
enum NewestAskKeyCheck {
    static func run(model: AppModel, report said: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        func report(_ name: String, _ ok: Bool, _ detail: String = "") { said(name, ok, detail) }
        guard model.config.fixture else { print("ui-check: SKIP the newest ask key (fixture only: it reads the fixture's invented asks)"); return }
        let store = model.openAsks
        let savedOlder = store.showOlder, savedPaused = store.pollingPaused
        defer { store.showOlder = savedOlder; store.pollingPaused = savedPaused; store.clearRead() }
        store.showOlder = false; store.clearRead(); store.showRead = false
        // The fixture's feed moves every ask's time to the moment of each poll, and a read mark is keyed by that time: a poll that lands between a press and the step that reads the result puts the ask
        // back as unread (a full run on a busy Mac failed that way, and the Cmd+J step after it opened the sheet again). The polling is held still for the check, as `AskRowsCheck` does.
        store.pollingPaused = true
        model.showWeb = true; model.webTab = .reader; model.readerFollows = true; model.watchOn = false
        await wait(2)
        func noKeyWindow() -> Bool { !NSApp.windows.contains { $0.isKeyWindow } }
        let testKey = NewestAskKey(keyCode: 80, name: "f19", modifiers: [.command, .option, .control, .shift])

        // 1. The rules, against the real menus and the system's own table.
        let own = ConnOwnKeys.all()
        report("Conn's own keys are read from its menus: Cmd+J (next agent waiting) and Cmd+K are in the list, with the dictation chord",
               own.contains(KeyChord("j", [.command])) && own.contains(KeyChord("k", [.command])) && own.contains(KeyChord("space", [.command, .shift])) && own.count > 12, "\(own.count) keys")
        report("a key without Command is refused", model.verdict(for: NewestAskKey(keyCode: 80, name: "f19", modifiers: [.control, .option])) == .needsCommand)
        report("Cmd+J (a menu key of Conn's) is refused", model.verdict(for: NewestAskKey(keyCode: 38, name: "j", modifiers: [.command])) == .conn)
        report("Cmd+Shift+Space (dictation's chord) is refused", model.verdict(for: NewestAskKey(keyCode: 49, name: "space", modifiers: [.command, .shift])) == .conn)
        let system = SystemShortcuts.reserved()
        report("Cmd+Space (Spotlight) is refused as a key macOS holds, and the system's table is read (the fixed list under it is not all there is)",
               model.verdict(for: NewestAskKey(keyCode: 49, name: "space", modifiers: [.command])) == .system && system.count >= SystemShortcuts.fallback.count, "\(system.count) system keys")
        report("a modifier key alone is refused", model.verdict(for: NewestAskKey(keyCode: 55, name: "", modifiers: [.command])) == .modifierOnly)
        report("the check's own key (Control Option Shift Command F19) is free", model.verdict(for: testKey) == .ok)

        // 2. A person's launch registers the saved key; a scripted one never does.
        let saved = model.setNewestAskKey(testKey)
        report("in a scripted launch choosing a key saves it and does not register it with the system", saved == nil && model.newestAskKey == testKey && !model.globalKey.isRegistered && model.newestAskKeyOutcome == nil,
               "outcome=\(String(describing: saved)) registered=\(model.globalKey.isRegistered)")
        model.setNewestAskKey(nil)
        report("turning it off forgets the setting", model.newestAskKey == nil && AppModel.defaults.string(forKey: AppModel.newestAskKeySetting) == nil)

        // 3. The registration, for real, with a key no keyboard has.
        let outcome = model.setNewestAskKey(testKey, scripted: true)
        report("the key registers with the system and is saved", outcome == .registered && model.globalKey.isRegistered && model.newestAskKeyOutcome == .registered && AppModel.defaults.string(forKey: AppModel.newestAskKeySetting) == testKey.defaultsString,
               "outcome=\(String(describing: outcome)) saved=\(AppModel.defaults.string(forKey: AppModel.newestAskKeySetting) ?? "nil")")
        report("the menu line names the key", model.newestAskKeyLine == "Key: Control Option Shift Command F19", model.newestAskKeyLine)
        let other = GlobalHotKey()
        let again = other.register(testKey) {}
        report("the same combination cannot be registered twice (another app's registration is refused the same way)", again == .taken && !other.isRegistered, "outcome=\(again)")
        let beforePresses = model.globalKey.presses

        // 4. The key goes down: the newest unread ask of a live pane opens the way a click on its row does.
        let reader = model.web.box(.reader)
        func fragmentAndPage() async -> (String, String) {
            var n = 0
            while reader.phase != .ready && n < 40 { await wait(0.2); n += 1 }
            await wait(0.8)
            return (reader.webView.url?.lastPathComponent ?? "", reader.webView.url?.fragment ?? "")
        }
        // The fixture's feed moves its times to each answer's moment, so an ask read a moment ago differs from the one the key opened by its time: compare the pane and the sheet.
        func opened(_ r: AppModel.NewestAskOutcome?, _ pane: String, sheet: Bool) -> Bool {
            if case .ask(let a, let s)? = r { return a.paneID == pane && s == sheet }
            return false
        }
        func press() async -> AppModel.NewestAskOutcome? {
            var result: AppModel.NewestAskOutcome?
            let before = model.globalKey.presses
            _ = model.globalKey.pressForCheck()
            guard model.globalKey.presses == before + 1 else { return nil }
            // `pressForCheck` ran the registered action; read what it did from the model.
            result = model.lastNewestAsk
            return result
        }
        let live = Set(model.fleet.agents.map(\.id))
        func visiblePanes() -> [String] { store.visible().keys.map(\.pane).sorted() }
        report("the fixture has the unread asks this check counts on (w99:p9 has an ask but no live pane)", store.visible().count == 5 && !live.contains(.local("w99:p9")) && store.visible()[.local("w99:p9")] != nil, "visible=\(visiblePanes())")
        let r1 = await press()
        let (page1, frag1) = await fragmentAndPage()
        let ask1 = store.asks.byAgent[.local("w01:p2")]
        report("1st press: the newest unread ask (w01:p2, a reply) opens: its agent is selected, the reader is on the asking reply, and the ask is read",
               opened(r1, "w01:p2", sheet: false) && model.selectedRef == .local("w01:p2") && frag1 == ask1!.readerFragment && store.visible()[.local("w01:p2")] == nil && model.webTab == .reader,
               "result=\(String(describing: r1)) selected=\(model.selectedRef?.description ?? "-") page=\(page1) fragment=\(frag1)")
        report("the system's presses were counted and no window became key", model.globalKey.presses == beforePresses + 1 && noKeyWindow(), "presses=\(model.globalKey.presses)")

        let r2 = await press()
        let (page2, frag2) = await fragmentAndPage()
        let ask2 = store.asks.byAgent[.local("w01:p4")]
        var shown = ""
        for _ in 0..<20 { shown = (try? await reader.webView.evaluateJavaScript("document.getElementById('s') ? document.getElementById('s').textContent : ''") as? String) ?? ""; if !shown.isEmpty { break }; await wait(0.2) }
        report("2nd press: the next one (w01:p4) has an answer sheet, so the reader column shows the sheet of its conversation, not the reply",
               opened(r2, "w01:p4", sheet: true) && model.selectedRef == .local("w01:p4") && page2 == "fixture-sheet.html" && frag2 == "s=" + String(ask2!.session.prefix(8)) && shown == String(ask2!.session.prefix(8)) && store.visible()[.local("w01:p4")] == nil,
               "result=\(String(describing: r2)) page=\(page2) fragment=\(frag2) sheet shows=\(shown)")
        let r3 = await press()
        let (page3, frag3) = await fragmentAndPage()
        let ask3 = store.asks.byAgent[.local("w02:p4")]
        report("3rd press: w02:p4 (a reply) opens the reader on its reply again",
               opened(r3, "w02:p4", sheet: false) && model.selectedRef == .local("w02:p4") && page3 != "fixture-sheet.html" && frag3 == ask3!.readerFragment, "result=\(String(describing: r3)) page=\(page3) fragment=\(frag3)")
        let r4 = await press()
        let (page4, frag4) = await fragmentAndPage()
        let ask4 = store.asks.byAgent[.local("w05:p3")]
        report("4th press: w05:p3 has an answer sheet and no reply id, and its sheet opens", opened(r4, "w05:p3", sheet: true) && model.selectedRef == .local("w05:p3") && page4 == "fixture-sheet.html" && frag4 == "s=" + String(ask4!.session.prefix(8)),
               "result=\(String(describing: r4)) page=\(page4) fragment=\(frag4)")
        report("every unread ask of a live pane is read now, and the one of a pane that is gone was never taken", visiblePanes() == ["w99:p9"], "visible=\(visiblePanes())")
        let r5 = await press()
        let waitsNow = model.selectedAgent.map { $0.state.waitsOnCaptain } ?? false
        report("5th press, nothing unread: the next agent waiting on you opens (Cmd+J's rule)", r5 == .waiting && waitsNow, "result=\(String(describing: r5)) selected=\(model.selectedRef?.description ?? "-")")
        report("no press took the keyboard", noKeyWindow() && NSApp.windows.filter { $0.isKeyWindow }.isEmpty)

        // 5. Giving it back.
        model.setNewestAskKey(nil, scripted: true)
        report("turning it off gives the combination back to every app: it is not registered, not saved, and another registration of it now works",
               !model.globalKey.isRegistered && model.newestAskKey == nil && model.newestAskKeyOutcome == nil && AppModel.defaults.string(forKey: AppModel.newestAskKeySetting) == nil && other.register(testKey) {} == .registered, "registered=\(model.globalKey.isRegistered)")
        other.unregister()
        report("and given back again", !other.isRegistered && noKeyWindow())
        report("a press after it is off does nothing", model.globalKey.pressForCheck() == false)
    }
}
