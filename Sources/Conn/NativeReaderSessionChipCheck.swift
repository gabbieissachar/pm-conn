// Parity row 83: the message bar's session chip, on the real reader views. `--ui-check` group `native-reader-session-chip`: readers of its own on made-up
// sessions, with a stand-in for the reader's `state` route, in windows that are never shown. With `CONN_UI_CHECK_SHOT_DIR` it saves the chip and its
// card, light and dark, at a computer's width and a phone's. It never reaches the reader or Herdr, and posts no event.
import AppKit
import ConnReader
import SwiftUI

@MainActor
enum NativeReaderSessionChipCheck {
    typealias FX = FakeReaderData
    private static let claude = "session-chip-claude", codex = "session-chip-codex", fresh = "session-chip-new", silent = "session-chip-none"
    private static let height: CGFloat = 640

    /// A folder's reader that also answers `state`.
    private final class Source: ReaderRouteSource, @unchecked Sendable {
        let folder: FolderReaderSource
        private let lock = NSLock()
        private var answer = ""
        init(_ folder: URL) { self.folder = FolderReaderSource(folder: folder) }
        /// The sessions whose panes are listed, each with its folder.
        func list(_ panes: [String: String]) {
            let listed = panes.map { #""\#($0.key)": {"label": "Atlas", "status": "idle", "folder": "\#($0.value)"}"# }.joined(separator: ",")
            lock.withLock { answer = #"{"status": "ok", "panes": {\#(listed)}}"# }
        }
        func index() async throws -> LiveIndex { try await folder.index() }
        func object(_ path: String) async throws -> Data { try await folder.object(path) }
        func route(_ path: String) async throws -> Data {
            guard path == "/api/transcript-reader/state" else { throw ReaderSourceError.status(404) }
            return Data(lock.withLock { answer }.utf8)
        }
    }

    private struct Open {
        let model: ReaderModel
        let chip: SessionChipExtension
        let window: NSWindow
        let host: NSView
        let surface: BarDictationSurface?
    }

    private static func write(_ folder: URL, percent: Int, rolls: Int) throws {
        func made(_ id: String, _ pane: String, _ runs: [String: Any]?) -> FX.Conversation {
            FX.Conversation(id: id, pane: pane, exchanges: FX.exchanges(id: id, turns: 3, seed: 11), entryFields: runs.map { ["runs_on": $0] } ?? [:])
        }
        try FX.write([made(claude, "Atlas", ["folder": "~/.claude-second", "model": "claude-sonnet-5-6", "effort": "xhigh", "percent": percent, "tokens": 293_000,
                                             "rolls": rolls, "summaries": 1]),
                      made(codex, "Cedar", ["model": "gpt-5.6-luna", "effort": "high", "tokens": 54_400, "window": 272_000, "summaries": 0]),
                      made(fresh, "Delta", ["folder": "~/.claude"]),
                      made(silent, "Echo", nil)], to: folder)
    }

    private static func open(_ model: AppModel, _ source: Source, _ session: String, width: CGFloat, dark: Bool, wait: NativeReaderCheck.Wait) async -> Open? {
        let m = ReaderModel(source: source, cacheDir: nil)
        m.writer = FixtureReaderWriter()
        let bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: FixtureSender(), gate: OpenSendGate())
        let surface = BarDictationSurface.plug(into: bar, controller: model.dictation)  // so the line has EN, as the app's does
        m.bar = bar
        guard let chip = bar.extensions.compactMap({ $0 as? SessionChipExtension }).first else { return nil }
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: ReaderView(model: m))
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        m.setVisible(true)
        m.show(session: session)
        _ = await NativeReaderCheck.until(wait, 15) { m.phase == .ready && m.whole }
        guard m.phase == .ready, m.whole else { m.release(); return nil }
        await m.readPanes()
        await settle(m, host, wait: wait)
        return Open(model: m, chip: chip, window: window, host: host, surface: surface)
    }

