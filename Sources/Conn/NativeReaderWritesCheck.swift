// `--ui-check` steps for slice Q1 of the native reader: sending you can use (README "The native reader", "Writes"; ROADMAP N218):
//   CONN_UI_CHECK_ONLY=native-reader-q1 CONN_TEST_DEFAULTS=<id> ./build.sh && ./run.sh --fixture --native-reader --ui-check     these steps alone (also part of the full run)
//   CONN_UI_CHECK_SHOT_DIR=<folder>                                                                                         pictures: the reader with writes on and off, and the header with each badge word,
//                                                                                                                           light and dark, 480 and 300 pt (`q1-<width>-<light|dark>-<on|off|offline|connecting>.png`)
// What it proves, all on made-up conversations in a fixture launch (the writer and the sender are the stand-ins that send nothing: no pane, no reader route and no network is reached):
// writes are on at launch with nothing set; one call (`setNativeReaderWrites`, what the Reader menu's command calls) turns them off in the running reader, saves the choice to the
// launch's own test domain and shows it in Settings as what runs; the bar's Turn on and the Settings switch end in the same state; the bar keeps its draft across the switch; a Watch
// column's bar follows; the star, the marks and the sheet say the one sentence. A SwiftUI Button cannot be pressed in a test launch (Test notes), so Turn on and the menu command are
// the model calls their buttons make; the real presses are part of the owner's hand check. Everything is put back at the end.
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderWritesCheck {
    /// A gate that is always ready and says one raw state, so the "To X" line has a state to name.
    struct StateGate: SendGate {
        let state: String
        func readiness(for entry: LiveIndex.Entry) -> SendReadiness { .ready(SendNames.name(of: entry)) }
        func stateWord(for entry: LiveIndex.Entry) -> String? { state }
    }

    /// A source that answers, fails or waits as it is told, for the badge's `offline` and `connecting`.
    actor ProbeSource: ReaderSource {
        enum Mode { case ok, fail, hang }
        private let inner: FolderReaderSource
        private var mode: Mode = .ok
        init(folder: URL) { inner = FolderReaderSource(folder: folder) }
        func set(_ m: Mode) { mode = m }
        func index() async throws -> LiveIndex {
            switch mode {
            case .ok: return try await inner.index()
            case .fail: throw URLError(.cannotConnectToHost)
            case .hang:
                while mode == .hang { try await Task.sleep(nanoseconds: 100_000_000) }
                return try await inner.index()
            }
        }
        func object(_ path: String) async throws -> Data { try await inner.object(path) }
    }

    enum Look: String { case on, off, offline, connecting }

    /// The reader as a column of `width` points in a window that is never shown: a model of its own on made-up data, so the Reader column's own text view stays where it is.
    private static func picture(_ look: Look, width: CGFloat, dark: Bool, folder: URL, shots: URL, wait: NativeReaderCheck.Wait) async {
        let a = FakeReaderData.barSessions[0]
        let probe = ProbeSource(folder: folder)
        let m = ReaderModel(source: probe, cacheDir: nil)
        m.writesMaker = { WritesKit(writer: FixtureReaderWriter(), sender: FixtureSender()) }
        m.bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: nil, gate: StateGate(state: "working"))
        m.setWrites(look != .off, saving: false)
        if look == .connecting { await probe.set(.hang) }
        m.show(session: a)
        if look != .connecting {
            _ = await NativeReaderCheck.until(wait, 15) { m.phase == .ready && m.whole }
            m.bar?.refresh()
        }
        // After an answered read the badge says offline once reads have failed for 8 s, as the page's does.
        if look == .offline { await probe.set(.fail); await m.pollOnce(); await wait(8.5); await m.pollOnce() }
        if look == .off { m.bar?.text = "Looks good, ship it" }
        let height: CGFloat = 520
        let win = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: ReaderView(model: m))
        win.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        win.ignoresMouseEvents = true
        win.orderFront(nil)   // a button drawn as glass (Send) shows only in a window that is ordered front; it is far off every screen at (-20000, -20000), as the Settings check's windows are
        host.layoutSubtreeIfNeeded()
        m.controller.settle()
        await wait(0.6)
        host.layoutSubtreeIfNeeded(); m.controller.settle()
        await Capture.window(to: shots.appendingPathComponent("q1-\(Int(width))-\(dark ? "dark" : "light")-\(look.rawValue).png"), webSnapshots: false, of: win)
        win.orderOut(nil)
        await probe.set(.ok)
        m.release()
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the Q1 steps (made-up conversations only; run with --fixture)"); return }
        let reader = model.nativeReader
        let d = AppModel.defaults
        let key = ReaderSwitch.writes.key
        let standard = UserDefaults.standard
        let savedBefore = d.object(forKey: key)
        let standardBefore = standard.object(forKey: key) as? Bool
        let settings = model.readerSettings
        let originalLive = settings.liveWrites
        let wasOn = reader.canWrite
        let sourceBefore = reader.source
        defer {
            reader.source = sourceBefore
            reader.setWrites(true, saving: false)
            if let v = savedBefore { d.set(v, forKey: key) } else { d.removeObject(forKey: key) }
            settings.applyLive(writes: true)
            settings.liveWrites = originalLive
        }
        func saved() -> Bool? { d.object(forKey: key) as? Bool }
        func line() -> String { settings.state.writes.stateLine }
        let off = "Running now: sending and changes off. After relaunch: sending and changes off."
        let on = "Running now: sending and changes allowed. After relaunch: sending and changes allowed."
        // A conversation in the Reader column, so the star, the marks and the bar have one to speak for (a made-up one, from a folder of this check's own).
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-q1-live-\(UUID().uuidString)")
        try? FakeReaderData.write(FakeReaderData.barConversations(), to: folder)
        reader.source = FolderReaderSource(folder: folder)
        let a = FakeReaderData.barSessions[0]
        reader.show(session: a)
        _ = await NativeReaderCheck.until(wait, 15) { reader.phase == .ready && reader.session == a && reader.bar?.conversation == a }

        // 1. The launch: nothing set, so writes are on, through the stand-ins that send nothing. The same state through every door.
        report("Q1: a fixture launch with nothing set starts with writes on, through the stand-in writer and sender",
               wasOn && reader.writer is FixtureReaderWriter && reader.bar?.sender is FixtureSender && !(reader.bar?.sender is HTTPReaderSender) && reader.marks.writesEnabled && reader.phase == .ready && reader.canStar,
               "canWrite=\(wasOn) writer=\(reader.writer.map { "\(type(of: $0))" } ?? "none") sender=\(reader.bar?.sender.map { "\(type(of: $0))" } ?? "none")")
        report("Q1: the menu's check mark and Settings' switch say the same as the reader (on)", model.nativeReaderWritesOn && settings.state.writes.isOn && settings.running.writes.value, "menu=\(model.nativeReaderWritesOn) settings=\(settings.state.writes.isOn)")

        // 2. The Reader menu's command, as the model call it makes: off in the running reader, saved, and Settings shows what runs.
        report("Q1: turning writes off through the menu's call says it stands as asked", model.setNativeReaderWrites(false), "")
        report("Q1: with writes off the writer and the sender are gone, the star and the marks say the one sentence, and the bar says it in one line",
               reader.writer == nil && reader.bar?.sender == nil && !reader.canWrite && reader.starDisabledReason == WritesWords.controlOff && !reader.marks.canWrite && reader.bar?.disabledReason == WritesWords.barOff
                   && reader.answerSheet.sendReason == WritesWords.controlOff,
               "star=\(reader.starDisabledReason ?? "none") bar=\(reader.bar?.disabledReason ?? "none") sheet=\(reader.answerSheet.sendReason ?? "none")")
        report("Q1: the choice is saved to the launch's own domain and the person's own domain was not written",
               saved() == false && (standard.object(forKey: key) as? Bool) == standardBefore, "saved=\(String(describing: saved())) standard=\(String(describing: standard.object(forKey: key)))")
        report("Q1: Settings shows what runs (off, decided by the saved value) with no relaunch pending, and the menu and the switch agree",
               line() == off && !settings.state.writes.needsRelaunch && !settings.state.writes.isOn && !model.nativeReaderWritesOn, "\(line()) pending=\(settings.state.writes.needsRelaunch)")

        // 3. A Watch column's bar follows the Reader column's sender, and its Turn on turns the Reader column's writes on.
        let column = model.columnMessageBar()
        column?.setConversation(reader.bar?.entry)
        report("Q1: a Watch column's bar is off while the Reader column's writes are off, and offers Turn on", column?.sender == nil && column?.disabledReason == WritesWords.barOff, "sender=\(column?.sender.map { "\(type(of: $0))" } ?? "none")")

        // 4. The draft is kept across the switch, and the bar's Turn on button's action turns writes on again.
        let bar = reader.bar
        let draftBefore = bar?.text ?? ""
        bar?.text = "typed while writes were off"
        report("Q1: with writes off the box takes typing and Send stays dim", bar?.boxEnabled == true && bar?.text == "typed while writes were off" && bar?.canSend == false, "boxEnabled=\(String(describing: bar?.boxEnabled))")
        bar?.turnOn()
        report("Q1: the bar's Turn on turns writes on, saves it, and the draft is still there",
               reader.canWrite && reader.bar?.sender is FixtureSender && bar?.text == "typed while writes were off" && saved() == true && line() == on && model.nativeReaderWritesOn,
               "canWrite=\(reader.canWrite) saved=\(String(describing: saved())) \(line())")
        report("Q1: the Watch column's bar follows the sender back on", column?.sender is FixtureSender && column?.writesOff == false, "sender=\(column?.sender.map { "\(type(of: $0))" } ?? "none")")
        bar?.text = draftBefore

        // 5. Settings' own switch is live: the same state as the menu, and the line stays true.
        settings.set(.writes, false)
        report("Q1: Settings' switch turns writes off at once in the running reader, with the line true and no relaunch row",
               !reader.canWrite && line() == off && !settings.state.writes.needsRelaunch && saved() == false && !model.nativeReaderWritesOn, "canWrite=\(reader.canWrite) \(line()) pending=\(settings.state.writes.needsRelaunch)")
        settings.set(.writes, true)
        report("Q1: Settings' switch turns them on again, and the menu's state is the same",
               reader.canWrite && line() == on && !settings.state.writes.needsRelaunch && saved() == true && model.nativeReaderWritesOn && reader.bar?.sender is FixtureSender, "canWrite=\(reader.canWrite) \(line())")

        // 6. The badge's words follow the model (the four words themselves are unit-tested), and the "To X" line is the page's.
        let words = ReaderBadge.word(canWrite: reader.canWrite, syncFailing: reader.badgeOffline, connecting: reader.connecting)
        report("Q1: the Reader column's badge says live while it can write and read", words == "live", "word=\(words)")
        if let entry = reader.bar?.entry {
            // The Mac's own gate gives Herdr's raw state, which the bar's line turns into the page's words.
            let states = [AgentState.working, .blocked, .done, .idle, .unknown].map { st in HerdrSendGate { _ in st }.stateWord(for: entry) }
            report("Q1: the Mac's gate gives Herdr's raw state for the To line, and none when the app cannot tell the agent",
                   states == ["working", "blocked", "done", "idle", "unknown"] && HerdrSendGate { _ in nil }.stateWord(for: entry) == nil, "states=\(states.map { $0 ?? "nil" })")
        }
        model.setNativeReaderWrites(false)
        report("Q1: and read-only with writes off", ReaderBadge.word(canWrite: reader.canWrite, syncFailing: false, connecting: false) == "read-only", "canWrite=\(reader.canWrite)")
        model.setNativeReaderWrites(true)

        // 7. Pictures, when asked for: each look at 480 and 300 pt, light and dark, on the bar's made-up conversation with a gate that says "working".
        if let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map({ URL(fileURLWithPath: $0) }) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-q1-\(UUID().uuidString)")
            try? FakeReaderData.write(FakeReaderData.barConversations(), to: data)
            try? FakeReaderData.write(FakeReaderData.barConversations(), to: dir.appendingPathComponent("q1-data"))   // the page's stand-in draws the same files
            for width in [CGFloat(480), 300] {
                for dark in [false, true] {
                    for look in [Look.on, .off, .offline, .connecting] { await picture(look, width: width, dark: dark, folder: data, shots: dir, wait: wait) }
                }
            }
            try? FileManager.default.removeItem(at: data)
        }
        try? FileManager.default.removeItem(at: folder)
    }
}
