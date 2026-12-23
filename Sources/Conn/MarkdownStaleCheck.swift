// `--ui-check` steps for opening a file that is already open in the Editor (README "Opening a file shows what is on disk now"): a markdown file another program changed after its tab read it is
// opened again the way a person opens one (a click in the Explorer, Finder's Open With and a drop, which are one door in the app, a link in a rendered file), and the tab and the drawn page must
// show what is on disk now, not what the tab read when it was first opened. Unsaved edits are never replaced. Everything runs on invented files in a temporary folder.
//
//   CONN_UI_CHECK_ONLY=md-stale ./run.sh --fixture --ui-check            (also part of the full --ui-check)
import SwiftUI
import AppKit
import WebKit
import ConnCore

@MainActor
enum MarkdownStaleCheck {
    private static func same(_ a: URL?, _ b: URL) -> Bool { a?.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture else { print("ui-check: SKIP opening an already open file (invented files only; run with --fixture)"); return }
        guard let win = Capture.mainWindow() else { report("opening an already open file needs a window", false, "no window"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let ed = model.editor
        func until(_ timeout: Double = 8, _ done: () async -> Bool) async { var t = 0.0; while t < timeout { if await done() { return }; await wait(0.1); t += 0.1 }; _ = await done() }
        func shot(_ name: String) async {
            guard let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        }
        /// The text the rendered page draws now.
        func page() async -> String {
            let r = try? await ed.markdown.webView.callAsyncJavaScript("return document.body ? document.body.innerText : ''", arguments: [:], in: nil, contentWorld: .page)
            return (r as? String) ?? ""
        }
        let saved = (mode: model.mode, explorer: model.explorerVisible, sidebar: model.sidebarVisible, web: model.showWeb, size: win.contentView?.frame.size ?? NSSize(width: 1500, height: 900))
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("conn-ui-check-md-stale-\(UUID().uuidString)/notes", isDirectory: true)
        let plan = root.appendingPathComponent("plan.md"), other = root.appendingPathComponent("other.md")
        /// What a plan says: one word on the line the checks look for.
        func body(_ word: String) -> String { "# Plan\n\nThe wording is \(word).\n\n## Next steps\n\n- one\n- two\n" }
        var tick = 0.0
        /// Another program saves the file: new text, and a modification time that is never the one before (unless `keepStamp` puts the old one back).
        func disk(_ url: URL, _ text: String, keepStamp: Bool = false) {
            let before = DiskStamp.read(url)
            try? Data(text.utf8).write(to: url, options: .atomic)
            tick += 10
            let when = keepStamp ? (before?.modified ?? Date()) : Date().addingTimeInterval(tick)
            try? fm.setAttributes([.modificationDate: when], ofItemAtPath: url.path)
        }
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try Data(body("ALPHA").utf8).write(to: plan)
            try Data("# Other file\n\nA second tab, so the plan is not the one on screen.\n\n[the plan](plan.md)\n".utf8).write(to: other)
        } catch { report("opening an already open file needs a scratch folder", false, "\(error)"); return }
        for d in ed.docs { _ = ed.close(d) }
        ed.closeFolder()
        model.mode = .editor; model.showWeb = false; model.sidebarVisible = true; model.explorerVisible = true
        win.setContentSize(NSSize(width: 1500, height: 900)); await wait(0.6)
        defer {
            for d in ed.docs { _ = ed.close(d) }
            ed.closeFolder()
            model.mode = saved.mode; model.explorerVisible = saved.explorer; model.sidebarVisible = saved.sidebar; model.showWeb = saved.web
            win.setContentSize(saved.size)
        }
        guard ed.openFolder(root, focus: nil) else { report("the scratch folder opens in the Explorer", false, "alert=\(ed.alert ?? "nil")"); return }

        // 1. The tab reads the file when it is first opened (a click on its row in the Explorer: a kept tab here).
        guard let doc = ed.open(plan, preview: false, focus: .explorer) else { report("a markdown file opens in a tab", false, "alert=\(ed.alert ?? "nil")"); return }
        await until { await page().contains("ALPHA") }
        report("a markdown file opens drawn, with the words it has on disk", doc.text.contains("ALPHA") && ed.isRendered(doc), "text has ALPHA=\(doc.text.contains("ALPHA")) rendered=\(ed.isRendered(doc))")

        // 2. Another program saves a new version; the editor notices after a moment and offers the Reload banner. A click on the file in the Explorer (the same open) then must show the new one.
        disk(plan, body("BRAVO"))
        await until(6) { doc.changedOnDisk }
        report("the editor notices that the file changed on disk (the banner is offered)", doc.changedOnDisk && doc.text.contains("ALPHA"), "changedOnDisk=\(doc.changedOnDisk) text=\(doc.text.contains("ALPHA") ? "old" : "new")")
        await shot("md-stale-1-before-click.png")
        let again = ed.open(plan, preview: true, focus: .explorer)
        await until { await page().contains("BRAVO") }
        let p2 = await page()
        report("a click on the file in the Explorer shows what is on disk now, in the tab and in the drawn page", again === doc && doc.text.contains("BRAVO") && p2.contains("BRAVO") && !p2.contains("ALPHA"),
               "same tab=\(again === doc) text=\(doc.text.contains("BRAVO") ? "new" : "old") page=\(p2.contains("BRAVO") ? "new" : p2.contains("ALPHA") ? "old" : "other")")
        report("... in the same tab, with the banner gone", ed.docs.count == 1 && !doc.changedOnDisk && !doc.isDirty, "tabs=\(ed.docs.count) changedOnDisk=\(doc.changedOnDisk) dirty=\(doc.isDirty)")
        await shot("md-stale-2-after-click.png")

        // 3. Finder's Open With, a drop on the window or the Dock icon, `conn file.md`, Open… and Open Recent, and a click in the reader are one door: AppModel.openFromOutside. The file was saved a moment
        // ago, before the editor's own look (every two seconds) has seen it: nothing has said so yet.
        disk(plan, body("CHARLIE"))
        model.openFromOutside([plan])
        await until { await page().contains("CHARLIE") }
        let p3 = await page()
        report("Open With on a file that changed a moment ago shows what is on disk now", doc.text.contains("CHARLIE") && p3.contains("CHARLIE") && ed.docs.count == 1, "text=\(doc.text.contains("CHARLIE") ? "new" : "old") page=\(p3.contains("CHARLIE") ? "new" : "old") tabs=\(ed.docs.count)")

        // 4. The plan is not the tab on screen: another file is. It changes, and is opened from outside: it comes to the front with its new text.
        guard let second = ed.open(other, preview: false, focus: .explorer) else { report("a second markdown file opens", false, "alert=\(ed.alert ?? "nil")"); return }
        await until { await page().contains("A second tab") }
        disk(plan, body("DELTA"))
        model.openFromOutside([plan])
        await until { await page().contains("DELTA") }
        let p4 = await page()
        report("a file in a tab behind the front one, opened again, comes to the front with what is on disk now", ed.current === doc && second !== doc && doc.text.contains("DELTA") && p4.contains("DELTA"),
               "current is the plan=\(ed.current === doc) text=\(doc.text.contains("DELTA") ? "new" : "old") page=\(p4.contains("DELTA") ? "new" : "old")")

        // 5. A link in a rendered file (the reader's link and the page's own links come through the same open).
        ed.selectedID = second.id
        await until { await page().contains("A second tab") }
        disk(plan, body("ECHOES"))
        ed.openLinked(plan, fragment: nil)
        await until { await page().contains("ECHOES") }
        let p5 = await page()
        report("a link to the file in a rendered page shows what is on disk now", ed.current === doc && doc.text.contains("ECHOES") && p5.contains("ECHOES"), "text=\(doc.text.contains("ECHOES") ? "new" : "old") page=\(p5.contains("ECHOES") ? "new" : "old")")

        // 6. The text view (Source) of the same tab.
        ed.setRendered(false, for: doc)
        await wait(0.8)
        disk(plan, body("FOXTROT"))
        model.openFromOutside([plan])
        await until { doc.text.contains("FOXTROT") }
        await wait(0.5)
        let shown = ed.activeTextView?.string
        report("the Source view shows what is on disk now", doc.text.contains("FOXTROT") && !(shown?.contains("ECHOES") ?? false), "text=\(doc.text.contains("FOXTROT") ? "new" : "old") textView=\(shown.map { $0.contains("FOXTROT") ? "new" : $0.contains("ECHOES") ? "old" : "other" } ?? "none")")
        ed.setRendered(true, for: doc)
        await wait(0.5)

        // 7. Unsaved edits are never replaced: the file on disk is newer, the tab keeps what the person typed, and says so at once (the Reload banner), not after the next look.
        let mine = body("FOXTROT") + "\nMY UNSAVED LINE\n"
        doc.text = mine
        disk(plan, body("GOLF"))
        model.openFromOutside([plan])
        report("a tab with unsaved edits keeps them when the file is opened again, and offers the Reload banner at once", doc.text == mine && doc.isDirty && doc.changedOnDisk, "kept=\(doc.text == mine) dirty=\(doc.isDirty) changedOnDisk=\(doc.changedOnDisk)")
        ed.reload(doc)
        await until { await page().contains("GOLF") }
        report("... and Reload (the banner's button) brings the file's text", doc.text.contains("GOLF") && !doc.isDirty && !doc.changedOnDisk, "text=\(doc.text.contains("GOLF") ? "new" : "old") dirty=\(doc.isDirty)")

        // 8. A copy that keeps the size and the modification time (`cp -p`, a restore, git) is a change the file's stamp cannot see: opening still shows it.
        let stamp = DiskStamp.read(plan)
        disk(plan, body("GOLD"), keepStamp: true)
        let kept = DiskStamp.read(plan) == stamp
        model.openFromOutside([plan])
        await until { await page().contains("GOLD") }
        let p8 = await page()
        report("a changed file with the same size and modification time shows what is on disk now", kept && doc.text.contains("GOLD") && p8.contains("GOLD"), "stampKept=\(kept) text=\(doc.text.contains("GOLD") ? "new" : "old") page=\(p8.contains("GOLD") ? "new" : "old")")

        // 9. A file that grew past what the editor edits opens as its first megabyte, read-only, as any file that big does.
        var huge = "# Plan\n\nThe wording is HUGE.\n\n"
        let line = "A line of filler text to make this file larger than the editor edits.\n"
        huge += String(repeating: line, count: (TextFile.sizeLimit / line.utf8.count) + 200)
        disk(plan, huge)
        model.openFromOutside([plan])
        await until { doc.kind == .large }
        report("a file that grew over the size limit shows as its first megabyte, read-only", doc.kind == .large && doc.isReadOnly && doc.text.contains("HUGE") && doc.text.utf8.count <= TextFile.headLimit, "kind=\(doc.kind) bytes=\(doc.text.utf8.count) total=\(doc.totalBytes)")
        disk(plan, body("INDIA"))
        model.openFromOutside([plan])
        await until { doc.kind == .text }
        await until { await page().contains("INDIA") }
        report("... and when it is small again it is the editable text again", doc.kind == .text && !doc.isReadOnly && doc.text.contains("INDIA"), "kind=\(doc.kind)")

        // 10. A file nobody has open is read when it is opened (it always was).
        _ = ed.close(doc)
        disk(plan, body("JULIET"))
        let fresh = ed.open(plan, preview: false, focus: .explorer)
        await until { await page().contains("JULIET") }
        report("a file with no tab opens with what is on disk now", fresh?.text.contains("JULIET") ?? false, "text=\(fresh?.text.contains("JULIET") == true ? "new" : "old")")
        await shot("md-stale-3-closed-and-reopened.png")
    }
}
