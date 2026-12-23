// `--ui-check` steps of slice Q11 for the native reader (README "The native reader", permission asks): the page's permission card on the turns, Allow once and Deny
// with their Undo window, the bar's sentence, and no buttons with writes off. Readers of its own on a made-up conversation, in windows that are never shown, with
// the in-memory stand-in for the reader's permission routes: nothing is read from the reader's server, no real ask is answered, no pane and no network is reached,
// and nothing takes focus.
//   CONN_UI_CHECK_ONLY=native-reader-permissions CONN_TEST_DEFAULTS=<id> ./run.sh --fixture --ui-check     these steps alone
//   CONN_UI_CHECK_SHOT_DIR=<folder>   pictures of the cards at 480 and 300 pt, light and dark
import SwiftUI
import AppKit
import ConnReader

@MainActor
enum NativeReaderPermissionsCheck {
    typealias FX = FakeReaderData

    private static let session = "permcheck"
    private static let otherSession = "permcheckother"
    private static let openID = "p00000000b0b0"
    /// The made-up time of the open ask: just after the fourth turn began.
    private static let askedAt: Double = 1_796_001_830

    private struct Blocked: SendGate {
        func readiness(for entry: LiveIndex.Entry) -> SendReadiness { .refused(SendNames.refusal(state: "blocked", name: SendNames.name(of: entry)) ?? "") }
    }

    private static func link(_ action: String) -> String { "conn-reader:turn?a=perm-\(action)&v=\(openID)" }

    /// A reader of its own on the conversation, with the stand-in as its permission routes, in a borderless window that is never shown.
    private static func open(_ folder: URL, _ stand: FixturePermissions, width: CGFloat, dark: Bool = false, writes: Bool = true,
                             wait: NativeReaderCheck.Wait) async -> (model: ReaderModel, window: NSWindow)? {
        let m = ReaderModel(source: FolderReaderSource(folder: folder), cacheDir: nil)
        if writes { m.writer = FixtureReaderWriter() }
        m.permissions.backend = stand
        let win = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: width, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        win.contentView = m.controller.container
        m.controller.container.frame = NSRect(x: 0, y: 0, width: width, height: 900)
        m.setVisible(true)
        m.show(session: session)
        let last = FX.uid(session, 3)
        _ = await NativeReaderCheck.until(wait, 15) { m.phase == .ready && m.whole && m.controller.turnText(last).contains("Claude asks to run a command") }
        guard m.phase == .ready, m.controller.turnText(last).contains("Claude asks to run a command") else { m.release(); return nil }
        m.controller.container.layoutSubtreeIfNeeded()
        m.controller.scrollToBottom(); m.controller.settle()
        await wait(0.3)
        return (m, win)
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader's permission cards (made-up asks only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let column = model.watch.makeNativeModel?()
        report("native reader permissions: a fixture launch's Reader column and a Watch column ask a stand-in, never the reader",
               model.nativeReader.permissions.backend is FixturePermissions && column?.permissions.backend is FixturePermissions && column?.permissions.writerSource?() != nil,
               "reader=\(String(describing: model.nativeReader.permissions.backend)) column=\(String(describing: column?.permissions.backend))")
        column?.release()

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-permissions-\(getpid())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("live")
        let made = [FX.Conversation(id: session, pane: "Atlas", exchanges: FX.exchanges(id: session, turns: 4, seed: 9)),
                    FX.Conversation(id: otherSession, pane: "Bravo", exchanges: FX.exchanges(id: otherSession, turns: 2, seed: 4))]
        do { try FX.write(made, to: folder) }
        catch { report("native reader permissions: the made-up conversation is written", false, "\(error)"); return }
        let shots = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map { URL(fileURLWithPath: $0) }
        if let shots { try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true) }

        let stand = FixturePermissions(FX.permissionAsks(session: session, at: askedAt))
        guard let (m, win) = await open(folder, stand, width: 480, wait: wait) else {
            report("native reader permissions: the waiting ask is drawn on the conversation", false, "it was not in 15 s"); return
        }
        defer { m.release(); withExtendedLifetime(win) {} }
        let c = m.controller
        let answered = FX.uid(session, 2), last = FX.uid(session, 3)
        let card = c.turnText(last)
        report("native reader permissions: the waiting ask is after the last turn, with the tool, all of its input, Allow once and Deny, and the answered one after its turn",
               ["NEEDS YOU", "Claude asks to run a command", "make test", "Run the tests", "Allow once", "Deny", "covers this one use only", "Claude also offers"].allSatisfy { card.contains($0) }
                   && c.turnText(answered).contains("Answered: Allowed once"),
               "last=\(card.suffix(400))")
        report("native reader permissions: each card is drawn in a box of its own", c.permissionCardFragmentCount() == 2, "boxes=\(c.permissionCardFragmentCount())")

