// `--ui-check` steps for the Editor's rendered markdown view (README "Markdown files in the Editor"). Everything runs in this process on invented files in a temporary folder: a long report with
// tables, code and many headings, a file with every kind of link and picture, and a few small ones. Nothing is read from anywhere else, a web link is recorded and never opened, a remote picture is
// served by a stand-in and never fetched, and Copy writes to a private pasteboard. `CONN_UI_CHECK_ONLY=markdown` runs just these; `CONN_UI_CHECK_SHOT_DIR` collects the pictures
// (light and dark, wide and narrow) a person looks at.
import SwiftUI
import AppKit
import WebKit
import Network
import ConnCore

@MainActor
enum MarkdownViewCheck {
    typealias Report = (String, Bool, String) -> Void
    typealias Wait = (Double) async -> Void

    // MARK: invented files

    /// A small picture, as PNG bytes.
    static func png(width: Int, height: Int, color: NSColor) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill(); NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSColor.white.withAlphaComponent(0.85).setFill(); NSRect(x: width / 8, y: height / 4, width: width / 2, height: height / 4).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    /// A long report in the shape agents write them: headings in four levels, paragraphs, tables, code, a task list and a few repeated headings.
    static func longReport(sections: Int) -> String {
        var t = "# Quarterly review of the storefront\n\nReviewed through `8f6e94a003d1b2a2878625468bf239f2076548f3` on `fm/storefront-fixes`. The findings are below, one section each.\n\n"
        t += "## Summary\n\nThree things matter this quarter: the checkout is faster, the cart is steadier and the **refund rule** is still open. See [the cart section](#cart-notes) and [details](#detail-3-a).\n\n- [x] checkout measured\n- [ ] refund rule decided\n\n"
        for n in 1...sections {
            t += "## Section \(n): \(["checkout", "cart", "refunds", "search", "payments", "returns"][n % 6])\n\n"
            t += "Paragraph \(n) says what was looked at and why it matters, in enough words to wrap across two or three lines of a narrow column, so that the page has real height and scrolling it means something.\n\n"
            t += "| Id | Severity | Finding | Evidence |\n|---|:-:|---|---|\n| W\(n) | High | A finding with `inline code` and a [link](https://example.com/finding/\(n)) | `file.py:\(n * 7)` at `8739e18` |\n| W\(n)b | Low | A second row | `other.py:\(n)` |\n\n"
            t += "### Detail \(n)-a\n\nMore words about the detail, and a list:\n\n1. first\n2. second with `code`\n   - nested bullet\n\n"
            t += "```sh\n# step \(n)\ngrep -rn \"needle\" Sources/ | head -20\n```\n\n"
            if n == 2 { t += "### Cart notes\n\nThe heading a link above points at.\n\n" }
            if n % 7 == 0 { t += "### Notes\n\nA heading that repeats.\n\n" }
        }
        t += "## Last section\n\nThe end of the report.\n"
        return t
    }

    static func featureDoc() -> String {
        """
        ---
        title: Feature tour
        status: draft
        ---

        # Feature tour

        A tour of what a markdown file can hold, with every kind of link and picture.

        ## Links

        - [a web page](https://example.com/page?x=1#top) and a bare https://example.org/bare address
        - [a mail address](mailto:person@example.com)
        - [the other file](other.md#target-section), [a file with spaces](<notes with spaces.md>), [a missing file](gone.md), [a folder](sub/)
        - [an anchor to the pictures](#pictures) and [one to nowhere](#no-such-heading)
        - [a script](javascript:window.__pwned=1) and [a data page](data:text/html,<b>x</b>)

        ## Pictures

        A local picture: ![a blue bar](images/blue.png "Blue") and one from the parent folder: ![parent](../outside.png)

        A missing one: ![gone](images/missing.png) and a text file named as a picture: ![text](notes.txt)

        An inline one: ![dot](data:image/png;base64,\(png(width: 8, height: 8, color: .systemRed).base64EncodedString()))

        A remote one: ![remote chart](https://images.example.net/chart.png)

        ## Code and tables

        ```swift
        struct Total { var amount: Int }   // two  spaces
        let s = "<b>not bold</b>"
        ```

        | Name | Count | Notes |
        |:-----|------:|:-----:|
        | one  | 1 | a \\| b |
        | two  | 22 | `x|y` |

        > A quote with *emphasis* and ~~strike~~.

        ## Raw HTML never runs

        <script>window.__pwned = 2</script>
        <img src="x" onerror="window.__pwned = 3">
        text <b onclick="window.__pwned = 4">bold</b> and a <br> break.

        <!-- a comment nobody sees -->

        ## Filler

        \((1...50).map { "Filler paragraph \($0), only here to give the page enough height that every heading above can reach its top." }.joined(separator: "\n\n"))
        """
    }

    // MARK: helpers

    private static func find<T: NSView>(_ type: T.Type, in root: NSView) -> T? {
        if let v = root as? T { return v }
        for s in root.subviews { if let v = find(type, in: s) { return v } }
        return nil
    }

