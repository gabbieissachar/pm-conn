// `--ui-check` steps for slice D5 of the native reader: the file chips of a turn and where a click on one leads (README "The native reader", *Documents*).
//   CONN_UI_CHECK_ONLY=native-reader-files ./run.sh --fixture --native-reader --ui-check     these steps alone
//   CONN_UI_CHECK_SHOT_DIR=<folder>                                                             pictures of the chips, light and dark
// Everything is made up: a conversation that names files by path and by short name, their contents (`FixtureDocuments`), and ordinary text files in a
// temporary folder of this run for the Editor and the system's opener to be handed. The system's opener (an HTML page, a picture) is replaced by a recorder, so no real app and no window that takes focus is ever asked for;
// nothing is read from the reader's server, and nothing is written outside the run's own folder.
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderFilesCheck {
    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader files (made-up conversations only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let reader = model.nativeReader
        let c = reader.controller
        let saved = (on: model.nativeReaderOn, web: model.showWeb, tab: model.webTab, appearance: model.appearance, mode: model.mode)
        let sourceBefore = reader.source
        let choiceBefore = reader.documentsChoice.value

        // 1. The setting on: the Reader column shows the native reader.
        model.nativeReaderOn = true
        if model.watchOn { model.watchOn = false }
        model.showWeb = true
        model.webTab = .reader
        guard let agent = model.snapshot.agents.first(where: { $0.sessionID == FakeReaderData.fixtureSessions[0] }) else {
            report("native reader files: the fixture has the agent of the shapes conversation", false, "no agent with session \(FakeReaderData.fixtureSessions[0])"); return
        }
        guard await NativeReaderCheck.follow(agent.id, session: FakeReaderData.fixtureSessions[0], model: model, wait: wait) else {
            report("native reader files: the Reader column shows the chosen agent's conversation before this check's own", false, "phase=\(reader.phase) session=\(reader.session ?? "nil")"); return
        }

        // 2. The made-up conversation, with ordinary text files for its names to point at (the page's `gone.md` is left out on purpose).
        let id = FakeReaderData.filesSession
        typealias F = FakeReaderData.FileID
        func u(_ n: Int) -> String { FakeReaderData.uid(id, n) }
        func link(_ doc: String) -> String { "conn-reader:turn?a=doc&v=\(doc)" }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-files-\(UUID().uuidString)")
        let files: [(String, String)] = [
            ("notes/plan.md", "# Plan\n\nOpened from a file chip.\n"), ("notes/numbers.csv", "Item,Count\napples,3\npears,5\n"), ("site/index.html", "<p>A made-up page.</p>\n"),
            ("site/shot.png", "ordinary text standing in for a picture\n"), ("side/my plan v2.md", "# Second plan\n"), ("side/unnamed.md", "# Unnamed\n"),
        ]
        for (name, text) in files {
            let url = root.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
        try? FakeReaderData.write([FakeReaderData.filesConversation(folder: root.path, shown: "~/work/files")], to: root.appendingPathComponent("live"))
        reader.source = FixtureDocumentSource(FolderReaderSource(folder: root.appendingPathComponent("live")))
        reader.documentsChoice.change { $0 = DocumentsChoice.Value() }
        reader.show(session: id)
        _ = await NativeReaderCheck.until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == id && reader.turnCount == 6 }
        c.settle(); await wait(0.4)

        var systemOpened: [URL] = []
        let openerBefore = AppModel.systemOpener
        AppModel.systemOpener = { systemOpened.append($0) }
        defer {
            AppModel.systemOpener = openerBefore
            for d in model.editor.docs { _ = model.editor.close(d) }
            model.mode = saved.mode
        }
        func count(_ n: Int) -> Int { c.linkCount(prefix: "conn-reader:turn?a=doc", inTurn: u(n)) }
        func click(_ doc: String, turn n: Int) -> Bool {
            guard let at = c.offset(ofLink: link(doc), inTurn: u(n)) else { return false }
            return c.activate(link: link(doc), atOffset: at)
        }
        func samePath(_ a: URL?, _ b: URL) -> Bool { a?.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path }

        // 3. The chips: one line under the text that names the files, in the builder's order, with the page's marks.
        let t0 = c.turnText(u(0)), t1 = c.turnText(u(1)), t2 = c.turnText(u(2)), t3 = c.turnText(u(3)), t4 = c.turnText(u(4))
        report("native reader files: a reply that names files draws one line of chips in the builder's order, with the page's marks",
               t0.contains("Files\t\u{00A0}\u{25A4}\u{00A0}plan.md\u{00A0}  \u{00A0}\u{25A4}\u{00A0}numbers.csv\u{00A0}") && t1.contains("\u{00A0}\u{25E7}\u{00A0}index.html\u{00A0}  \u{00A0}\u{25A3}\u{00A0}shot.png\u{00A0}") && count(0) == 2 && count(1) == 2,
               "turn 0 links=\(count(0)) turn 1 links=\(count(1))")
        report("native reader files: a message that names files has its own line, and a missing record, a note and a kind nobody knows draw no chip",
               count(2) == 2 && t2.contains("my plan v2.md") && count(3) == 2 && t3.contains("gone.md") && t3.contains("unnamed.md") && !t3.contains("archive.bin") && !t3.contains("thing.xyz"),
               "message links=\(count(2)) turn 3 links=\(count(3))")
        report("native reader files: more than eight files show eight chips and a count of the rest",
               count(4) == 8 && t4.contains("and 3 more") && t4.contains("part8.md") && !t4.contains("part9.md"), "turn 4 links=\(count(4))")
        c.scrollToTurn(uid: u(0)); c.settle(); await wait(0.4)
        await shot(model, "native-reader-files-chips-light.png")
        c.scrollToTurn(uid: u(4)); c.settle(); await wait(0.3)
        await shot(model, "native-reader-files-chips-many-light.png")

        // 4. A click on a chip opens the file in the view. The view's "Open in editor" goes through the existing check of the path and its notice; a page
        // goes to the system's opener (here a recorder), and a picture is shown in the view until "Open alone".
        func opened(_ file: String) async {
            _ = await NativeReaderCheck.until(wait, 10) { reader.documentsOpen && reader.currentDocument?.id == file && reader.documentContent != .opening && reader.documentContent != .empty }
        }
        model.toastText = nil; model.toastDetail = nil
        let clickedPlan = click(F.plan, turn: 0)
        await opened(F.plan)
        report("native reader files: a click on a markdown chip opens the file in the view, not in the Editor",
               clickedPlan && reader.documentsOpen && reader.documentContent == .markdown && model.mode == saved.mode && model.editor.docs.isEmpty,
               "clicked=\(clickedPlan) open=\(reader.documentsOpen) mode=\(model.mode.rawValue)")
        reader.openInEditor()
        await wait(0.6)
        report("native reader files: \"Open in editor\" opens the file in the Editor", model.mode == .editor && samePath(model.editor.current?.url, root.appendingPathComponent("notes/plan.md")),
               "mode=\(model.mode.rawValue) open=\(model.editor.current?.url?.lastPathComponent ?? "-")")
        for d in model.editor.docs { _ = model.editor.close(d) }
        model.mode = saved.mode
        reader.closeDocuments()
        let clickedGone = click(F.gone, turn: 3)
        await opened(F.gone)
        report("native reader files: a chip for a file that is gone says so in the view",
               clickedGone && reader.documentContent == .failed("The file could not be opened: That file is gone.") && model.editor.docs.isEmpty,
               "clicked=\(clickedGone) mode=\(model.mode.rawValue)")
        reader.closeDocuments()
        let clickedPage = click(F.page, turn: 1)
        await opened(F.page)
        reader.closeDocuments()
        let clickedShot = click(F.shot, turn: 1)
        await opened(F.shot)
        let beforeAlone = systemOpened.map(\.lastPathComponent)
        reader.openAlone()
        await wait(0.3)
        report("native reader files: a page goes to the system's opener (a recorder here), and a picture only by \"Open alone\"",
               clickedPage && clickedShot && beforeAlone == ["index.html"] && systemOpened.map(\.lastPathComponent) == ["index.html", "shot.png"] && model.editor.docs.isEmpty && model.toastText == nil,
               "opened=\(systemOpened.map(\.lastPathComponent)) mode=\(model.mode.rawValue)")
        reader.closeDocuments()
        // A record can say what it likes: a name that does not fit its kind, and a page that is not there, are refused before the system is asked.
        systemOpened = []
        reader.onOpenExternal?(root.appendingPathComponent("site/run.command").path, .html)
        let nameNotice = (model.toastText, model.toastDetail)
        model.toastText = nil; model.toastDetail = nil
        reader.onOpenExternal?(root.appendingPathComponent("site/missing.html").path, .html)
        let missingNotice = (model.toastText, model.toastDetail)
        // A link that is called a page but leads to a file that is not one: the name rule is asked again of where it leads, so the system is never handed it.
        model.toastText = nil; model.toastDetail = nil
        let plainFile = root.appendingPathComponent("site/plain.txt"), pageLink = root.appendingPathComponent("site/looks-like-a-page.html")
        try? "ordinary text\n".write(to: plainFile, atomically: true, encoding: .utf8)
        try? FileManager.default.createSymbolicLink(at: pageLink, withDestinationURL: plainFile)
        reader.onOpenExternal?(pageLink.path, .html)
        let linkNotice = (model.toastText, model.toastDetail)
        report("native reader files: a link named like a page that leads to another kind of file is refused, and the system is not asked",
               systemOpened.isEmpty && linkNotice.0 == "Conn did not open “looks-like-a-page.html”" && linkNotice.1 == "It is a link to a file that does not end like a web page", "notice=\(linkNotice.0 ?? "nil") / \(linkNotice.1 ?? "nil") opened=\(systemOpened.count)")
        report("native reader files: a name that does not fit its kind, and a page that is not there, are refused with a notice and the system is not asked",
               systemOpened.isEmpty && nameNotice.0 == "Conn did not open “run.command”" && nameNotice.1 == "Its name does not end in .htm or .html" && missingNotice.0 == "Conn did not open “missing.html”" && missingNotice.1 == "It does not exist",
               "name=\(nameNotice.0 ?? "nil") / \(nameNotice.1 ?? "nil") missing=\(missingNotice.1 ?? "nil") opened=\(systemOpened.count)")
        model.toastText = nil; model.toastDetail = nil

        // 5. The chips in the dark appearance.
        model.appearance = .dark; await wait(0.6)
        c.scrollToTurn(uid: u(0)); c.settle(); await wait(0.4)
        await shot(model, "native-reader-files-chips-dark.png")
        model.appearance = saved.appearance; await wait(0.3)

        // 6. A switch of conversation takes the list and the view away.
        reader.open(tab: .documents)
        reader.show(session: FakeReaderData.fixtureSessions[0])
        _ = await NativeReaderCheck.until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == FakeReaderData.fixtureSessions[0] }
        report("native reader files: another conversation has no files listed and no view open", reader.listedDocuments.isEmpty && !reader.documentsOpen, "files=\(reader.listedDocuments.count) view=\(reader.documentsOpen)")

        // Back as it was.
        reader.documentsChoice.change { $0 = choiceBefore }
        reader.source = sourceBefore
        reader.show(session: FakeReaderData.fixtureSessions[0])
        model.nativeReaderOn = saved.on
        model.showWeb = saved.web
        model.webTab = saved.tab
        await wait(0.3)
        // The run's folder of ordinary files stays in the system's temporary folder for its own cleanup.
    }
}