        let bar = MessageBarModel(sender: FixtureSender(), gate: Blocked())
        m.bar = bar
        report("native reader permissions: the message bar points at the card while the ask waits", bar.disabledReason == SendNames.askBlockedReason("Atlas", open: true), "\(bar.disabledReason ?? "nil")")

        func click(_ action: String) -> Bool {
            guard let at = c.offset(ofLink: link(action), inTurn: last) else { return false }
            return c.activate(link: link(action), atOffset: at)
        }
        let allowed = click("allow")
        let held = c.turnText(last)
        let undone = click("undo")
        await wait(3.6)
        let sent = await stand.answers
        report("native reader permissions: Allow once waits with an Undo, and Undo sends nothing",
               allowed && held.contains("Undo 3") && held.contains("Allowing in 3 s") && undone && sent.isEmpty && c.turnText(last).contains("Allow once"),
               "clicked=\(allowed) undone=\(undone) sent=\(sent.count)")

        let denied = click("deny")
        _ = await NativeReaderCheck.until(wait, 8) { c.turnText(last).contains("Answered: Denied") }
        let answers = await stand.answers
        report("native reader permissions: Deny is sent once, for the ask and digest the card showed, and the card then says so",
               denied && answers.count == 1 && answers[0].id == openID && answers[0].shown == "digest-\(openID)" && answers[0].decision == "deny"
                   && c.turnText(last).contains("Answered: Denied") && c.offset(ofLink: link("allow"), inTurn: last) == nil,
               "clicked=\(denied) answers=\(answers.map(\.decision))")
        report("native reader permissions: with nothing waiting the bar says the blocked words again",
               bar.disabledReason == SendNames.askBlockedReason("Atlas", open: false), "\(bar.disabledReason ?? "nil")")

        await stand.set(FX.permissionAsks(session: session, at: askedAt))
        if let (off, offWindow) = await open(folder, stand, width: 480, writes: false, wait: wait) {
            report("native reader permissions: with the writes setting off the card shows the ask and no button",
                   off.controller.turnText(last).contains("Writes are off") && off.controller.offset(ofLink: link("allow"), inTurn: last) == nil, "")
            off.release(); withExtendedLifetime(offWindow) {}
        } else {
            report("native reader permissions: with the writes setting off the card shows the ask and no button", false, "it did not open")
        }

        // A Watch column that another conversation takes, or that closes, sends nothing it was holding: its web twin's page is loaded again or gone.
        for closing in [false, true] {
            let name = "native reader permissions: a Watch column \(closing ? "that closes" : "another conversation takes") sends no held answer"
            await stand.set(FX.permissionAsks(session: session, at: askedAt))
            guard let (col, colWindow) = await open(folder, stand, width: 480, wait: wait) else { report(name, false, "it did not open"); continue }
            let pane = NativeColumnPane(model: col, session: session, message: nil, hidden: false)
            let before = await stand.answers.count
            let pressed = col.controller.offset(ofLink: link("allow"), inTurn: last).map { col.controller.activate(link: link("allow"), atOffset: $0) } ?? false
            if closing { pane.letGo() } else { pane.show(session: otherSession, message: nil, reload: true) }
            await wait(3.6)
            let after = await stand.answers.count
            report(name, pressed && after == before, "pressed=\(pressed) sent=\(after - before)")
            pane.letGo(); withExtendedLifetime((col, colWindow)) {}
        }

        guard let shots else { return }
        for (width, dark) in [(CGFloat(480), false), (480, true), (300, false), (300, true)] {
            guard let (shown, window) = await open(folder, stand, width: width, dark: dark, wait: wait) else { continue }
            await Capture.window(to: shots.appendingPathComponent("permissions-\(Int(width))-\(dark ? "dark" : "light").png"), webSnapshots: false, of: window)
            shown.release()
        }
    }
}