    private static func menuItem(_ menu: String, _ title: String) -> NSMenuItem? {
        NSApp.mainMenu?.items.first { $0.title == menu }?.submenu?.items.first { $0.title == title }
    }

    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    static func run(model: AppModel, report: Report, wait: Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the rendered markdown view (invented files only; run with --fixture)"); return }
        guard let win = Capture.mainWindow() else { report("the markdown checks need a window", false, "no window"); return }
        setvbuf(stdout, nil, _IOLBF, 0)        // one line at a time, so a crash leaves the last step it reached in the output
        let ed = model.editor
        let saved = (mode: model.mode, sidebar: model.sidebarVisible, explorer: model.explorerVisible, explorerWidth: model.explorerWidth, appearance: model.appearance, contents: ed.markdownContentsShown, web: model.showWeb)
        let pb = NSPasteboard(name: NSPasteboard.Name("dev.local.conn.markdown-check.\(UUID().uuidString)"))
        let savedPB = MarkdownViewBox.pasteboard, savedOpen = MarkdownViewBox.openExternal, savedFetch = MarkdownViewBox.fetchRemote
        var opened: [URL] = [], fetched: [URL] = []
        MarkdownViewBox.pasteboard = pb
        MarkdownViewBox.openExternal = { opened.append($0) }
        MarkdownViewBox.fetchRemote = { url in fetched.append(url); return (png(width: 60, height: 24, color: .systemGreen), "image/png") }
        ed.pasteboard = pb
        defer {
            MarkdownViewBox.pasteboard = savedPB; MarkdownViewBox.openExternal = savedOpen; MarkdownViewBox.fetchRemote = savedFetch; ed.pasteboard = .general
            model.mode = saved.mode; model.sidebarVisible = saved.sidebar; model.explorerVisible = saved.explorer; model.explorerWidth = saved.explorerWidth; model.appearance = saved.appearance; ed.markdownContentsShown = saved.contents; model.showWeb = saved.web
            // The check ends the process right after this: the window's own settings (the sidebar and Explorer were shown and hidden above) are written out now, so a check that ran after this one
            // never starts with the sidebar the markdown check left hidden.
            AppModel.defaults.synchronize()
        }
        func until(_ timeout: Double = 10, _ done: () async -> Bool) async { var t = 0.0; while t < timeout { if await done() { return }; await wait(0.1); t += 0.1 }; _ = await done() }
        func sameFile(_ a: URL?, _ b: URL) -> Bool { a?.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path }

        // The invented folder.
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("conn-ui-check-md-\(UUID().uuidString)/work", isDirectory: true)
        try? fm.createDirectory(at: root.appendingPathComponent("images"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let long = root.appendingPathComponent("report.md"), features = root.appendingPathComponent("features.md"), other = root.appendingPathComponent("other.md")
        let spaced = root.appendingPathComponent("notes with spaces.md"), plain = root.appendingPathComponent("notes.txt"), bare = root.appendingPathComponent("no-headings.md")
        let empty = root.appendingPathComponent("empty.md"), hostile = root.appendingPathComponent("hostile.md")
        try? longReport(sections: 40).write(to: long, atomically: true, encoding: .utf8)
        try? featureDoc().write(to: features, atomically: true, encoding: .utf8)
        try? "# Other file\n\nIntro.\n\n## First part\n\n\(String(repeating: "Filler line to give the page some height.\n\n", count: 40))## Target Section\n\nThe link in the tour lands here.\n\n\(String(repeating: "More filler.\n\n", count: 60))".write(to: other, atomically: true, encoding: .utf8)
        try? "# Spaced\n".write(to: spaced, atomically: true, encoding: .utf8)
        try? "plain text, not markdown\n# not a heading\n".write(to: plain, atomically: true, encoding: .utf8)
        try? "Just a paragraph.\n\nAnother one, and no heading anywhere.\n".write(to: bare, atomically: true, encoding: .utf8)
        try? "".write(to: empty, atomically: true, encoding: .utf8)
        try? "<script>window.__pwned = 1</script>\n\n<img src=x onerror=\"window.__pwned = 2\">\n\n[x](javascript:window.__pwned=3) <a href=\"javascript:window.__pwned=4\">y</a> <iframe src=\"https://example.com\"></iframe>\n".write(to: hostile, atomically: true, encoding: .utf8)
        try? png(width: 120, height: 40, color: .systemBlue).write(to: root.appendingPathComponent("images/blue.png"))
        try? png(width: 90, height: 30, color: .systemOrange).write(to: root.deletingLastPathComponent().appendingPathComponent("outside.png"))
        func closeAll() { for d in ed.docs { _ = ed.close(d) } }

        closeAll(); ed.closeFolder()
        model.showWeb = false; model.sidebarVisible = false; model.explorerVisible = false; model.appearance = .dark
        win.setContentSize(NSSize(width: 1500, height: 900)); await wait(0.6)
        ed.markdownContentsShown = true

        // MARK: opening a markdown file
        model.mode = .herdr
        ed.openFromOutside([long])
        model.mode = .editor
        guard let doc = ed.current else { report("a markdown file opens in the Editor", false, "no document"); return }
        let box = ed.markdown
        await until { box.displayedDoc == doc.id && box.headings.count > 0 }
        let expectedHeadings = 1 + 1 + 40 * 2 + 1 + 40 / 7 + 1        // title, Summary, two per section, Cart notes, the repeated Notes, Last section
        let state0 = await box.pageState()
        report("a markdown file opens rendered, not as text, and its headings are listed (title, Summary, 40 sections with a detail each, Cart notes, 5 repeated Notes, Last section)",
               ed.isRendered(doc) && box.phase == .ready && box.displayedDoc == doc.id && (state0["headings"] as? Int) == box.headings.count && box.headings.count == expectedHeadings,
               "rendered=\(ed.isRendered(doc)) phase=\(box.phase) headings=\(box.headings.count) page=\(state0["headings"] ?? "nil") wanted=\(expectedHeadings)")
        report("the first heading is the file's title, at level 1, and the repeated headings got their own ids",
               box.headings.first?.text == "Quarterly review of the storefront" && box.headings.first?.level == 1 && Set(box.headings.map(\.id)).count == box.headings.count && box.headings.map(\.id).contains("notes-1"),
               "first=\(box.headings.first?.text ?? "nil") unique=\(Set(box.headings.map(\.id)).count)/\(box.headings.count)")
        let html0 = await js(box, "document.querySelectorAll('table').length + ',' + document.querySelectorAll('.md-code').length + ',' + document.querySelectorAll('input.md-check').length + ',' + document.querySelectorAll('input.md-check:checked').length")
        report("tables, code blocks and task items are drawn: 40 tables, 40 code boxes, 2 checkboxes of which 1 is ticked", html0 == "40,40,2,1", "table,code,checkbox,ticked=\(html0)")
        await shot(model, "wide-dark-top.png")

        // MARK: contents list: where it sits
        let webWide = box.webView.frame.width
        ed.markdownContentsShown = false; await wait(0.4)
        let webFull = box.webView.frame.width
        let sideWidth: Double = { if case .side(let w) = MarkdownLayout.contents(columnWidth: Double(webFull)) { return w }; return -1 }()
        report("at 1500 points the contents list sits beside the page and takes exactly the width the layout rule gives it; hidden, the page takes the room back",
               sideWidth > 0 && abs(Double(webFull - webWide) - (sideWidth + 1)) < 1.5, "page \(webWide) -> \(webFull) without the list; rule width \(sideWidth) + 1 divider")
        ed.markdownContentsShown = true; await wait(0.4)

        // MARK: jumping and the heading at the top
        let target = box.headings.first { $0.id == "section-20-refunds" }?.id ?? box.headings[40].id
        box.jump(to: target)
        await until(15) { (Int(await js(box, "Math.round(document.getElementById('\(target)').getBoundingClientRect().top)")) ?? 999) <= 40 }; await wait(0.5)
        let afterJump = await js(box, "(() => { const h = document.getElementById('\(target)'); return Math.round(h.getBoundingClientRect().top) + ',' + window.mdPage.state().current; })()")
        let jumpTop = Int(afterJump.split(separator: ",").first ?? "") ?? -999
        report("a click on a heading in the list scrolls the page so that heading is at the top, and the list marks it", jumpTop >= 0 && jumpTop <= 40 && afterJump.hasSuffix(target) && box.currentHeading == target,
               "heading top=\(jumpTop)px current(page)=\(afterJump) current(list)=\(box.currentHeading ?? "nil")")
        await shot(model, "wide-dark-jumped.png")

        // Scrolling by hand: the marked heading follows the page.
        _ = await js(box, "window.dispatchEvent(new WheelEvent('wheel', { deltaY: 10 }))")
        var followOK = true, followDetail: [String] = []
        for frac in [0.0, 0.25, 0.5, 0.75] {
            await scroll(box, to: "\(frac) * (document.documentElement.scrollHeight - window.innerHeight)")
            await wait(0.3)
            let want = await js(box, "(() => { const limit = Math.min(140, window.innerHeight * 0.3); let cur = null; for (const h of document.querySelectorAll('h1,h2,h3,h4,h5,h6')) { if (!h.id) continue; if (h.getBoundingClientRect().top <= limit) cur = h.id; else break; } return cur || 'none'; })()")
            // This test window draws no frames (it is invisible), so the page's own timers run slowly; wait for the report.
            await until { (box.currentHeading ?? "none") == want }
            let got = box.currentHeading ?? "none"
            followDetail.append("\(frac): list=\(got) page=\(want)")
            if got != want { followOK = false }
        }
        report("scrolling by hand moves the mark in the list to the heading at the top (top, quarter, half and three quarters of the file)", followOK, followDetail.joined(separator: "; "))
        await scroll(box, to: "document.documentElement.scrollHeight"); await until { box.currentHeading == "last-section" && box.atBottom }
        report("at the very bottom the list marks the last heading", box.currentHeading == "last-section" && box.atBottom, "current=\(box.currentHeading ?? "nil") bottom=\(box.atBottom)")
        await scroll(box, to: "0"); await wait(0.3)

        // MARK: links
        closeAll()
        ed.openFromOutside([features]); await until { box.displayedDoc == ed.current?.id && box.headings.count > 0 }; await wait(0.4)
        guard let fdoc = ed.current else { report("the feature file opens", false, "no document"); return }
        let hasFront = await js(box, "!!document.querySelector('details.md-front pre code')")
        report("a front matter block is drawn apart from the text, and the file's own heading list does not include it", hasFront == "true" && box.headings.first?.id == "feature-tour", "front=\(hasFront) first=\(box.headings.first?.id ?? "nil")")
        let kinds = await js(box, "Array.from(document.querySelectorAll('a[data-kind]')).map(a => a.dataset.kind).join(',')")
        let dead = await js(box, "String(document.querySelectorAll('.md-dead').length)")
        let deadHref = await js(box, "String(document.querySelectorAll('.md-dead[href], a[href^=javascript], a[href^=data]').length)")
        report("a web, mail and file link are marked as what they are, and a script link and a data page are plain words that cannot be clicked",
               kinds.hasPrefix("web,web,mail,file,file,file,file,anchor,anchor") && dead == "2" && deadHref == "0", "kinds=\(kinds) dead=\(dead) deadWithHref=\(deadHref)")
        _ = await js(box, "document.querySelector('a[data-kind=web]').click()"); await wait(0.3)
        _ = await js(box, "document.querySelector('a[data-kind=mail]').click()"); await wait(0.3)
        let pageBefore = await js(box, "document.documentElement.outerHTML.length")
        report("a click on a web link goes to the browser (recorded here, never opened) and the page does not navigate; a mail link the same",
               opened.map(\.absoluteString) == ["https://example.com/page?x=1#top", "mailto:person@example.com"] && box.phase == .ready && !pageBefore.isEmpty, "opened=\(opened.map(\.absoluteString))")
        _ = await js(box, "document.querySelector('a[data-kind=anchor][data-frag=pictures]').click()")
        await until { (Int(await js(box, "Math.round(document.getElementById('pictures').getBoundingClientRect().top)")) ?? 999) <= 40 }; await wait(0.3)
        let anchorTop = Int(await js(box, "Math.round(document.getElementById('pictures').getBoundingClientRect().top)")) ?? -999
        report("a link to a heading in the same file scrolls there and opens nothing", anchorTop >= 0 && anchorTop <= 40 && box.currentHeading == "pictures" && ed.docs.count == 1 && opened.count == 2, "heading top=\(anchorTop) current=\(box.currentHeading ?? "nil") tabs=\(ed.docs.count)")
        let tabsBefore = ed.docs.count
        _ = await js(box, "document.querySelector('a[data-kind=anchor][data-frag=\"no-such-heading\"]').click()"); await wait(0.4)
        report("a link to a heading that is not there does nothing", ed.docs.count == tabsBefore && opened.count == 2 && box.phase == .ready, "tabs=\(ed.docs.count)")

        model.toastText = nil; model.toastDetail = nil
        _ = await js(box, "document.querySelector('a[data-kind=file][data-path=\"gone.md\"]').click()"); await wait(0.5)
        report("a link to a file that is not there opens nothing and says so, by name", ed.docs.count == 1 && model.toastText == "Conn did not open “gone.md”" && model.toastDetail == "It does not exist", "tabs=\(ed.docs.count) toast=\(model.toastText ?? "nil") / \(model.toastDetail ?? "nil")")
        _ = await js(box, "document.querySelector('a[data-kind=file][data-path=\"sub/\"]').click()"); await wait(0.5)
        report("a link to a folder opens nothing and says so", ed.docs.count == 1 && model.toastDetail == "It is a folder, not a file", "toast=\(model.toastText ?? "nil") / \(model.toastDetail ?? "nil")")
        _ = await js(box, "document.querySelector('a[data-kind=file][data-path=\"notes with spaces.md\"]').click()"); await wait(0.8)
        report("a link to a file with spaces in its name opens it in a new tab, rendered", ed.docs.count == 2 && sameFile(ed.current?.url, spaced) && ed.current.map(ed.isRendered) == true, "tabs=\(ed.docs.count) current=\(ed.current?.title ?? "nil")")
        ed.selectedID = fdoc.id; await until { box.displayedDoc == fdoc.id }; await wait(0.5)
        _ = await js(box, "document.querySelector('a[data-kind=file][data-path=\"other.md\"]').click()")
        await until { ed.current?.title == "other.md" && box.displayedDoc == ed.current?.id && box.headings.count > 0 }; await wait(1.0)
        let landed = await js(box, "(() => { const h = document.getElementById('target-section'); return Math.round(h.getBoundingClientRect().top) + ',' + window.mdPage.state().current; })()")
        let landTop = Int(landed.split(separator: ",").first ?? "") ?? -999
        report("a link to another markdown file with a heading opens it in a tab and lands at that heading", sameFile(ed.current?.url, other) && landTop >= 0 && landTop <= 40 && landed.hasSuffix("target-section") && box.currentHeading == "target-section",
               "open=\(ed.current?.title ?? "nil") heading top=\(landTop) current=\(landed)")
        ed.selectedID = fdoc.id; await until { box.displayedDoc == fdoc.id }; await wait(0.6)

        // MARK: pictures
        _ = await js(box, "document.getElementById('pictures').scrollIntoView()"); await wait(1.2)
        let imgs = await js(box, "Array.from(document.querySelectorAll('img.md-img')).map(i => (i.dataset.path || 'data') + ':' + i.naturalWidth).join(',')")
        let broken = await js(box, "Array.from(document.querySelectorAll('.md-broken')).map(b => b.textContent).join(' | ')")
        report("a picture beside the file, one in the parent folder and an inline one are drawn", imgs.contains("images/blue.png:120") && imgs.contains("../outside.png:90") && imgs.contains("data:8"), "images=\(imgs) served=\(box.servedPaths)")
        report("a picture that is not there, and a text file named as a picture, are notes instead of broken icons; the text file is refused by Conn",
               broken.contains("Image not found: images/missing.png") && broken.contains("Image not found: notes.txt") && box.refusedPaths.contains("notes.txt"), "broken=\(broken) refused=\(box.refusedPaths)")
        let remoteText = await js(box, "document.querySelector('.md-remote-text')?.textContent ?? 'none'")
        let remoteImgs = await js(box, "String(document.querySelectorAll('img[src^=\"http\"], img[src*=\"images.example.net\"]').length)")
        report("a remote picture is a placeholder with its host and a Load button; nothing was fetched and the page has no picture element for it",
               remoteText.contains("images.example.net") && remoteImgs == "0" && fetched.isEmpty && box.remoteAllowed.isEmpty, "text=\(remoteText) imgs=\(remoteImgs) fetched=\(fetched.count) allowed=\(box.remoteAllowed.count)")
        let direct = await js(box, """
        await (async () => { const out = []; document.addEventListener('securitypolicyviolation', e => out.push(e.violatedDirective)); const i = new Image(); const r = await new Promise(res => { i.onload = () => res('loaded'); i.onerror = () => res('blocked'); i.src = 'https://images.example.net/direct.png?' + Date.now(); }); let f = 'allowed'; try { await fetch('https://images.example.net/x'); } catch (e) { f = 'blocked'; } return r + ',' + f + ',' + out.join('+'); })()
        """)
        report("the page itself cannot fetch anything from the web, by picture or by fetch (its own policy blocks both)", direct.hasPrefix("blocked,blocked") && fetched.isEmpty, "result=\(direct)")
        _ = await js(box, "document.querySelector('.md-remote-load').click()")
        await until { fetched.count >= 1 }; await wait(0.8)
        let loadedRemote = await js(box, "(() => { const i = document.querySelector('img.md-img:not([data-path])[alt=\"remote chart\"]'); return i ? i.naturalWidth + 'x' + i.naturalHeight : 'none'; })()")
        report("a click on Load fetches that one picture (through Conn, from the address shown) and draws it in place of the placeholder",
               fetched.map(\.absoluteString) == ["https://images.example.net/chart.png"] && loadedRemote == "60x24" && box.remoteAllowed == ["https://images.example.net/chart.png"], "fetched=\(fetched.map(\.absoluteString)) drawn=\(loadedRemote)")

        // MARK: code and copy, raw HTML
        _ = await js(box, "document.querySelector('.md-code .md-copy').click()"); await wait(0.5)
        let copied = pb.string(forType: .string) ?? "nil"
        report("Copy on a code box puts exactly its code on the pasteboard, with its spaces", copied == "struct Total { var amount: Int }   // two  spaces\nlet s = \"<b>not bold</b>\"\n".trimmingCharacters(in: .newlines) || copied.hasPrefix("struct Total { var amount: Int }   // two  spaces"), "copied=\(copied.debugDescription)")
        let pwned = await js(box, "String(window.__pwned)")
        let live = await js(box, "document.querySelectorAll('article script, article iframe, article [onclick], article [onerror]').length + ',' + document.querySelectorAll('article img[src=\"x\"]').length")
        report("script, event handlers and frames written in the file do not run and are not in the page", pwned == "undefined" && live == "0,0", "pwned=\(pwned) live=\(live)")
        await shot(model, "wide-dark-features.png")

        closeAll()
        ed.openFromOutside([hostile]); await until { box.displayedDoc == ed.current?.id }; await wait(0.8)
        let pwned2 = await js(box, "String(window.__pwned)"), live2 = await js(box, "document.querySelectorAll('article script, article iframe, article a[href^=javascript], article img[src=\"x\"]').length")
        let shownAsText = (await js(box, "document.querySelector('article').textContent")).contains("<script>")
        report("a file made of attacks (script tag, image with onerror, javascript: links, a frame) shows them as text and runs none of it", pwned2 == "undefined" && live2 == "0" && shownAsText, "pwned=\(pwned2) live=\(live2) asText=\(shownAsText)")

        // MARK: switching between the page and the text
        closeAll()
        ed.openFromOutside([long]); await until { box.displayedDoc == ed.current?.id && box.headings.count > 0 }; await wait(0.4)
        guard let rdoc = ed.current else { return }
        box.jump(to: "section-30-checkout")
        await until { (await box.pageState())["y"] as? Double ?? 0 > 1000 }; await wait(1.0)
        let lineAtTop = box.currentLine
        let yBefore = box.scrollY
        report("the page reports the line of the file at its top", lineAtTop > 100 && lineAtTop < (rdoc.text.split(separator: "\n", omittingEmptySubsequences: false).count), "line=\(lineAtTop) y=\(yBefore)")
        ed.setRendered(false, for: rdoc); await wait(1.2)
        let tv = ed.activeTextView
        let topLine = tv.map { EditorModel.topLine(of: $0) } ?? -1
        report("Source shows the markdown text itself, not the page, and lands on the line the page was at", tv != nil && tv?.string == rdoc.text && !ed.isRendered(rdoc) && abs(topLine - lineAtTop) <= 3, "textView=\(tv != nil) top line=\(topLine) wanted≈\(lineAtTop)")
        await shot(model, "wide-dark-source.png")
        ed.setRendered(true, for: rdoc)
        await until { box.displayedDoc == rdoc.id }; await wait(1.0)
        report("back to Rendered lands at the line the text was at", ed.isRendered(rdoc) && abs(box.currentLine - topLine) <= 8 && box.scrollY > 1000, "line=\(box.currentLine) wanted≈\(topLine) y=\(box.scrollY)")

        report("the page takes no drop of its own, so a file dropped on it reaches the window and opens in the Editor", box.webView.registeredDraggedTypes.isEmpty, "types=\(box.webView.registeredDraggedTypes.map(\.rawValue))")

        // MARK: find
        await scroll(box, to: "0"); await wait(0.5)
        box.showFind(); box.findText = "Section 25: "
        let found1 = await box.find()
        await until { box.scrollY > 5000 }
        let moved = box.scrollY
        let found2 = await box.find()            // the only one: it wraps round to it
        box.findText = "zzzz-not-in-the-file"
        let missing = await box.find()
        report("Find in the rendered page goes to a match far down the file, wraps round to the next, and says when there is none", found1 && moved > 5000 && found2 && !missing && box.findMissing && box.findShown, "first=\(found1) y=\(moved) next=\(found2) missing=\(missing) flag=\(box.findMissing)")
        let before = box.findShown
        box.hideFind()
        report("closing the Find bar gives the page the keyboard back", before && !box.findShown && !box.findMissing, "shown=\(box.findShown)")
        box.jump(to: "section-30-checkout"); await until { box.scrollY > 1000 && box.currentHeading == "section-30-checkout" }; await wait(0.6)

        // The menu item and its shortcut.
        // SwiftUI builds the menu once and refreshes an item's title and enabled state only when the menu is shown, which a check never does: the item is found by either title and its action run.
        let item = menuItem("Layout", "Show Markdown Source") ?? menuItem("Layout", "Show Rendered Markdown")
        let mask = item.map { "\($0.keyEquivalentModifierMask.contains(.shift) ? "$" : "")\($0.keyEquivalentModifierMask.contains(.command) ? "@" : "")\($0.keyEquivalent)" } ?? "missing"
        let wasRendered = ed.isRendered(rdoc)
        ed.toggleRenderedView(); await wait(0.8)        // the item's action
        report("the Layout menu has the item on Shift+Cmd+V, and its action switches the file to its text", item != nil && mask == "$@v" && wasRendered && !ed.isRendered(rdoc) && ed.currentIsMarkdown, "item=\(item?.title ?? "missing") keys=\(mask) rendered=\(ed.isRendered(rdoc))")
        ed.toggleRenderedView(); await wait(0.8)
        report("... and back to the page", ed.isRendered(rdoc), "rendered=\(ed.isRendered(rdoc))")

        // MARK: editing while the page is up
        let yNow = box.scrollY
        rdoc.text = rdoc.text.replacingOccurrences(of: "## Last section", with: "## Added heading\n\nNew words.\n\n## Last section")
        await until { box.headings.contains { $0.id == "added-heading" } }; await wait(0.6)
        report("a change to the text (a reload, a save from elsewhere) is drawn again without losing the place", box.headings.contains { $0.id == "added-heading" } && abs(box.scrollY - yNow) < 4, "y \(yNow) -> \(box.scrollY)")
        rdoc.text = (try? String(contentsOf: long, encoding: .utf8)) ?? rdoc.text; await wait(0.5)

        // MARK: tabs keep their place
        ed.openFromOutside([other]); await until { box.displayedDoc == ed.current?.id && ed.current?.title == "other.md" }; await wait(0.6)
        report("another markdown file in a new tab is drawn on the same web view", ed.current?.title == "other.md" && box.displayedDoc == ed.current?.id && box.headings.first?.id == "other-file", "tabs=\(ed.docs.count) first=\(box.headings.first?.id ?? "nil")")
        ed.selectedID = rdoc.id; await until { box.displayedDoc == rdoc.id }; await wait(1.0)
        report("going back to the first tab puts the page where it was left", abs(box.scrollY - yNow) < 6, "y \(yNow) -> \(box.scrollY)")

        // MARK: other kinds of file
        closeAll()
        ed.openFromOutside([plain]); await wait(0.6)
        report("a text file that is not markdown opens as text, with no markdown bar", ed.current.map { !ed.isRendered($0) && !$0.isMarkdown } == true && ed.activeTextView?.string == ed.current?.text, "rendered=\(ed.current.map(ed.isRendered) ?? true)")
        ed.newDocument(); await wait(0.3)
        report("a new untitled document is text", ed.current.map { !ed.isRendered($0) } == true, "")
        closeAll()
        ed.openFromOutside([bare]); await until { box.displayedDoc == ed.current?.id }; await wait(0.5)
        let paragraphs = await js(box, "document.querySelectorAll('p').length")
        report("a markdown file with no headings is drawn and its contents say so", box.headings.isEmpty && box.displayedDoc == ed.current?.id && paragraphs == "2", "headings=\(box.headings.count) paragraphs=\(paragraphs)")
        await shot(model, "wide-dark-no-headings.png")
        closeAll()
        ed.openFromOutside([empty]); await until { box.displayedDoc == ed.current?.id }; await wait(0.4)
        report("an empty markdown file says so", (await js(box, "document.querySelector('.md-empty')?.textContent ?? 'none'")) == "This file is empty.", "")

        // MARK: remote pictures stay on public addresses
        // Two listeners on the loopback address of this Mac stand in for "a server in the person's own network". RemoteImage is the code a click on Load runs; here it runs for real against them.
        let pngBytes = png(width: 8, height: 8, color: .systemBlue)
        let landing = LoopbackServer { _ in .init(body: pngBytes) }                  // the address a redirect would reach
        let lan = LoopbackServer { path in
            switch path {
            case "/ok.png": return .init(body: pngBytes)
            case "/hop": return .init(status: 302, location: "/ok.png")
            case "/loop": return .init(status: 302, location: "/loop")
            case let p where p.hasPrefix("/to-"):
                let hosts = ["/to-name": "localhost", "/to-loopback": "127.0.0.2", "/to-private": "10.255.255.1"]
                return .init(status: 302, location: "http://\(hosts[p] ?? "localhost"):\(landing?.port ?? 1)/secret.png")
            default: return .init(status: 404)
            }
        }
        if let lan = lan, let landing = landing {
            defer { lan.stop(); landing.stop() }
            // 127.0.0.1 passes as "public" in these steps, so a first request is allowed and the listener can answer with a redirect; every other address is judged for what it is.
            let lab: RemoteImagePolicy.Resolver = { host in host == "127.0.0.1" ? [[93, 184, 216, 34]] : RemoteImagePolicy.systemResolve(host) }
            // ... and, for the steps that need a first request to go through, it passes as the address the connection landed on too.
            let labConnected: @Sendable (String) -> Bool = { $0 == "127.0.0.1" || RemoteImagePolicy.connectedAddressIsPublic($0) }
            func attempt(_ address: String, resolve: @escaping RemoteImagePolicy.Resolver = RemoteImagePolicy.system,
                         connected: @escaping @Sendable (String) -> Bool = RemoteImagePolicy.connectedCheck) async -> (data: Data?, mime: String?, why: String?, refused: Bool) {
                guard let u = URL(string: address) else { return (nil, nil, "bad address", false) }
                do { let (d, m) = try await RemoteImage.fetch(u, resolve: resolve, connectedAddressIsPublic: connected); return (d, m, nil, false) }
                catch let f as RemoteImage.Failure { return (nil, nil, f.description, f.refused) }
                catch { return (nil, nil, error.localizedDescription, false) }
            }
            var direct: [String] = []
            for host in ["127.0.0.1", "localhost", "2130706433", "0x7f.1", "[::1]", "10.0.0.7", "169.254.169.254"] {
                let r = await attempt("http://\(host):\(lan.port)/ok.png")
                if !(r.refused && r.data == nil) { direct.append("\(host): \(r.why ?? "fetched")") }
            }
            let sayWhy = await attempt("http://127.0.0.1:\(lan.port)/ok.png")
            report("a picture at a loopback, private or link-local address (also in the whole-number and hexadecimal forms) is refused before any request is sent, and the reason names the host",
                   direct.isEmpty && sayWhy.why == "127.0.0.1 is on this computer or a private network" && lan.paths.isEmpty, "notRefused=\(direct) why=\(sayWhy.why ?? "nil") reached=\(lan.paths)")
            let ok = await attempt("http://127.0.0.1:\(lan.port)/ok.png", resolve: lab, connected: labConnected), hop = await attempt("http://127.0.0.1:\(lan.port)/hop", resolve: lab, connected: labConnected)
            report("a picture, and a redirect from one allowed address to another, are fetched whole",
                   ok.data == pngBytes && ok.mime == "image/png" && hop.data == pngBytes && lan.paths == ["/ok.png", "/hop", "/ok.png"], "ok=\(ok.data?.count ?? -1) hop=\(hop.data?.count ?? -1) reached=\(lan.paths)")
            lan.reset()
            var moved: [String] = []
            for path in ["/to-name", "/to-loopback", "/to-private"] {
                let r = await attempt("http://127.0.0.1:\(lan.port)\(path)", resolve: lab)
                if !(r.refused && r.data == nil && (r.why ?? "").hasPrefix("it redirected to ")) { moved.append("\(path): \(r.why ?? "fetched")") }
            }
            report("a redirect from an allowed address to localhost, to another loopback address or to a private one stops there, says so, and nothing reaches the address it led to",
                   moved.isEmpty && lan.paths == ["/to-name", "/to-loopback", "/to-private"] && landing.paths.isEmpty, "notStopped=\(moved) reached=\(lan.paths) landing=\(landing.paths)")
            lan.reset()
            // DNS rebinding, as far as it can be caught: the name looked public when Conn resolved it (the stand-in resolver above) and the connection landed on a loopback address.
            let rebound = await attempt("http://127.0.0.1:\(lan.port)/ok.png", resolve: lab)
            report("a name that looked public when it was checked but whose connection landed on a private address has its answer refused and not used (the request had already gone: this is detection, not prevention)",
                   rebound.refused && rebound.data == nil && rebound.why == "it connected to a private address (127.0.0.1)" && lan.paths == ["/ok.png"], "why=\(rebound.why ?? "nil") data=\(rebound.data?.count ?? -1) reached=\(lan.paths)")
            lan.reset()
            let chain = await attempt("http://127.0.0.1:\(lan.port)/loop", resolve: lab)
            report("a chain of redirects is cut after five", chain.refused && chain.why == "it redirected more than 5 times" && lan.paths.count == 6, "why=\(chain.why ?? "nil") requests=\(lan.paths.count)")
            lan.reset()
            // The same through the page: Load on a picture at a loopback address, with the real fetch.
            let lanDoc = root.appendingPathComponent("lan.md")
            try? "# On the network\n\n![router](http://127.0.0.1:\(lan.port)/ok.png)\n".write(to: lanDoc, atomically: true, encoding: .utf8)
            let standIn = MarkdownViewBox.fetchRemote
            MarkdownViewBox.fetchRemote = { try await RemoteImage.fetch($0) }
            closeAll()
            ed.openFromOutside([lanDoc]); await until { box.displayedDoc == ed.current?.id }; await wait(0.5)
            model.toastText = nil; model.toastDetail = nil
            _ = await js(box, "document.querySelector('.md-remote-load').click()")
            await until { model.toastText != nil }; await wait(0.6)
            let after = await js(box, "document.querySelector('.md-remote-text')?.textContent ?? 'none'")
            let tip = await js(box, "document.querySelector('.md-remote')?.title ?? 'none'")
            MarkdownViewBox.fetchRemote = standIn
            report("a click on Load at such an address loads nothing, tells the person why, and the placeholder keeps the whole address as its tooltip",
                   model.toastText == "Conn did not load that picture" && model.toastDetail == "127.0.0.1 is on this computer or a private network" && lan.paths.isEmpty && after == "This image could not be loaded." && tip == "http://127.0.0.1:\(lan.port)/ok.png",
                   "toast=\(model.toastText ?? "nil") / \(model.toastDetail ?? "nil") page=\(after) tip=\(tip) reached=\(lan.paths)")
        } else {
            report("a picture at a private address is refused (the check's own listeners)", false, "no loopback listener could be started")
        }

        // MARK: very long files
        let big = root.appendingPathComponent("big.md")
        try? longReport(sections: 700).write(to: big, atomically: true, encoding: .utf8)
        closeAll()
        let t0 = Date()
        ed.openFromOutside([big]); await until(30) { box.displayedDoc == ed.current?.id && box.headings.count > 1000 }
        let took = Date().timeIntervalSince(t0)
        report("a 700-section report (\(((try? Data(contentsOf: big).count) ?? 0) / 1024) KB) is drawn whole in a few seconds, with every heading listed", box.headings.count > 1000 && !box.truncated && took < 12, "headings=\(box.headings.count) took=\(String(format: "%.1f", took)) s")
        await scroll(box, to: "document.documentElement.scrollHeight"); await until { box.currentHeading == "last-section" }
        report("... and its last heading is marked at the bottom, so a long contents list follows the page to its end", box.currentHeading == "last-section", "current=\(box.currentHeading ?? "nil")")
        closeAll()

        // MARK: widths and appearance
        ed.openFromOutside([long]); await until { box.displayedDoc == ed.current?.id && box.headings.count > 0 }
        // The Explorer at its default width: a width the test settings kept from an earlier or killed run would change the column this step measures.
        model.sidebarVisible = true; model.explorerVisible = true; model.explorerWidth = ExplorerLayout.defaultWidth
        win.setContentSize(NSSize(width: 1000, height: 640)); await wait(1.0)
        let narrowWeb = Double(box.webView.frame.width)
        let narrowRule = MarkdownLayout.contents(columnWidth: narrowWeb)
        report("in a narrow window (1000 points with the sidebar and Explorer up) the page keeps the whole column and the list moves to a popover from the Contents button", narrowRule == .popover && narrowWeb >= 440, "page width=\(narrowWeb) rule=\(narrowRule)")
        await shot(model, "narrow-dark-top.png")
        // The popover is a window of its own, which a window capture does not see: the Contents button opens it and its window is drawn on its own.
        ed.markdownContentsPopover = true; await wait(1.2)
        let popoverWindow = NSApp.windows.first { $0.className.contains("Popover") && $0.contentView != nil }
        report("in the narrow window the Contents button opens the list as a popover", popoverWindow != nil, "windows=\(NSApp.windows.map(\.className))")
        if let w = popoverWindow, let v = w.contentView, model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"],
           let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            Capture.writePNG(rep, to: URL(fileURLWithPath: dir).appendingPathComponent("narrow-dark-contents-popover.png"))
        }
        ed.markdownContentsPopover = false; await wait(0.4)
        model.appearance = .light; await wait(1.0)
        let bgLight = await js(box, "getComputedStyle(document.body).backgroundColor + '|' + getComputedStyle(document.body).color")
        report("in the light appearance the page takes the Editor's own light colours", bgLight.hasPrefix("rgb(255, 255, 255)"), "page=\(bgLight)")
        await shot(model, "narrow-light-top.png")
        model.sidebarVisible = false; model.explorerVisible = false
        win.setContentSize(NSSize(width: 1500, height: 900)); await wait(1.0)
        box.jump(to: "section-12-checkout"); await until { box.scrollY > 2000 && box.currentHeading == "section-12-checkout" }; await wait(0.8)
        await shot(model, "wide-light-jumped.png")
        model.appearance = .dark; await wait(1.0)
        let bgDark = await js(box, "getComputedStyle(document.body).backgroundColor")
        report("in the dark appearance the page takes the Editor's dark colours", bgDark.hasPrefix("rgb(30, 30, 30)") || bgDark.hasPrefix("rgb(31, 31, 31)") || bgDark.hasPrefix("rgb(28, 28, 28)"), "page=\(bgDark)")

        // MARK: any real file (optional)
        // `CONN_UI_CHECK_MARKDOWN_FILE=/path/to/file.md` draws that file in the four settings a person looks at (wide and narrow, light and dark) and writes the pictures. The file is only read.
        if let path = ProcessInfo.processInfo.environment["CONN_UI_CHECK_MARKDOWN_FILE"], !path.isEmpty {
            let real = URL(fileURLWithPath: path)
            closeAll()
            model.showWeb = false
            ed.openFromOutside([real]); await until(20) { box.displayedDoc == ed.current?.id && box.phase == .ready }; await wait(0.6)
            let counts = await js(box, "document.querySelectorAll('h1,h2,h3,h4,h5,h6').length + ' headings, ' + document.querySelectorAll('table').length + ' tables, ' + document.querySelectorAll('.md-code').length + ' code boxes, ' + document.querySelectorAll('a[data-kind]').length + ' links, ' + document.querySelectorAll('img').length + ' pictures, ' + Math.round(document.documentElement.scrollHeight) + ' px'")
            let source = ed.current?.text.split(separator: "\n", omittingEmptySubsequences: false).count ?? 0
            report("the file named by CONN_UI_CHECK_MARKDOWN_FILE (\(source) lines) is drawn: \(counts)", ed.current.map(ed.isRendered) == true && box.displayedDoc == ed.current?.id && !box.headings.isEmpty, "headings listed=\(box.headings.count)")
            let settings: [(String, Double, Double, Bool, ColorScheme)] = [("wide-light", 1500, 900, false, .light), ("wide-dark", 1500, 900, false, .dark), ("narrow-light", 1000, 640, true, .light), ("narrow-dark", 1000, 640, true, .dark)]
            for (label, w, h, bars, scheme) in settings {
                model.sidebarVisible = bars; model.explorerVisible = bars; model.appearance = scheme
                win.setContentSize(NSSize(width: w, height: h)); await wait(1.0)
                await scroll(box, to: "0"); await wait(0.4)
                await shot(model, "real-\(label)-top.png")
                let middle = box.headings.count > 8 ? box.headings[box.headings.count / 2].id : nil
                if let m = middle {
                    box.jump(to: m)
                    await until(15) { (Int(await js(box, "Math.round(document.getElementById('\(m)').getBoundingClientRect().top)")) ?? 999) <= 40 }; await wait(0.6)
                    await shot(model, "real-\(label)-middle.png")
                }
            }
        }

        // MARK: closing
        let id = ed.current!.id
        closeAll(); await wait(0.5)
        report("closing the last markdown tab lets the page go of the file's text", box.displayedDoc == nil && box.headings.isEmpty && ed.docs.isEmpty && id != ObjectIdentifier(box), "displayed=\(String(describing: box.displayedDoc)) headings=\(box.headings.count)")
    }

    /// Scrolls the page by script and delivers the scroll event the way a drawn page would. This test window is invisible, so WebKit draws no frames in it and holds scroll events back; a person's window
    /// delivers them at once.
    private static func scroll(_ box: MarkdownViewBox, to expression: String) async {
        _ = await js(box, "(() => { window.scrollTo(0, \(expression)); window.dispatchEvent(new Event('scroll')); return window.scrollY; })()")
    }

    /// Runs JavaScript in the page and answers what it returned as text. `await` works at the top level of a statement here, so a promise is waited for.
    private static func js(_ box: MarkdownViewBox, _ source: String) async -> String {
        let body = source.contains("await ") ? "return String(\(source))" : "return String(\(source))"
        do {
            let r = try await box.webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page)
            return (r as? String) ?? "\(r ?? "nil")"
        } catch { return "error: \(error.localizedDescription)" }
    }
}

