// `--ui-check` steps for creating a markdown file in the Editor (README "New markdown file"): File > New Markdown File… (Opt+Cmd+N), the Explorer's button and menus, and what
// the panel is set to; then the file the editor makes: the right name, empty on disk, open as its text with the keyboard in it, shown and selected in the Explorer, typed into and
// saved, and never replaced when the name is taken. Everything runs on an invented folder in the temp directory and no panel is shown (a panel is modal and takes focus): the
// panel is built and read, and the creation is driven the way the panel's OK drives it.
//
//   CONN_UI_CHECK_ONLY=new-markdown ./run.sh --fixture --ui-check
import SwiftUI
import AppKit
import ConnCore

@MainActor
enum NewMarkdownCheck {
    private static func find<T: NSView>(_ type: T.Type, in root: NSView) -> T? {
        if let v = root as? T { return v }
        for s in root.subviews { if let v = find(type, in: s) { return v } }
        return nil
    }

    private static func same(_ a: URL?, _ b: URL) -> Bool { a?.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path }

    /// Reads the whole menu bar, so `agent-menus` runs it again on the menus of a launch with the Agent view on.
    static func keyClash(report: (String, Bool, String) -> Void) {
        var clashes: [String] = []
        func scan(_ m: NSMenu) { for i in m.items where !i.isSeparatorItem {
            if i.keyEquivalent == "n", i.keyEquivalentModifierMask.intersection([.command, .option, .shift, .control]) == [.command, .option], i.title != "New Markdown File…" { clashes.append(i.title) }
            if let sub = i.submenu { scan(sub) } } }
        if let main = NSApp.mainMenu { scan(main) }
        report("no other menu item uses Opt+Cmd+N", clashes.isEmpty, "clashes=\(clashes)")
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        let ed = model.editor
        guard let win = Capture.mainWindow() else { report("the new markdown file checks need a window", false, "no window"); return }
        func until(_ timeout: Double = 8, _ done: () -> Bool) async { var t = 0.0; while t < timeout, !done() { await wait(0.1); t += 0.1 } }
        func shot(_ name: String) async {
            guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
            await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        }
        let saved = (mode: model.mode, explorer: model.explorerVisible, sidebar: model.sidebarVisible, size: win.contentView?.frame.size ?? NSSize(width: 1500, height: 900))
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("conn-ui-check-\(UUID().uuidString)/notes-project", isDirectory: true)
        do {
            try fm.createDirectory(at: root.appendingPathComponent("Ideas"), withIntermediateDirectories: true)
            try Data("# Notes project\n\nAn invented folder for Conn's checks.\n".utf8).write(to: root.appendingPathComponent("README.md"))
            try Data("# Seed\n".utf8).write(to: root.appendingPathComponent("Ideas/seed.md"))
        } catch { report("the new markdown file checks need a scratch folder", false, "\(error)"); return }
        for d in ed.docs { _ = ed.close(d) }
        ed.closeFolder()
        model.mode = .editor; model.sidebarVisible = true; model.explorerVisible = true
        win.setContentSize(NSSize(width: 1500, height: 900)); await wait(0.6)
        defer {
            for d in ed.docs { _ = ed.close(d) }
            ed.closeFolder()
            model.mode = saved.mode; model.explorerVisible = saved.explorer; model.sidebarVisible = saved.sidebar
            win.setContentSize(saved.size)
        }
        guard ed.openFolder(root, focus: nil), var f = ed.folder else { report("the scratch folder opens in the Explorer", false, "alert=\(ed.alert ?? "nil")"); return }
        await until { f.rows.contains { $0.id == "README.md" } }
        f.setExpanded("Ideas", true)
        await until { f.rows.contains { $0.id == "Ideas/seed.md" } }

        // MARK: the menu item and its key
        let fileMenu = NSApp.mainMenu?.items.first { $0.title == "File" }?.submenu
        let item = fileMenu?.items.first { $0.title == "New Markdown File…" }
        let mods = item?.keyEquivalentModifierMask.intersection([.command, .option, .shift, .control])
        let titles = fileMenu?.items.map(\.title) ?? []
        report("File has New Markdown File… on Opt+Cmd+N, right after New Document (Cmd+N)",
               item?.keyEquivalent == "n" && mods == [.command, .option] && titles.firstIndex(of: "New Document").map { $0 + 1 } == titles.firstIndex(of: "New Markdown File…"),
               "key=\(item?.keyEquivalent ?? "-") mods=\(mods?.rawValue ?? 0) titles=\(titles.prefix(4))")
        keyClash(report: report)

        // MARK: the panel
        // On a hosted CI Mac every setting of a new panel read back empty in these steps, as if the system's panel service had not answered yet. So they wait for a panel that keeps
        // what it is given, and each step says how long that took. On a Mac where the first panel does, nothing waits.
        let asked = ProcessInfo.processInfo.systemUptime
        await until(20) { !(ed.newMarkdownPanel().prompt ?? "").isEmpty }
        let answered = String(format: "%.1f", ProcessInfo.processInfo.systemUptime - asked)
        func readPanel(_ p: NSSavePanel) -> String { "dir=\(p.directoryURL?.path ?? "nil") name=\(p.nameFieldStringValue) types=\(p.allowedContentTypes.map(\.identifier)) prompt=\(p.prompt ?? "-") waited=\(answered) s" }
        let p1 = ed.newMarkdownPanel()
        report("the panel starts in the opened folder and offers Untitled.md, for markdown names only, with a Create button", same(p1.directoryURL, root) && p1.nameFieldStringValue == "Untitled.md"
               && p1.allowedContentTypes.contains { $0.preferredFilenameExtension == "md" } && !p1.allowsOtherFileTypes && p1.canCreateDirectories && p1.prompt == "Create", readPanel(p1))
        f.selection = "Ideas"
        let p2 = ed.newMarkdownPanel()
        report("with a folder row selected the panel starts in that folder", same(ed.newFileDirectory, root.appendingPathComponent("Ideas")) && same(p2.directoryURL, root.appendingPathComponent("Ideas")), readPanel(p2))
        f.selection = "Ideas/seed.md"
        report("with a file row selected the panel starts in that file's folder", same(ed.newMarkdownPanel().directoryURL, root.appendingPathComponent("Ideas")), readPanel(ed.newMarkdownPanel()))
        f.selection = nil
        let given = root.appendingPathComponent("Ideas")
        report("a folder given by a right click wins over the selection", same(ed.newMarkdownPanel(in: given).directoryURL, given), readPanel(ed.newMarkdownPanel(in: given)))
        ed.closeFolder()
        let p3 = ed.newMarkdownPanel(fallback: root.path)
        report("with no folder open the panel starts in the selected agent's directory", same(p3.directoryURL, root) && p3.nameFieldStringValue == "Untitled.md", readPanel(p3))
        report("with no folder and no directory the panel still offers Untitled.md", ed.newMarkdownPanel(fallback: "/nonexistent-conn-check").nameFieldStringValue == "Untitled.md", readPanel(ed.newMarkdownPanel(fallback: "/nonexistent-conn-check")))
        guard ed.openFolder(root, focus: nil), let reopened = ed.folder else { report("the scratch folder opens again", false, ""); return }
        f = reopened
        await until { f.rows.contains { $0.id == "README.md" } }

        // MARK: the file the panel's OK makes
        let before = ed.docs.count
        let d = ed.createMarkdownFile(at: root.appendingPathComponent("Meeting"))
        let made = root.appendingPathComponent("Meeting.md")
        let size = (try? fm.attributesOfItem(atPath: made.path)[.size] as? NSNumber)?.intValue ?? -1
        report("a name typed without an extension makes Meeting.md, empty on disk", d != nil && fm.fileExists(atPath: made.path) && size == 0 && d?.url?.lastPathComponent == "Meeting.md", "doc=\(d?.title ?? "nil") size=\(size) alert=\(ed.alert ?? "nil")")
        report("it opens as a kept tab, selected, a markdown file that is not unsaved", d != nil && ed.docs.count == before + 1 && ed.selectedID == d?.id && d?.isPreview == false && d?.isMarkdown == true && d?.isDirty == false,
               "docs=\(ed.docs.count) selected=\(ed.selectedID == d?.id) preview=\(String(describing: d?.isPreview)) md=\(String(describing: d?.isMarkdown)) dirty=\(String(describing: d?.isDirty))")
        report("it opens as its text, not as an empty drawn page, so there is something to type into", d.map { !ed.isRendered($0) } == true, "rendered=\(String(describing: d.map(ed.isRendered)))")
        await until { f.rows.contains { $0.id == "Meeting.md" } && f.selection == "Meeting.md" }
        report("the Explorer shows the new file and selects it", f.rows.contains { $0.id == "Meeting.md" } && f.selection == "Meeting.md", "selection=\(f.selection ?? "nil") rows=\(f.rows.map(\.id))")
        await until(10) { ed.activeTextView?.window?.firstResponder === ed.activeTextView && ed.activeTextView != nil }
        let tv = ed.activeTextView
        report("the text view is the editor's and has the keyboard", tv != nil && tv?.window?.firstResponder === tv && tv?.isEditable == true,
               "tv=\(tv != nil) inWindow=\(tv?.window != nil) sameAsNow=\(tv === ed.activeTextView) rendered=\(d.map(ed.isRendered).map(String.init(describing:)) ?? "nil") first=\(String(describing: tv?.window?.firstResponder ?? Capture.mainWindow()?.firstResponder).prefix(60))")
        await shot("new-markdown-1-opened.png")

        // Typed into, saved, and the same text on disk.
        tv?.insertText("# Meeting\n\nAgenda\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        await wait(0.3)
        report("what is typed lands in the document and marks it unsaved", d?.text == "# Meeting\n\nAgenda\n" && d?.isDirty == true, "text=\(d?.text.debugDescription ?? "nil") dirty=\(String(describing: d?.isDirty))")
        if let d = d { ed.save(d) }
        report("Save writes it to the same file", (try? String(contentsOf: made, encoding: .utf8)) == "# Meeting\n\nAgenda\n" && d?.isDirty == false && ed.alert == nil, "disk=\((try? String(contentsOf: made, encoding: .utf8))?.debugDescription ?? "nil") alert=\(ed.alert ?? "nil")")
        if let d = d { ed.setRendered(true, for: d) }
        await until(12) { d != nil && ed.markdown.displayedDoc == d?.id && !ed.markdown.headings.isEmpty }
        await wait(0.8)
        await shot("new-markdown-2-rendered.png")
        report("the Rendered view then draws what was typed, with its heading in the list of contents", d.map { ed.isRendered($0) } == true && ed.markdown.displayedDoc == d?.id && ed.markdown.headings.map(\.text) == ["Meeting"],
               "rendered=\(String(describing: d.map(ed.isRendered))) headings=\(ed.markdown.headings.map(\.text))")

        // MARK: names
        let again = ed.createMarkdownFile(at: root.appendingPathComponent("Meeting"))
        report("the same name again opens the file that is there and replaces nothing", again === d && ed.docs.count == before + 1 && (try? String(contentsOf: made, encoding: .utf8)) == "# Meeting\n\nAgenda\n"
               && model.toastText == "Meeting.md was already there", "same=\(again === d) toast=\(model.toastText ?? "nil")")
        let txt = ed.createMarkdownFile(at: root.appendingPathComponent("todo.txt"))
        report("another extension is still made markdown (todo.txt.md)", txt?.url?.lastPathComponent == "todo.txt.md" && fm.fileExists(atPath: root.appendingPathComponent("todo.txt.md").path) && !fm.fileExists(atPath: root.appendingPathComponent("todo.txt").path),
               "doc=\(txt?.title ?? "nil")")
        let long = ed.createMarkdownFile(at: root.appendingPathComponent("Ideas/plan.markdown"))
        report("a markdown extension is kept, and a file can go in a folder below", long?.url?.lastPathComponent == "plan.markdown" && fm.fileExists(atPath: root.appendingPathComponent("Ideas/plan.markdown").path), "doc=\(long?.title ?? "nil")")
        _ = ed.createMarkdownFile(at: root.appendingPathComponent("Untitled.md"))
        f.selection = nil
        report("the default name counts up past the names taken (Untitled 2.md)", ed.newMarkdownPanel().nameFieldStringValue == "Untitled 2.md", readPanel(ed.newMarkdownPanel()))
        ed.alert = nil
        let gone = ed.createMarkdownFile(at: root.appendingPathComponent("gone/x"))
        report("a folder that is not there is said in an alert and nothing is made", gone == nil && ed.alert?.contains("gone") == true && !fm.fileExists(atPath: root.appendingPathComponent("gone").path), "alert=\(ed.alert ?? "nil")")
        ed.alert = nil

        // MARK: the Explorer's menus
        await until { f.rows.contains { $0.id == "Ideas" } }
        if let t = find(ExplorerTableView.self, in: win.contentView!), let fileRow = f.rows.firstIndex(where: { $0.kind == .file }), let m = t.menuForRow?(fileRow) {
            report("a right click on a file row offers New Markdown File Here…", m.items.contains { $0.title == "New Markdown File Here…" && $0.isEnabled }, "items=\(m.items.map(\.title))")
        } else { report("a right click on a file row offers its menu", false, "no table or file row") }
        if let t = find(ExplorerTableView.self, in: win.contentView!), let folderRow = f.rows.firstIndex(where: { $0.kind == .folder }), let m = t.menuForRow?(folderRow) {
            report("a right click on a folder row offers New Markdown File Here…", m.items.contains { $0.title == "New Markdown File Here…" && $0.isEnabled }, "items=\(m.items.map(\.title))")
        } else { report("a right click on a folder row offers its menu", false, "no table or folder row") }

        // MARK: the Explorer at its narrowest: the header now holds four buttons beside its name (a picture to look at; nothing to measure)
        let savedWidth = model.explorerWidth
        model.explorerWidth = ExplorerLayout.minWidth
        await wait(0.8)
        await shot("new-markdown-4-narrow-explorer.png")
        model.explorerWidth = savedWidth
        await wait(0.3)

        // MARK: the empty Editor
        for doc in ed.docs { _ = ed.close(doc) }
        await wait(0.6)
        report("with every tab closed the Editor is empty", ed.current == nil, "docs=\(ed.docs.count)")
        await shot("new-markdown-3-empty-editor.png")
    }
}
