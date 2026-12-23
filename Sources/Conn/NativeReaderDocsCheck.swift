// `--ui-check` steps for slice Q10 of the native reader: the Documents view (README "The native reader", *Documents*).
//   CONN_UI_CHECK_ONLY=native-reader-docs ./run.sh --fixture --native-reader --ui-check     these steps alone
//   CONN_UI_CHECK_SHOT_DIR=<folder>                                                            pictures of the view at 1200, 900, 480 and 300 pt, light and dark
// Everything is made up (`FixtureDocuments`): nothing is read from the reader's server or from disk but the run's own made-up index. The Editor and the
// system's opener are replaced by recorders, so no app and no window that takes focus is ever asked for.
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor private final class KeyboardTrail {
    var lines: [String] = []
}

@MainActor
enum NativeReaderDocsCheck {
    private typealias F = FakeReaderData.FileID

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader Documents view (made-up conversations only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let reader = model.nativeReader
        let c = reader.controller, d = reader.documentController
        let saved = (on: model.nativeReaderOn, web: model.showWeb, tab: model.webTab, source: reader.source, writer: reader.writer,
                     editor: reader.onOpenFile, system: reader.onOpenExternal, choice: reader.documentsChoice.value)
        let until = NativeReaderCheck.until

        model.nativeReaderOn = true
        if model.watchOn { model.watchOn = false }
        model.showWeb = true
        model.webTab = .reader
        guard let agent = model.snapshot.agents.first(where: { $0.sessionID == FakeReaderData.fixtureSessions[0] }),
              await NativeReaderCheck.follow(agent.id, session: FakeReaderData.fixtureSessions[0], model: model, wait: wait) else {
            report("native reader docs: the Reader column shows the chosen agent's conversation before this check's own", false, "session=\(reader.session ?? "nil")"); return
        }

        let id = FakeReaderData.filesSession
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-docs-\(UUID().uuidString)")
        let live = root.appendingPathComponent("live")
        // A second conversation, for the step that switches away.
        let other = "other-docs"
        try? FakeReaderData.write([FakeReaderData.filesConversation(), .init(id: other, pane: "Other", exchanges: FakeReaderData.exchanges(id: other, turns: 2, seed: 4))], to: live)
        let files = FixtureDocuments()
        var editor: [String] = [], system: [String] = []
        reader.source = FixtureDocumentSource(FolderReaderSource(folder: live), documents: files)
        reader.writer = FixtureReaderWriter { _, json in files.changePins(json) }
        reader.onOpenFile = { editor.append($0) }
        reader.onOpenExternal = { path, _ in system.append(path) }
        reader.documentsChoice.change { $0 = DocumentsChoice.Value() }
        reader.show(session: id)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == id }
        c.settle(); await wait(0.4)

        func show(_ file: String) async {
            reader.showDocument(file)
            _ = await until(wait, 10) { reader.documentContent != .opening && reader.documentContent != .empty }
            await wait(0.2)
        }
        var content: String { String("\(reader.documentContent)".prefix(60)) }

        // 1. A chip opens its file in the view, with the file's contents list; the header's tab is selected and counts every file named.
        let link = "conn-reader:turn?a=doc&v=\(F.plan)", turn = FakeReaderData.uid(id, 0)
        // The conversation's text holds the keyboard, with its find bar up: neither stays with it under the view.
        c.showFind()
        await wait(0.2)
        let clicked = c.offset(ofLink: link, inTurn: turn).map { c.activate(link: link, atOffset: $0) } ?? false
        _ = await until(wait, 10) { reader.documentContent == .markdown }
        report("native reader docs: the conversation's text under the view keeps no keyboard and no find bar", !c.holdsKeyboard && !c.isFindBarShown,
               "keyboard=\(c.holdsKeyboard) findBar=\(c.isFindBarShown)")
        report("native reader docs: a chip opens its file in the view, drawn with its headings and no list page",
               clicked && reader.documentsOpen && !reader.documentsView.showsList && reader.currentDocument?.id == F.plan && reader.documentContentsCount == 4
                   && d.turnCount == 1 && d.turnText("doc:" + F.plan).contains("A closer look") && editor.isEmpty,
               "clicked=\(clicked) open=\(reader.documentsOpen) headings=\(reader.documentContentsCount) content=\(content)")
        let tabs = reader.headerTabs
        report("native reader docs: the Documents tab is the selected one and names the count",
               tabs.first { $0.kind == .documents }?.selected == true && tabs.first { $0.kind == .conversation }?.selected == false
                   && tabs.first { $0.kind == .documents }?.label == HeaderRules.documentsLabel(reader.listedDocuments.count) && reader.listedDocuments.count == 21,
               "files=\(reader.listedDocuments.count)")

