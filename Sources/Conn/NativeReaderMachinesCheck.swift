// `--ui-check` steps for another machine's conversation in the native reader (multi-machine slices X1 and X2, README "The native reader", *Other
// machines' conversations*). Everything runs in this process on made-up conversations in a temporary folder (`FakeReaderData`, the far conversations
// and one of this machine's with the same words). The star goes to a recording stand-in writer, the marks to stand-in stores, the files come from
// a stand-in, and the bar and the far answer sheet send to a recording stand-in sender: no reader route, no pane, no other machine and no network is
// ever reached.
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
    private static func narrowShot(_ name: String, folder: URL, session: String, dark: Bool, width: CGFloat = 300, lines: Bool = false, column: Bool = false, unconfirmed: Bool = false, apart: Bool = false, warned: Bool = false, wait: NativeReaderCheck.Wait) async {
        guard let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let m = ReaderModel(source: FixtureDocumentSource(FolderReaderSource(folder: folder)), cacheDir: nil)
        m.writer = FixtureReaderWriter()
        m.marks.backend = FixtureMarks(pins: [Mark(key: MarksStore.key(FX.uid(FX.farSession, 2), .reply), conv: FX.farSession, at: 1, stamp: 2, machine: FX.farUpMachine)],
                                       stars: [Star(conv: FX.farSession, starred: 3, machine: FX.farUpMachine)])
        let sender = FixtureSender()
        let storage = MemoryDraftStorage()
        m.bar = MessageBarModel(drafts: DraftStore(storage: storage), sender: sender, gate: OpenSendGate())
        m.showsMachineLines = lines
        if column { m.hasPicker = false }
        m.show(session: session)
        _ = await NativeReaderCheck.until(wait, 15) { m.phase == .ready && m.whole }
        // The line with Retry, which needs a send that got no answer; `apart` writes on while it is out.
        if unconfirmed || apart, let bar = m.bar {
            await sender.answerFar { _ in .noAnswer }
            bar.holdSeconds = 0.1
            bar.text = "are you there"
            bar.press()
            if apart { bar.sendNow(); bar.text = "one more thing" }
            _ = await NativeReaderCheck.until(wait, 10) { bar.canRetry }
        }
        // The Undo line that warns: the same words went with a photo before and got no answer.
        if warned, let bar = m.bar {
            await sender.answerFar { _ in .noAnswer }
            _ = await KeptSends(storage: storage).deliver(FarSend(session: session, machine: FX.farUpMachine, sendID: FarSend.newID(), text: "are you there"),
                                                          photos: [KeptSends.PhotoName(name: "earlier.png", size: 1)], machine: "lab-1", using: sender)
            bar.holdSeconds = 60
            bar.text = "are you there"
            bar.press()
        }
        let win = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: width, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: ReaderView(model: m))
        win.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        for _ in 0..<3 { host.layoutSubtreeIfNeeded(); m.controller.scrollToBottom(); m.controller.settle(); await wait(0.2) }
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name), webSnapshots: false, of: win)
        if warned { m.bar?.undo() }
        m.release()
    }

    /// The links in the text that would act on this Mac: a file, or a button for a mark, the bar or a sheet.
    private static func acting(_ controller: ReaderController) -> [String] {
        let prefixes = ["conn-reader:file"] + ["pin", "hide", "queue", "reply", "sheet", "flag-sheet"].map { "conn-reader:turn?a=\($0)" }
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
                     source: reader.source, writer: reader.writer, bar: reader.bar, lines: reader.showsMachineLines,
                     marks: reader.marks.backend, editor: reader.onOpenFile, system: reader.onOpenExternal, choice: reader.documentsChoice.value)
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
        reader.source = FixtureDocumentSource(FolderReaderSource(folder: dir))
        let writer = FixtureReaderWriter(), sender = FixtureSender()
        reader.writer = writer
        reader.marks.backend = FixtureMarks()
        var editor: [String] = [], system: [String] = []
        reader.onOpenFile = { editor.append($0) }
        reader.onOpenExternal = { path, _ in system.append(path) }
        reader.documentsChoice.change { $0 = DocumentsChoice.Value() }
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
        let farLinks = acting(c), farFiles = farLinks.filter { $0.hasPrefix("conn-reader:file") }
        let listed = [FX.farPath, FX.farDataPath].map(ReaderController.fileLink(forPath:))
        report("native reader machines: a far turn has Pin, Hide, Queue and Reply, its answer sheet button and no Sheet mark, and links only the files it lists",
               ["pin", "hide", "queue", "reply", "sheet"].allSatisfy { name in farLinks.contains { $0.contains("a=\(name)") } }
               && !farLinks.contains { $0.contains("a=flag-sheet") } && !farFiles.isEmpty && farFiles.allSatisfy(listed.contains), "acting=\(farLinks)")
        await shot(model, "native-reader-machines-far-light.png")

        // 3. The bar says where it sends and sends there; the star and the pin are kept on that machine.
        report("native reader machines: the bar of another machine's conversation names the agent and its machine",
               bar.boxEnabled && bar.disabledReason == nil && bar.toLine == "To far-review on lab-1 \u{00B7} working", "to=\(bar.toLine ?? "none") reason=\(bar.disabledReason ?? "none")")
        await sender.answerFar { _ in .noAnswer }
        bar.holdSeconds = 0.3
        bar.text = "are you there"
        bar.press()
        _ = await until(wait, 10) { bar.canRetry }
        await reader.toggleStar()
        await reader.marks.toggle(.pin, uid: FX.uid(FX.farSession, 0), part: .reply)
        _ = await until(wait, 5) { !reader.marks.pinsHere.isEmpty }
        c.settle(); await wait(0.4)
        let far = await sender.farCalls, sent = await sender.calls.count, wrote = await writer.calls
        report("native reader machines: a message, the star and a pin go to that machine",
               far.map(\.machine) == [FX.farUpMachine] && far.map(\.session) == [FX.farSession] && sent == 0 && wrote.map(\.route) == ["stars"]
               && wrote.first?.json?["machine"] as? String == FX.farUpMachine && reader.isStarred && reader.marks.pinsHere.map(\.machine) == [FX.farUpMachine],
               "far=\(far.map(\.machine)) sent=\(sent) wrote=\(wrote.map(\.route)) pins=\(reader.marks.pinsHere.map { $0.machine ?? "here" })")
        report("native reader machines: a message with no answer is back in the box with Retry",
               bar.canRetry && bar.text == "are you there" && bar.dockStatus()?.words == "Not confirmed: the reader did not answer. It may have been sent.", "status=\(bar.dockStatus()?.words ?? "none") text=\(bar.text)")
        await shot(model, "native-reader-machines-retry-light.png")
        await sender.answerFar { _ in .answered(SentInfo(label: "far-review", agent: "working", delivery: .delivered), already: false, at: nil) }
        bar.retry()
        _ = await until(wait, 10) { !bar.flight }
        let again = await sender.farCalls
        report("native reader machines: Retry sends the same id at once and empties the box",
               again.count == 2 && again.first?.sendID == again.last?.sendID && bar.text == "" && !bar.canRetry, "calls=\(again.count) text=\(bar.text)")

        // 3b. Written while a try with no answer was out: the words in doubt stay apart, and what was typed since stays alone.
        await sender.answerFar { _ in .noAnswer }
        bar.text = "the first words"
        bar.press()
        bar.sendNow()   // the request starts here, so what follows is typed while it is out
        bar.text = "what came next"
        _ = await until(wait, 10) { bar.uncertainText != nil }
        report("native reader machines: words in doubt stay apart from what was typed meanwhile, with Retry",
               bar.uncertainText == "the first words" && bar.text == "what came next" && bar.outgoing == "what came next" && bar.canRetry,
               "apart=\(bar.uncertainText ?? "none") text=\(bar.text) status=\(bar.dockStatus()?.words ?? "none")")
        await wait(0.4)
        await shot(model, "native-reader-machines-apart-light.png")
        bar.dismissResult()
        bar.text = ""
        bar.holdSeconds = SendHold.defaultSeconds

        // 3c. That machine's answer sheet: opened from its reply, and its answers sent to that conversation on that machine.
        let sheet = reader.answerSheet, sheetLink = "conn-reader:turn?a=sheet&v=\(FX.farSheetID())"
        var pressed = false
        if let at = c.offset(ofLink: sheetLink, inTurn: FX.uid(FX.farSession, 1)) { pressed = c.activate(link: sheetLink, atOffset: at) }
        _ = await until(wait, 10) { sheet.phase == .ready }
        sheet.pick("A1", "yes")
        let goes = sheet.why?.text ?? "none", line = sheet.message
        report("native reader machines: that machine's answer sheet opens and names the machine its answers go to",
               pressed && sheet.current?.machine == FX.farUpMachine && sheet.meta.hasPrefix("lab-1 \u{00B7} far-review") && sheet.canSend
               && goes == "Send goes straight to far-review in Herdr on lab-1.", "pressed=\(pressed) phase=\(sheet.phase) meta=\(sheet.meta) why=\(goes)")
        await wait(0.4)
        await shot(model, "native-reader-machines-sheet-light.png")
        model.appearance = .dark; await wait(0.8)
        await shot(model, "native-reader-machines-sheet-dark.png")
        model.appearance = .light; await wait(0.6)
        await sender.answerFar { _ in .answered(SentInfo(label: "far-review", agent: "working", delivery: .delivered), already: false, at: nil) }
        let before = await sender.farCalls.count
        sheet.send()
        _ = await until(wait, 10) { !sheet.isSending }
        let answered = await sender.farCalls, localSends = await sender.calls.count
        report("native reader machines: the sheet's answers go to that conversation on that machine, once",
               answered.count == before + 1 && answered.last?.machine == FX.farUpMachine && answered.last?.session == FX.farSession && answered.last?.text == line
               && localSends == 0 && !sheet.canSend && sheet.sendLabel == "Sent",
               "calls=\(answered.count - before) local=\(localSends) label=\(sheet.sendLabel) why=\(sheet.why?.text ?? "none")")
        await shot(model, "native-reader-machines-sheet-sent-light.png")
        sheet.clear()
        sheet.close()
        await wait(0.4)

        // 4. A step's output is read from that machine's file.
        reader.openStep(0, atTurn: c.uids.firstIndex(of: FX.uid(FX.farSession, 0)) ?? 0)
        _ = await until(wait, 10) { if case .ready = reader.stepOutputs { return true }; return false }
        let output = reader.sheetContent?.output.contains { if case .code(let text, _) = $0 { return text.contains("12 passed") }; return false } == true
        report("native reader machines: a step's output opens", output, "outputs=\(reader.stepOutputs)")
        await wait(0.6)
        await shot(model, "native-reader-machines-step-light.png")
        reader.closeStep()
        await wait(0.4)

        // 4b. That machine's files: listed, read in the view, never opened on this Mac.
        let link = ReaderController.fileLink(forPath: FX.farPath)
        var clicked = false
        if let at = c.offset(ofLink: link, inTurn: FX.uid(FX.farSession, 0)) { clicked = c.activate(link: link, atOffset: at) }
        _ = await until(wait, 10) { reader.documentsOpen && reader.currentDocument?.id == FX.FarFileID.plan && reader.documentContent != .opening && reader.documentContent != .empty }
        let opened = reader.documentsOpen && reader.currentDocument?.id == FX.FarFileID.plan
        await wait(0.4)
        await shot(model, "native-reader-machines-file-light.png")
        let file = reader.currentDocument?.doc
        let offered = file.map { reader.canOpenInEditor($0) || reader.canOpenAlone($0) } ?? true
        reader.openInEditor()
        reader.openAlone()
        reader.showDocument(FX.FarFileID.page)  // an HTML page: this Mac's own would open outside
        await wait(0.6)
        await shot(model, "native-reader-machines-page-light.png")
        report("native reader machines: that machine's file is read in the Documents view and never opened on this Mac",
               clicked && opened && !offered && editor.isEmpty && system.isEmpty, "clicked=\(clicked) opened=\(opened) offered=\(offered) editor=\(editor) system=\(system)")
        reader.closeDocuments()
        await wait(0.4)

        // 5. A machine that does not answer.
        await show(FX.farDownSession)
        report("native reader machines: a conversation of a machine that does not answer says since when, and that nothing is queued",
               reader.farMachine == FX.farDownMachine && bar.disabledReason?.hasPrefix("lab-2 is not reachable since ") == true
               && bar.disabledReason?.hasSuffix("Send is off, nothing is queued.") == true && bar.boxEnabled, "reason=\(bar.disabledReason ?? "none")")
        await shot(model, "native-reader-machines-down-light.png")
        await reader.marks.toggle(.pin, uid: FX.uid(FX.farDownSession, 0), part: .reply)
        await wait(0.4)
        report("native reader machines: a machine that does not answer is sent no pin, and the reader says why",
               reader.marks.notice?.text.hasPrefix("lab-2 is not reachable since ") == true && reader.marks.pinsHere.isEmpty, "notice=\(reader.marks.notice?.text ?? "none")")
        await shot(model, "native-reader-machines-refused-light.png")
        reader.marks.dismissNotice()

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
        await narrowShot("native-reader-machines-300-retry-light.png", folder: dir, session: FX.farSession, dark: false, unconfirmed: true, wait: wait)
        await narrowShot("native-reader-machines-300-apart-light.png", folder: dir, session: FX.farSession, dark: false, apart: true, wait: wait)
        await narrowShot("native-reader-machines-300-warned-light.png", folder: dir, session: FX.farSession, dark: false, warned: true, wait: wait)
        await narrowShot("native-reader-machines-300-watch-light.png", folder: dir, session: FX.farSession, dark: false, column: true, wait: wait)
        await narrowShot("native-reader-machines-360-lines-light.png", folder: dir, session: FX.farDownSession, dark: false, width: 360, lines: true, wait: wait)
        await narrowShot("native-reader-machines-360-lines-dark.png", folder: dir, session: FX.farSession, dark: true, width: 360, lines: true, wait: wait)

        // 7. The far star and pin are taken off again, on the machine that keeps them.
        await show(FX.farSession)
        reader.marks.togglePanel(.pins)
        await wait(0.5)
        await shot(model, "native-reader-machines-pins-light.png")
        reader.marks.pinsOfEveryConversation = true
        await wait(0.5)
        await shot(model, "native-reader-machines-pins-all-light.png")
        reader.marks.pinsOfEveryConversation = false
        reader.marks.togglePanel(.pins)
        await reader.toggleStar()
        await reader.marks.toggle(.pin, uid: FX.uid(FX.farSession, 0), part: .reply)
        let last = await writer.calls.last?.json
        report("native reader machines: unstarring and unpinning name that machine too",
               last?["op"] as? String == "unstar" && last?["machine"] as? String == FX.farUpMachine && !reader.isStarred && reader.marks.pinsHere.isEmpty,
               "last=\(last ?? [:]) pins=\(reader.marks.pinsHere.count)")

        // 8. Back on this machine the bar and the buttons are as they were.
        await show(localID)
        report("native reader machines: back on this machine the bar, the buttons and the links are there again",
               reader.farMachine == nil && bar.boxEnabled && bar.disabledReason == nil && acting(c).count == here.count, "far=\(reader.farMachine ?? "no") acting=\(acting(c).count) of \(here.count)")

        // Back as it was.
        try? FileManager.default.removeItem(at: base)
        reader.source = saved.source
        reader.writer = saved.writer
        reader.bar = saved.bar
        reader.marks.backend = saved.marks
        reader.onOpenFile = saved.editor
        reader.onOpenExternal = saved.system
        reader.documentsChoice.change { $0 = saved.choice }
        model.readerFollows = saved.follows
        model.appearance = saved.appearance
        model.webTab = saved.tab
        model.showWeb = saved.web
        model.nativeReaderOn = saved.on
    }
}