    private static func settle(_ m: ReaderModel, _ host: NSView, wait: NativeReaderCheck.Wait) async {
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            m.controller.scrollToBottom(); m.controller.settle()
            await wait(0.2)
        }
    }

    private static func close(_ open: Open) {
        open.surface?.leave()
        open.model.release()
        open.window.contentView = nil
    }

    /// Where the chip or the card is drawn, in the window (from the bottom left), or nil when it is not.
    private static func place(_ part: String, in view: NSView) -> NSRect? {
        if view.identifier?.rawValue == "native-reader-bar-runs-\(part)" { return view.convert(view.bounds, to: nil) }
        for sub in view.subviews { if let found = place(part, in: sub) { return found } }
        return nil
    }

    private static func line(_ chip: SessionChipExtension) -> String {
        guard let said = chip.said else { return "" }
        let parts = SessionChip.parts(said, narrow: chip.narrow)
        return parts.account + SessionChipView.rest(parts)
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader's session chip (made-up sessions only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        report("session chip: the Reader column's bar has it", model.nativeReader.bar?.extensions.contains { $0 is SessionChipExtension } == true, "")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-session-chip-\(getpid())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("live")
        do { try write(folder, percent: 73, rolls: 2) }
        catch { report("session chip: the made-up sessions are written", false, "\(error)"); return }
        let source = Source(folder)
        let panes = [claude: "~/.claude-second", codex: "", fresh: "~/.claude", silent: ""]
        source.list(panes)

        guard let wide = await open(model, source, claude, width: 720, dark: false, wait: wait) else {
            report("session chip: a reader of the check's own opens the conversation", false, "it did not"); return
        }
        report("session chip: it reads account, model, effort, context and roll-overs", line(wide.chip) == "second \u{00B7} sonn5.6 \u{00B7} xhigh \u{00B7} 73% \u{00B7} \u{21BB} 2"
               && wide.chip.said?.dim == false && !wide.chip.narrow, "line=\(line(wide.chip))")
        let chipPlace = place("chip", in: wide.host)
        let rowEnd = wide.chip.rowEnd  // Copy stands between the chip and it
        report("session chip: it is drawn in the line of actions, 18 high", chipPlace.map { abs($0.height - SessionChipView.height) < 1 && $0.minX > 0 && $0.maxX < rowEnd - 20 } == true,
               "chip=\(String(describing: chipPlace)) rowEnd=\(rowEnd)")
        report("session chip: no card until asked for", place("card", in: wide.host) == nil, "")
        let rowPlace = place("row", in: wide.host)  // the column the card's Esc goes by
        report("session chip: the row's own view spans the line", rowPlace.map { abs($0.width - wide.chip.rowWidth) < 1 && abs($0.maxX - rowEnd) < 1 } == true,
               "row=\(String(describing: rowPlace)) width=\(wide.chip.rowWidth) end=\(rowEnd)")

        wide.chip.press()
        await settle(wide.model, wide.host, wait: wait)
        let cardPlace = place("card", in: wide.host)
        report("session chip: a press holds the card above the chip, its right edge on the row's",
               chipPlace.map { chip in cardPlace.map { abs($0.minY - chip.maxY - 6) < 2 && abs($0.maxX - rowEnd) < 2 && abs($0.width - 300) < 1 && $0.height > 150 && $0.maxY < height } == true } == true,
               "chip=\(String(describing: chipPlace)) card=\(String(describing: cardPlace)) rowEnd=\(rowEnd)")
        let over = cardPlace.flatMap { wide.host.hitTest(NSPoint(x: $0.midX, y: $0.midY)) }
        report("session chip: the card lies over the conversation", over != nil && over?.isDescendant(of: wide.model.controller.container) == false,
               "hit=\(String(describing: over.map { type(of: $0) }))")
        wide.chip.press()
        await settle(wide.model, wide.host, wait: wait)
        report("session chip: a second press shuts the card", place("card", in: wide.host) == nil && !wide.chip.isOpen, "")

        // A new percentage and a roll-over: the home's record changed, and no log did.
        do { try write(folder, percent: 9, rolls: 3) } catch { report("session chip: the changed list is written", false, "\(error)") }
        await wide.model.pollOnce()
        report("session chip: a new percentage and roll-over show by themselves", line(wide.chip).hasSuffix("9% \u{00B7} \u{21BB} 3"), "line=\(line(wide.chip))")

        source.list([:])
        await wide.model.readPanes()
        report("session chip: with no pane it keeps its words, dimmed", wide.chip.said?.dim == true && line(wide.chip).hasPrefix("second \u{00B7} sonn5.6"),
               "line=\(line(wide.chip)) dim=\(String(describing: wide.chip.said?.dim))")
        source.list(panes)
        close(wide)

        for (session, name, expected) in [(codex, "a Codex session is measured over its window", "luna5.6 \u{00B7} high \u{00B7} 20%"),
                                          (fresh, "a new session shows its account alone", "work"),
                                          (silent, "a session with nothing to say has no chip", "")] {
            guard let other = await open(model, source, session, width: 720, dark: false, wait: wait) else { report("session chip: \(name)", false, "it did not open"); continue }
            report("session chip: \(name)", line(other.chip) == expected && (place("chip", in: other.host) == nil) == expected.isEmpty, "line=\(line(other.chip))")
            close(other)
        }

        // A Watch column: the column class itself takes the picker away, and the chip with it.
        let column = ReaderModel(source: source, cacheDir: nil)
        column.bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: FixtureSender(), gate: OpenSendGate())
        let pane = NativeColumnPane(model: column, session: claude, message: nil, hidden: false)
        _ = await NativeReaderCheck.until(wait, 15) { column.phase == .ready && column.whole }
        await column.readPanes()
        let columnChip = column.bar?.extensions.compactMap { $0 as? SessionChipExtension }.first
        report("session chip: a Watch column has none", column.phase == .ready && columnChip != nil && columnChip?.said == nil, "said=\(String(describing: columnChip?.said))")
        pane.letGo()

        guard let phone = await open(model, source, claude, width: 390, dark: false, wait: wait) else { report("session chip: a phone's width", false, "it did not open"); return }
        report("session chip: a phone's width shows the model and the context", phone.chip.narrow && line(phone.chip) == "sonn5.6 \u{00B7} 9%", "line=\(line(phone.chip))")
        close(phone)

        guard let shots = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map({ URL(fileURLWithPath: $0) }) else { return }
        try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        do { try write(folder, percent: 73, rolls: 2) } catch { return }
        for (width, size) in [(CGFloat(720), "computer"), (390, "phone")] {
            for dark in [false, true] {
                let look = dark ? "dark" : "light"
                source.list(panes)
                guard let shown = await open(model, source, claude, width: width, dark: dark, wait: wait) else { continue }
                await Capture.window(to: shots.appendingPathComponent("session-chip-\(size)-\(look).png"), webSnapshots: false, of: shown.window)
                shown.chip.press()
                await settle(shown.model, shown.host, wait: wait)
                await Capture.window(to: shots.appendingPathComponent("session-card-\(size)-\(look).png"), webSnapshots: false, of: shown.window)
                shown.chip.press()
                source.list([:])
                await shown.model.readPanes()
                await settle(shown.model, shown.host, wait: wait)
                await Capture.window(to: shots.appendingPathComponent("session-chip-no-pane-\(size)-\(look).png"), webSnapshots: false, of: shown.window)
                close(shown)
            }
        }
        source.list(panes)
        for (session, name) in [(fresh, "new-session"), (codex, "codex")] {
            guard let shown = await open(model, source, session, width: 720, dark: false, wait: wait) else { continue }
            if session == codex { shown.chip.press(); await settle(shown.model, shown.host, wait: wait) }
            await Capture.window(to: shots.appendingPathComponent("session-\(name)-computer-light.png"), webSnapshots: false, of: shown.window)
            close(shown)
        }
    }
}