        // 2. The message bar is pointed at the file.
        if let bar = reader.bar {
            reader.messageAboutDocument()
            report("native reader docs: \"Message about this file\" points the message bar at the file",
                   bar.target?.title.hasPrefix("Comment on plan.md to ") == true && bar.target?.pointer.contains("plan.md") == true, "title=\(bar.target?.title ?? "none")")
            bar.dropPointer()
            // The box takes the keyboard at SwiftUI's next update, so it is waited for.
            if let box = bar.textView as? NSTextView {
                _ = await until(wait, 3) { box.window?.firstResponder === box }
                report("native reader docs: \"Message about this file\" gives the message box the keyboard", box.window?.firstResponder === box,
                       "holder=\(box.window?.firstResponder.map { String(describing: type(of: $0)) } ?? "none")")
            }
        }

        // 2b. Closing the view gives the conversation's text its keyboard back, and never takes it from the message box.
        if let box = reader.bar?.textView as? NSTextView, let window = box.window {
            // Every change of the keyboard from opening the view to closing it, so the log names what gave it to the box.
            let changes = KeyboardTrail()
            let watch = window.observe(\.firstResponder) { window, _ in
                MainActor.assumeIsolated {
                    let now = window.firstResponder
                    if now === box {
                        let callers = Thread.callStackSymbols.prefix(24).compactMap { $0.split(separator: " ").dropFirst(3).first }
                        changes.lines.append("box from " + callers.joined(separator: " < "))
                    } else {
                        changes.lines.append(now === window ? "window" : now.map { String(describing: type(of: $0)) } ?? "none")
                    }
                }
            }
            var took = ""
            func holder() -> String {
                if window.firstResponder === box { return "box" }
                if c.holdsKeyboard { return "text" }
                return window.firstResponder === window ? "window" : window.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
            }
            func reopenFromTheText() async {
                reader.closeDocuments()
                let letGo = window.makeFirstResponder(nil)
                c.takeKeyboard()
                took = "letGo=\(letGo) took=\(holder())"
                changes.lines = []
                reader.openDocuments()
                await wait(0.2)
            }
            await reopenFromTheText()
            reader.closeDocuments()
            watch.invalidate()
            report("native reader docs: closing the view gives the conversation's text its keyboard back", c.holdsKeyboard,
                   "keyboard=\(c.holdsKeyboard) \(took) changes=[\(changes.lines.joined(separator: ", "))] closed=\(holder())")
            await reopenFromTheText()
            let focused = window.makeFirstResponder(box)
            // The person types there: an arrow key, which changes no text.
            let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                        context: nil, characters: left, charactersIgnoringModifiers: left, isARepeat: false, keyCode: 123) { box.keyDown(with: e) }
            reader.closeDocuments()
            report("native reader docs: closing the view leaves the keyboard in the message box", focused && window.firstResponder === box,
                   "focused=\(focused) text=\(c.holdsKeyboard)")
            window.makeFirstResponder(nil)
            reader.openDocuments()
        } else {
            report("native reader docs: the message box is there for the keyboard step", false, "no box in a window")
        }

        // 3. Each kind of file.
        await show(F.numbers)
        if case .source(let text) = reader.documentContent { report("native reader docs: a table file is drawn as text with its lines", text.kind == "text", "kind=\(text.kind)") }
        else { report("native reader docs: a table file is drawn as text with its lines", false, content) }
        await show(F.shot)
        if case .picture = reader.documentContent { report("native reader docs: a picture is drawn in the view and sent nowhere", system.isEmpty, "opened=\(system.count)") }
        else { report("native reader docs: a picture is drawn in the view and sent nowhere", false, content) }
        await show(F.page)
        report("native reader docs: a page chosen goes to the system's opener", reader.documentContent == .page && system.map { ($0 as NSString).lastPathComponent } == ["index.html"],
               "content=\(content) opened=\(system.count)")
        await show(F.gone)
        report("native reader docs: a file that is gone says so", reader.documentContent == .failed("The file could not be opened: That file is gone."), content)

        // 4. The editor, and the way back to the turn.
        await show(F.plan)
        reader.openInEditor()
        report("native reader docs: \"Open in editor\" hands the file's path to the Editor", editor == [FixtureDocuments.root + "/notes/plan.md"], "editor=\(editor.count)")
        reader.backToTurn()
        report("native reader docs: \"Back to the turn\" closes the view on the conversation", !reader.documentsOpen, "open=\(reader.documentsOpen)")

        // 5. Files > Folder: the open file's folder, the pinned folders, a pin and a search.
        reader.openDocuments()
        await show(F.plan)
        reader.setFolderView(true)
        _ = await until(wait, 10) { reader.folderView.listing != nil && reader.folderView.pinsLoaded }
        report("native reader docs: Folder shows the open file's folder and the pinned folders, one of them gone",
               reader.folderView.listing?.name == "notes" && reader.pinnedHere.map(\.state) == ["ok", "gone"], "folder=\(reader.folderView.listing?.name ?? "none") pins=\(reader.pinnedHere.count)")
        reader.browse(to: FixtureDocuments.root)
        _ = await until(wait, 10) { reader.folderView.listing?.path == FixtureDocuments.root }
        reader.changePin(add: true, path: FixtureDocuments.root)
        _ = await until(wait, 10) { !reader.folderView.pinsBusy && reader.pinnedHere.count == 3 }
        report("native reader docs: a pin is written through the writer and listed", reader.pinnedHere.count == 3, "pins=\(reader.pinnedHere.count)")
        reader.typeInFolderSearch("part")
        _ = await until(wait, 10) { reader.folderMatches != nil }
        report("native reader docs: the folder search finds the files below it", reader.folderMatches?.results.count == FakeReaderData.filesMany, "found=\(reader.folderMatches?.results.count ?? -1)")
        reader.clearFolderSearch()
        reader.openFolderFile(FixtureDocuments.code)
        _ = await until(wait, 10) { if case .source = reader.documentContent { return true } else { return false } }
        report("native reader docs: a code file opened from the folder joins the list", reader.listedDocuments.count == 22 && reader.currentDocument?.by == "opened", "files=\(reader.listedDocuments.count)")
        reader.setFolderView(false)

        // 6. Pictures: the list and the file side by side, and each as a page of its own in a narrow column.
        for width in [1200, 900] as [CGFloat] {
            for dark in [false, true] {
                await picture("native-reader-docs-\(Int(width))-markdown-\(dark ? "dark" : "light").png", folder: live, width: width, dark: dark, wait: wait) { $0.openDocuments(); $0.showDocument(F.plan) }
            }
        }
        for width in [480, 300] as [CGFloat] {
            for dark in [false, true] {
                let mode = dark ? "dark" : "light"
                await picture("native-reader-docs-\(Int(width))-list-\(mode).png", folder: live, width: width, dark: dark, wait: wait) { $0.openDocuments() }
                await picture("native-reader-docs-\(Int(width))-markdown-\(mode).png", folder: live, width: width, dark: dark, wait: wait) { $0.openDocuments(); $0.showDocument(F.plan) }
                await picture("native-reader-docs-\(Int(width))-folder-\(mode).png", folder: live, width: width, dark: dark, wait: wait) {
                    $0.openDocuments(); $0.showDocument(F.plan); $0.setFolderView(true); $0.showDocumentList()
                }
            }
        }

        // 7. A switch of conversation takes the view away.
        reader.openDocuments()
        reader.show(session: other)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == other }
        let switched = reader.phase == .ready && reader.whole && reader.session == other
        report("native reader docs: another conversation shows its own text and no file",
               switched && c.turnCount == 2 && !reader.documentsOpen && reader.listedDocuments.isEmpty && d.turnCount == 0,
               "switched=\(switched) turns=\(c.turnCount) open=\(reader.documentsOpen) files=\(reader.listedDocuments.count)")

        // Back as it was.
        reader.documentsChoice.change { $0 = saved.choice }
        reader.source = saved.source; reader.writer = saved.writer
        reader.onOpenFile = saved.editor; reader.onOpenExternal = saved.system
        reader.show(session: FakeReaderData.fixtureSessions[0])
        model.nativeReaderOn = saved.on
        model.showWeb = saved.web
        model.webTab = saved.tab
        await wait(0.3)
    }

    /// The view in a column of `width` pt: a model of its own in a window that is never shown, so the Reader column stays where it is.
    private static func picture(_ name: String, folder: URL, width: CGFloat, dark: Bool, wait: NativeReaderCheck.Wait, set: @MainActor (ReaderModel) -> Void) async {
        guard let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let m = ReaderModel(source: FixtureDocumentSource(FolderReaderSource(folder: folder)), cacheDir: nil)
        m.show(session: FakeReaderData.filesSession)
        _ = await NativeReaderCheck.until(wait, 15) { m.phase == .ready && m.whole }
        let frame = NSRect(x: -3000, y: -3000, width: width, height: 640)
        let win = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: ReaderView(model: m))
        win.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: 640)
        set(m)
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); await wait(0.2) }
        m.documentController.settle()
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name), webSnapshots: false, of: win)
        m.release()
    }
}
