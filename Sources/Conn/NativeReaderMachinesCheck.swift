// `--ui-check` steps for another machine's conversation in the native reader (multi-machine slice X1, README "The native reader", *Other machines'
// conversations*). Everything runs in this process on made-up conversations in a temporary folder (`FakeReaderData`, the far conversations and one of
// this machine's with the same words). The star and the marks go to a recording stand-in writer and the bar to a recording stand-in sender: no reader
// route, no pane, no other machine and no network is ever reached.
//   CONN_UI_CHECK_ONLY=native-reader-machines CONN_TEST_DEFAULTS=<id> ./run.sh --fixture --native-reader --ui-check     these steps alone
//   CONN_UI_CHECK_SHOT_DIR=<folder>                                                                                      pictures, light and dark, wide and 300 pt
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderMachinesCheck {
    typealias FX = FakeReaderData
    private static let localID = "00000000-0000-4000-8000-00000000fa0a"

    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    /// The reader in a column of `width` pt, in a window that is never shown. `lines` is the iPhone's header, which says the machine lines itself.
    /// `column` is a Watch column, which has no picker and no star.
    private static func narrowShot(_ name: String, folder: URL, session: String, dark: Bool, width: CGFloat = 300, lines: Bool = false, column: Bool = false, wait: NativeReaderCheck.Wait) async {
        guard let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let m = ReaderModel(source: FolderReaderSource(folder: folder), cacheDir: nil)
        m.writer = FixtureReaderWriter()
        m.bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: FixtureSender(), gate: OpenSendGate())
        m.showsMachineLines = lines
        if column { m.hasPicker = false }
        m.show(session: session)
        _ = await NativeReaderCheck.until(wait, 15) { m.phase == .ready && m.whole }
        let win = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: width, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: ReaderView(model: m))
        win.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        for _ in 0..<3 { host.layoutSubtreeIfNeeded(); m.controller.scrollToBottom(); m.controller.settle(); await wait(0.2) }
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name), webSnapshots: false, of: win)
        m.release()
    }

    /// The links in the text that would act on this Mac: a file, or a button for a mark, the bar or a sheet.
    private static func acting(_ controller: ReaderController) -> [String] {
        let prefixes = ["conn-reader:file"] + ["pin", "hide", "queue", "reply", "sheet"].map { "conn-reader:turn?a=\($0)" }
        var out: [String] = []
        let storage = controller.storage
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { v, _, _ in
            let link = (v as? URL)?.absoluteString ?? (v as? String) ?? ""
            if prefixes.contains(where: link.hasPrefix) { out.append(link) }
        }
        return out
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader's other machines (made-up conversations only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let reader = model.nativeReader, c = reader.controller
        let saved = (on: model.nativeReaderOn, web: model.showWeb, tab: model.webTab, appearance: model.appearance, follows: model.readerFollows,
                     source: reader.source, writer: reader.writer, bar: reader.bar, lines: reader.showsMachineLines)
        let until = NativeReaderCheck.until

        report("native reader machines: Conn's header leaves the machine lines to the window's title bar", !saved.lines, "showsMachineLines=\(saved.lines)")

        model.nativeReaderOn = true
        if model.watchOn { model.watchOn = false }
        model.showWeb = true; model.webTab = .reader
        model.appearance = .light
        model.readerFollows = false   // no agent selection moves the column off this check's conversations
        await wait(1.0)

        let base = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-machines-\(getpid())")
        let dir = base.appendingPathComponent("live")
        let local = FX.Conversation(id: localID, pane: "far-review", exchanges: FX.farExchanges(id: localID), outputs: FX.farOutputs(id: localID), entryFields: ["pane": ["label": "far-review", "live": true]])
        try? FX.write([local] + FX.farConversations(), to: dir, machines: FX.fixtureMachines())
        reader.source = FolderReaderSource(folder: dir)
        let writer = FixtureReaderWriter(), sender = FixtureSender()
        reader.writer = writer
        let bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: sender, gate: OpenSendGate())
        reader.bar = bar

        func show(_ session: String) async {
            reader.show(session: session)
            _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == session }
            c.scrollToBottom(); c.settle(); await wait(0.5)
        }

        // 1. A conversation of this machine first: the bar, the buttons and the path links are there, so what follows is not of a text that had none.
        await show(localID)
        let here = acting(c)
        report("native reader machines: a conversation of this machine has its bar, its buttons and its path links",
               reader.farMachine == nil && bar.boxEnabled && reader.canStar && here.contains(ReaderController.fileLink(forPath: FX.farPath)) && here.contains { $0.contains("a=pin") }, "far=\(reader.farMachine ?? "no") acting=\(here.count)")

        // 2. Another machine's conversation: it opens, and says which machine it is on.
        await show(FX.farSession)
        report("native reader machines: another machine's conversation opens and names its machine",
               reader.phase == .ready && reader.turnCount == 3 && reader.farMachine == FX.farUpMachine && reader.machines.count == 4 && c.uids.count == 3, "phase=\(reader.phase) turns=\(reader.turnCount) far=\(reader.farMachine ?? "none")")
        let rows = reader.pickerSections.flatMap(\.rows)
        let upRow = rows.first { $0.id == FX.farSession }?.text ?? "", downRow = rows.first { $0.id == FX.farDownSession }?.text ?? ""
        report("native reader machines: the picker leads a far row with its machine and says what it last reported",
               upRow.hasPrefix("lab-1 \u{00B7} Working \u{00B7} far-review") && downRow.hasPrefix("lab-2 \u{00B7} unknown since "), "up=\(upRow) down=\(downRow)")
        report("native reader machines: no button and no path link acts on this Mac", acting(c).isEmpty, "acting=\(acting(c))")
        await shot(model, "native-reader-machines-far-light.png")

        // 3. Nothing is sent, starred or marked.
        bar.text = "are you there"
        bar.press()
        _ = bar.handle(.enter)
        await reader.toggleStar()
        await reader.marks.toggle(.pin, uid: FX.uid(FX.farSession, 0), part: .reply)
        await wait(0.4)
        let sent = await sender.calls.count, wrote = await writer.calls.count
        report("native reader machines: the bar says why it is read only and nothing is sent, starred or pinned",
               bar.disabledReason == "Read only: this conversation is on lab-1. Send from the web reader page." && !bar.canSend && !reader.canStar
               && reader.starDisabledReason?.hasPrefix("lab-1 keeps the stars") == true && sent == 0 && wrote == 0, "reason=\(bar.disabledReason ?? "none") sent=\(sent) wrote=\(wrote)")

        // 4. A step's output is read from that machine's file.
        reader.openStep(0, atTurn: c.uids.firstIndex(of: FX.uid(FX.farSession, 0)) ?? 0)
        _ = await until(wait, 10) { if case .ready = reader.stepOutputs { return true }; return false }
        let output = reader.sheetContent?.output.contains { if case .code(let text, _) = $0 { return text.contains("12 passed") }; return false } == true
        report("native reader machines: a step's output opens", output, "outputs=\(reader.stepOutputs)")
        await wait(0.6)
        await shot(model, "native-reader-machines-step-light.png")
        reader.closeStep()
        await wait(0.4)

        // 5. A machine that does not answer.
        await show(FX.farDownSession)
        report("native reader machines: a conversation of a machine that does not answer says since when, and that nothing is queued",
               reader.farMachine == FX.farDownMachine && bar.disabledReason?.hasPrefix("Read only: lab-2 is not reachable since ") == true
               && bar.disabledReason?.hasSuffix("Nothing is queued for it.") == true, "reason=\(bar.disabledReason ?? "none")")
        await shot(model, "native-reader-machines-down-light.png")

        // 6. Pictures: dark, and a column of 300 pt, with and without the header's own machine lines (the iPhone's).
        await show(FX.farSession)
        model.appearance = .dark; await wait(0.8)
        c.scrollToBottom(); c.settle(); await wait(0.4)
        await shot(model, "native-reader-machines-far-dark.png")
        await show(FX.farDownSession)
        await shot(model, "native-reader-machines-down-dark.png")
        model.appearance = .light; await wait(0.6)
        await narrowShot("native-reader-machines-300-far-light.png", folder: dir, session: FX.farSession, dark: false, wait: wait)
        await narrowShot("native-reader-machines-300-down-dark.png", folder: dir, session: FX.farDownSession, dark: true, wait: wait)
        await narrowShot("native-reader-machines-300-watch-light.png", folder: dir, session: FX.farSession, dark: false, column: true, wait: wait)
        await narrowShot("native-reader-machines-360-lines-light.png", folder: dir, session: FX.farDownSession, dark: false, width: 360, lines: true, wait: wait)
        await narrowShot("native-reader-machines-360-lines-dark.png", folder: dir, session: FX.farSession, dark: true, width: 360, lines: true, wait: wait)

        // 7. Back on this machine the bar and the buttons are as they were.
        await show(localID)
        report("native reader machines: back on this machine the bar, the buttons and the links are there again",
               reader.farMachine == nil && bar.boxEnabled && bar.disabledReason == nil && acting(c).count == here.count, "far=\(reader.farMachine ?? "no") acting=\(acting(c).count) of \(here.count)")

        // Back as it was.
        try? FileManager.default.removeItem(at: base)
        reader.source = saved.source
        reader.writer = saved.writer
        reader.bar = saved.bar
        model.readerFollows = saved.follows
        model.appearance = saved.appearance
        model.webTab = saved.tab
        model.showWeb = saved.web
        model.nativeReaderOn = saved.on
    }
}
