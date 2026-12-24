// `--ui-check` steps for the Documents view over a very big leader home (ROADMAP N275): 24,058 files in 614 tasks, 92 in no task. Each thing a person
// does in the list is done once, and the step is the main thread's longest stall while the view takes it in.
//   CONN_UI_CHECK_ONLY=native-reader-files-scale ./run.sh --fixture --native-reader --ui-check     these steps alone
//   CONN_UI_CHECK_SHOT_DIR=<folder>                                                                   pictures of the column
//   CONN_FILES_SCALE_PART=<n>                                                                         the same home at 1/n of its size
// Everything is made up (`FakeReaderData.bigHomeConversation`): nothing is read from the reader's server or from disk but the run's own made-up index.
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderFilesScaleCheck {
    /// The longest a step may hold the main thread. The fixed list takes a few tens of milliseconds a step on an idle Mac; the margin is for a loaded one.
    static let bound = 0.5

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader's Documents list on a big home (made-up conversations only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let reader = model.nativeReader
        let saved = (on: model.nativeReaderOn, web: model.showWeb, tab: model.webTab, source: reader.source, writer: reader.writer, choice: reader.documentsChoice.value)
        let until = NativeReaderCheck.until
        let part = max(1, Int(ProcessInfo.processInfo.environment["CONN_FILES_SCALE_PART"] ?? "") ?? 1)
        let shape = FakeReaderData.BigHome().scaled(part)

        model.nativeReaderOn = true
        if model.watchOn { model.watchOn = false }
        model.showWeb = true
        model.webTab = .reader
        guard let agent = model.snapshot.agents.first(where: { $0.sessionID == FakeReaderData.fixtureSessions[0] }),
              await NativeReaderCheck.follow(agent.id, session: FakeReaderData.fixtureSessions[0], model: model, wait: wait) else {
            report("native reader files scale: the Reader column shows the chosen agent's conversation before this check's own", false, "session=\(reader.session ?? "nil")"); return
        }

        let id = FakeReaderData.bigHomeSession
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-files-scale-\(UUID().uuidString)")
        let live = root.appendingPathComponent("live")
        let made = FakeReaderData.bigHomeConversation(shape)
        try? FakeReaderData.write([made], to: live)
        guard let object = try? Data(contentsOf: live.appendingPathComponent("s/\(id).json")), let conversation = try? LiveConversation.decode(object) else {
            report("native reader files scale: the made-up big home is written and read back", false, ""); return
        }
        reader.source = FixtureDocumentSource(FolderReaderSource(folder: live))
        reader.documentsChoice.change { $0 = DocumentsChoice.Value() }
        reader.show(session: id)
        _ = await until(wait, 60) { reader.phase == .ready && reader.whole && reader.session == id }
        await wait(1)
        report("native reader files scale: the big home is listed", reader.listedDocuments.count == shape.files && reader.groupsByTask,
               "files=\(reader.listedDocuments.count) byTask=\(reader.groupsByTask)")
        guard let window = reader.controller.hostedTextView?.window else { report("native reader files scale: the column is in a window", false, ""); return }

        /// The main thread's longest gap while `action` runs and the view takes it in: a ticker that wants to run every 10 ms.
        final class Ticker { var running = true; var longest = 0.0 }
        func step(_ name: String, settle: Double = 0.8, _ action: @MainActor () async -> Void) async {
            let tick = Ticker()
            let ticker = Task { @MainActor in
                var last = CFAbsoluteTimeGetCurrent()
                while tick.running {
                    try? await Task.sleep(nanoseconds: 10_000_000)
                    let now = CFAbsoluteTimeGetCurrent()
                    tick.longest = max(tick.longest, now - last - 0.010)
                    last = now
                }
            }
            await wait(0.05)
            let start = CFAbsoluteTimeGetCurrent()
            await action()
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            await wait(settle)
            tick.running = false
            _ = await ticker.value
            report("native reader files scale: \(name) keeps the main thread free", tick.longest < bound,
                   String(format: "stall=%.0f ms, step=%.0f ms", tick.longest * 1000, (CFAbsoluteTimeGetCurrent() - start - settle) * 1000))
        }
        func shot(_ name: String) async {
            guard let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name), webSnapshots: false, of: window)
        }
        func views(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap { views($0) } }
        /// The list's scroll view: the tallest one that is not a text view.
        func list() -> NSScrollView? {
            guard let top = window.contentView else { return nil }
            return views(top).compactMap { $0 as? NSScrollView }.filter { !($0.documentView is NSTextView) && !$0.isHiddenOrHasHiddenAncestor }
                .max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
        }

        await step("opening the pane") { reader.openDocuments() }
        await shot("files-scale-open.png")
        print("ui-check: info native reader files scale: view=\(reader.documentsOpen) list=\(reader.documentsView.showsList) scrollViews=\(window.contentView.map { views($0).filter { $0 is NSScrollView }.count } ?? 0) listHeight=\(Int(list()?.documentView?.frame.height ?? 0)) pickers=\(window.contentView.map { views($0).compactMap { ($0 as? NSPopUpButton)?.numberOfItems }.map(String.init).joined(separator: ",") } ?? "")")
        // The header's picker, pressed as AppKit presses it, with no menu on screen: SwiftUI builds the entries at each press.
        var entries = 0
        await step("pressing the file picker") {
            let press = NSSelectorFromString("popUpButtonCell:willShowMenu:")
            for button in window.contentView.map({ views($0).compactMap { $0 as? NSPopUpButton } }) ?? [] {
                guard let menu = button.menu, let cell = button.cell, let builder = menu.delegate as? NSObject, builder.responds(to: press) else { continue }
                _ = builder.perform(press, with: cell, with: menu)
                entries = menu.numberOfItems
                menu.delegate?.menuDidClose?(menu)
            }
        }
        report("native reader files scale: the file picker holds a short menu", entries > 100 && entries <= DocBrowse.pickerFiles + DocBrowse.pickerGroups + 10, "entries=\(entries)")
        await step("a live update with no new turn") { await reader.apply(conversation) }
        await step("By folder") { reader.setDocumentGrouping(byFolder: true) }
        await step("By task") { reader.setDocumentGrouping(byFolder: false) }
        for (label, type) in [("Pictures", FileType.image), ("Docs", .md)] {
            await step("the \(label) chip") { reader.documentsView.type = type }
        }
        await step("the All chip") { reader.documentsView.type = nil }
        // A word typed letter by letter, a letter each 80 ms.
        await step("typing in the find box", settle: 1.5) {
            var typed = ""
            for letter in "made-up-000" { typed.append(letter); reader.documentsView.query = typed; await wait(0.08) }
        }
        await shot("files-scale-find.png")
        // The conversation gets a file while the find is on.
        var grownShape = shape
        grownShape.files += 1
        let grownLive = root.appendingPathComponent("grown")
        try? FakeReaderData.write([FakeReaderData.bigHomeConversation(grownShape)], to: grownLive)
        if let data = try? Data(contentsOf: grownLive.appendingPathComponent("s/\(id).json")), let grown = try? LiveConversation.decode(data) {
            await step("a live update during a find") { await reader.apply(grown) }
            report("native reader files scale: the find is over the newer list", reader.listedDocuments.count == grownShape.files && !reader.foundDocuments.isEmpty,
                   "files=\(reader.listedDocuments.count) found=\(reader.foundDocuments.count)")
            await reader.apply(conversation)
        } else {
            report("native reader files scale: the made-up home with one more file is written and read back", false, "")
        }
        await step("clearing the find box") { reader.documentsView.query = "" }
        let biggest = reader.documentGroups.max { $0.files.count < $1.files.count }?.key ?? ""
        await step("unfolding the biggest task") { reader.toggleGroup(biggest, wide: false) }
        await step("folding it again") { reader.toggleGroup(biggest, wide: false) }
        await step("Unfold all", settle: 1.5) { reader.foldAllGroups(wide: false) }
        await shot("files-scale-unfolded.png")
        print("ui-check: info native reader files scale: unfolded listHeight=\(Int(list()?.documentView?.frame.height ?? 0))")
        for fraction in [0.01, 0.1, 0.5, 0.9, 1.0, 0.0] {
            await step("scrolling to \(Int(fraction * 100))%") {
                guard let scroll = list(), let document = scroll.documentView else { return }
                let room = max(0, document.frame.height - scroll.contentView.bounds.height)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: room * fraction))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
        await step("a live update with everything unfolded") { await reader.apply(conversation) }
        await step("Fold all") { reader.foldAllGroups(wide: false) }
        await step("choosing a file", settle: 1.5) { if let file = reader.listedDocuments.last { reader.showDocument(file.id) } }
        await step("back to the list") { reader.showDocumentList() }
        await step("closing the view") { reader.closeDocuments() }

        // Back as it was.
        reader.documentsChoice.change { $0 = saved.choice }
        reader.source = saved.source; reader.writer = saved.writer
        reader.show(session: FakeReaderData.fixtureSessions[0])
        model.nativeReaderOn = saved.on
        model.showWeb = saved.web
        model.webTab = saved.tab
        await wait(0.3)
    }
}