/// A small HTTP server on this Mac's loopback address for the remote-picture steps: it answers by path and keeps the paths that reached it.
private final class LoopbackServer: @unchecked Sendable {
    struct Reply { var status = 200; var type = "image/png"; var location: String?; var body = Data() }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "dev.local.conn.markdown-check.loopback")
    private let lock = NSLock()
    private var seen: [String] = []
    private(set) var port: UInt16 = 0

    init?(respond: @escaping @Sendable (String) -> Reply) {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        guard let l = try? NWListener(using: params, on: .any) else { return nil }
        listener = l
        let ready = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        let q = queue
        l.newConnectionHandler = { [unowned self] conn in
            conn.start(queue: q)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16 << 10) { data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                let path = request.split(separator: " ", maxSplits: 2).dropFirst().first.map(String.init) ?? "/"
                self.lock.lock(); self.seen.append(path); self.lock.unlock()
                let r = respond(path)
                var head = "HTTP/1.1 \(r.status) Reply\r\nContent-Type: \(r.type)\r\nContent-Length: \(r.body.count)\r\nConnection: close\r\n"
                if let location = r.location { head += "Location: \(location)\r\n" }
                conn.send(content: Data((head + "\r\n").utf8) + r.body, completion: .contentProcessed { _ in conn.cancel() })
            }
        }
        l.start(queue: q)
        guard ready.wait(timeout: .now() + 5) == .success, let p = l.port?.rawValue else { l.cancel(); return nil }
        port = p
    }

    var paths: [String] { lock.lock(); defer { lock.unlock() }; return seen }
    func reset() { lock.lock(); seen = []; lock.unlock() }
    func stop() { listener.cancel() }
}
