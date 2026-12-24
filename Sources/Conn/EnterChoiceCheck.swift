// `--ui-check` steps for the "Enter picks" line under the answer strip (README "Answering a blocked agent"). Fixture only: the stand-in's `fake.set_screen` draws the dialog.
//
//   CONN_UI_CHECK_ONLY=enter-choice ./run.sh --fixture --ui-check        CONN_UI_CHECK_SHOT_DIR=DIR writes the pictures (add --dark for the dark ones)
import SwiftUI
import ConnCore

@MainActor
enum EnterChoiceCheck {
    /// Counts the reads of a reader that runs off the main thread.
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
        func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
    }

    private static func fake(_ model: AppModel, _ method: String, _ params: [String: Any]) -> [String: Any]? {
        guard let sock = UnixLineSocket(path: model.endpoint.socketPath) else { return nil }
        defer { sock.close() }
        guard sock.writeLine(["id": "check", "method": method, "params": params]), let reply = sock.readJSON(timeout: 5), reply["error"] == nil else { return nil }
        return reply
    }

    private static func sent(_ model: AppModel, _ pane: String) -> [String] {
        ((fake(model, "fake.dump", ["pane_id": pane])?["result"] as? [String: Any])?["sent"] as? [String]) ?? []
    }

    static func trustDialog(cursorOn second: Bool) -> [String] {
        [String(repeating: "\u{2500}", count: 60),
         " Accessing workspace:", "", " ~/example/project", "",
         " Quick safety check: Is this a project you created or one you trust?", "",
         second ? "   No, exit" : " \u{276F} No, exit",
         second ? " \u{276F} Yes, I trust this folder" : "   Yes, I trust this folder", "",
         " Enter to confirm \u{B7} Esc to cancel"]
    }

    private static func permission(_ second: String) -> [String] {
        [" Do you want to proceed?", "   1. Yes", " \u{276F} 2. " + second, "   3. No, and tell Claude what to do differently (esc)"]
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.endpoint.isStandIn else { print("ui-check: SKIP the Enter line (needs the stand-in Herdr: it draws the dialog)"); return }
        func until(_ timeout: Double, _ done: () -> Bool) async { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 } }
        let saved = (writes: model.writesEnabled, sidebar: model.sidebarVisible, mode: model.mode, agentView: model.agentViewEnabled, size: Capture.mainWindow()?.contentView?.frame.size, pause: model.inactivePauseSeconds)
        defer {
            if saved.writes { if !model.writesEnabled { model.enableWrites() } } else { model.disableWrites() }
            model.sidebarVisible = saved.sidebar; model.agentViewEnabled = saved.agentView; model.mode = saved.mode
            if let size = saved.size { Capture.mainWindow()?.setContentSize(size) }
            model.inactivePauseSeconds = saved.pause
        }
        func shot(_ name: String) async {
            if let d = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] { await Capture.window(to: URL(fileURLWithPath: d).appendingPathComponent(name), webSnapshots: false) }
        }
        model.sidebarVisible = true
        // The watch drops the line while Conn is in the background or its window is covered, and a test app can be either (macOS reports its see-through window covered at times).
        // These steps are about an app in front: they declare it so, and a resign while they run does not count.
        model.inactivePauseSeconds = 3600
        model.setWindowVisible(true); model.appBecameActive()
        if let w = Capture.mainWindow() { w.setContentSize(NSSize(width: 1500, height: 900)) }
        if !model.writesEnabled { model.enableWrites() }
        // For the pictures only, as `ControlCheck` does: the invented agents are put to idle and their asks marked read, so the row this check acts on sits at the top of the sidebar.
        let shooting = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] != nil
        if shooting {
            for a in model.store.snapshot.agents { _ = fake(model, "fake.set_state", ["pane_id": a.pane, "state": "idle"]) }
            for ask in model.openAsks.listed().values { model.openAsks.markRead(ask) }
        }
        defer { if shooting { model.openAsks.clearRead() } }
        let pane = "w93:p1", ref = AgentRef.local("w93:p1")
        _ = fake(model, "fake.add_pane", ["pane_id": pane, "label": "research-notes", "state": "blocked", "agent": "claude", "workspace_id": "ws-w93"])
        func draw(_ lines: [String]) { _ = fake(model, "fake.set_screen", ["pane_id": pane, "lines": lines]) }
        func agent() -> Agent? { model.snapshot.agent(ref) }
        func words() -> String? { agent().flatMap { model.enterChoice(for: $0) }?.words }
        func read() { if let a = agent() { model.readEnterChoice(a) } }
        draw(trustDialog(cursorOn: true))
        await until(30) { model.store.snapshot.agent(pane)?.state == .blocked }
        await wait(2.6)          // the toast "Sending to ... is on" is gone before the first picture
        model.select(ref)

        // 1. The strip appears: the screen is read at once, not at the watch's next beat.
        await until(3) { words() != nil }
        report("at the folder-trust dialog the choice Enter would pick is read as soon as the strip appears", words() == "Yes, I trust this folder", "words=\(words() ?? "-")")
        await wait(0.3)
        await shot("enter-choice-1-trust.png")

        // 2. A key from the card: the line is withdrawn while the key is on its way, then says where the cursor is now.
        if let a = agent() { model.requestKey(.up, for: a) }
        let during = agent().flatMap { model.enterChoice(for: $0) }
        report("while a key is on its way the choice is kept without words, so the one from before the key is never named", during != nil && during?.words == nil, "choice=\(String(describing: during))")
        draw(trustDialog(cursorOn: false))          // the agent redraws with the cursor moved
        await until(5) { words() != nil }
        report("then it names the choice the cursor moved to", words() == "No, exit", "words=\(words() ?? "-")")
        report("... and only the key that was clicked was sent", sent(model, pane) == ["<up>"], "sent=\(sent(model, pane))")
        await wait(0.3)
        await shot("enter-choice-2-moved.png")

        // 3. The cursor moved in the pane itself: the watch's beat finds it.
        draw(trustDialog(cursorOn: true))
        await until(12) { words() == "Yes, I trust this folder" }
        report("a cursor moved in the pane itself is followed on the watch's beat", words() == "Yes, I trust this folder", "words=\(words() ?? "-") attentive=\(model.attentive) visible=\(model.windowVisible)")

        // 4. A numbered permission prompt, then an answer too long for the line.
        draw(permission("Yes, allow all edits")); read()
        await until(5) { words() == "2. Yes, allow all edits" }
        report("a numbered permission prompt names the answer with its number", words() == "2. Yes, allow all edits", "words=\(words() ?? "-")")
        await wait(0.3)
        await shot("enter-choice-3-numbered.png")
        let long = "Yes, and do not ask again for git status, git log and git diff commands in ~/example/project"
        draw(permission(long)); read()
        await until(5) { words() == "2. " + long }
        report("a long answer is read whole", words() == "2. " + long, "words=\(words() ?? "-")")
        await wait(0.3)
        await shot("enter-choice-4-long.png")

        // 5. No cursor row: no line.
        draw(["\u{25CF} Which branch should this go on?", "", "  Type your answer below."]); read()
        await until(5) { agent().flatMap { model.enterChoice(for: $0) } == nil }
        report("a screen with no cursor in a list gives no choice", agent().flatMap { model.enterChoice(for: $0) } == nil, "words=\(words() ?? "-")")
        await wait(0.3)
        await shot("enter-choice-5-none.png")

        // 6. Where the keys are not offered, nothing of the screen is said.
        draw(trustDialog(cursorOn: true)); read()
        await until(5) { words() != nil }
        model.privacy = true; await wait(0.4)
        let hidden = words()
        await shot("enter-choice-6-privacy.png")
        model.privacy = false
        await until(5) { words() != nil }
        report("in Privacy mode there is no choice, and it comes back with the screen", hidden == nil && words() == "Yes, I trust this folder", "hidden=\(hidden ?? "-") back=\(words() ?? "-")")
        model.disableWrites(); await wait(0.4)
        let off = words()
        model.enableWrites(); await wait(2.6)
        await until(5) { words() != nil }
        report("with sending off there is no choice, and it comes back with the keys", off == nil && words() == "Yes, I trust this folder", "off=\(off ?? "-") back=\(words() ?? "-")")

        // 7. A key, then another agent selected before the screen is read again: the late read leaves the other card's line alone.
        let other = "w93:p2", otherRef = AgentRef.local("w93:p2")
        _ = fake(model, "fake.add_pane", ["pane_id": other, "label": "second-question", "state": "blocked", "agent": "claude", "workspace_id": "ws-w93b"])
        _ = fake(model, "fake.set_screen", ["pane_id": other, "lines": trustDialog(cursorOn: false)])
        await until(30) { model.store.snapshot.agent(other)?.state == .blocked }
        if let a = agent() { model.requestKey(.down, for: a) }
        model.select(otherRef)
        func otherWords() -> String? { model.snapshot.agent(otherRef).flatMap { model.enterChoice(for: $0) }?.words }
        await until(3) { otherWords() != nil }
        await wait(1.5)          // past the first agent's late read
        report("a key's late read for an agent no longer selected leaves the selected one's choice alone", otherWords() == "No, exit", "words=\(otherWords() ?? "-")")
        model.select(ref)
        await until(3) { words() != nil }

        // 8. A message from the compose box ends with Enter: the line is withdrawn as it goes.
        model.compose = "enter check: a message"
        model.send()
        await until(15) { if case .sent? = model.held?.phase { return true }; return false }
        let held = model.promptWatch.choice
        report("a message sent from the compose box withdraws the words until the screen is read again", held?.pane == pane && held?.words == nil, "choice=\(String(describing: held))")
        await until(10) { model.held == nil }
        model.compose = ""
        _ = fake(model, "fake.set_state", ["pane_id": pane, "state": "blocked"])
        draw(trustDialog(cursorOn: true))
        await until(30) { model.snapshot.agent(ref)?.state == .blocked }
        read()
        await until(5) { words() != nil }

        // 9. Two reads of one pane that answer out of order: the newer one stays.
        let gate = DispatchSemaphore(value: 0), calls = Calls()
        let older = trustDialog(cursorOn: false).joined(separator: "\n"), newer = trustDialog(cursorOn: true).joined(separator: "\n")
        let watch = PermissionPromptWatch(reader: { _ in if calls.next() == 1 { _ = gate.wait(timeout: .now() + 20); return older }; return newer }, schedule: WatchSchedule(interval: 600, parallel: 1))
        watch.start(snapshot: { .empty }, followed: { nil }, active: { false })
        watch.readChoice(of: "p")
        await until(5) { calls.count == 1 }
        watch.readChoice(of: "p")
        await until(5) { watch.choice?.words != nil }
        gate.signal()
        await wait(0.5)
        report("of two reads of one pane the one started last is kept, whichever answers last", watch.choice?.words == "Yes, I trust this folder", "words=\(watch.choice?.words ?? "-")")
        watch.stop()

        // 10. The choice is kept in the Agent view; the pictures show its bar.
        model.agentViewEnabled = true; model.mode = .agent
        await wait(1.0)
        report("the choice is still there after the switch to the Agent view", words() == "Yes, I trust this folder", "words=\(words() ?? "-")")
        await shot("enter-choice-7-agent-view.png")
        if let w = Capture.mainWindow() { w.setContentSize(NSSize(width: 1100, height: 700)) }
        draw(permission(long)); read()
        await wait(1.0)
        await shot("enter-choice-8-agent-view-narrow.png")
        if let w = Capture.mainWindow() { w.setContentSize(NSSize(width: 1500, height: 900)) }

        // Leave the stand-in as found.
        _ = fake(model, "fake.set_screen", ["pane_id": pane, "lines": ["\u{25CF} ok"], "freeze": false])
        _ = fake(model, "fake.set_state", ["pane_id": pane, "state": "idle"])
        _ = fake(model, "fake.set_state", ["pane_id": other, "state": "idle"])
    }
}
