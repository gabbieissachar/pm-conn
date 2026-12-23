// `--ui-check` steps for switching between the Herdr client view and Watch with the toolbar's one button (README "Both views stay alive").
//
// Why (the owner, 2026-11-17): every switch from the Herdr view to Watch loaded the Watch pages again. A switch must only show one view and hide the other: the Watch columns keep their pages (scroll, the words typed in a composer), the Reader column
// keeps its page, and the Herdr client keeps its terminal.
//
// The check makes the real flow: the stand-in Herdr client attached, the Reader column showing, a click on the real toolbar item (a mouse down and up delivered to the window
// inside this process, never to the system) to Watch with three columns, back to the Herdr client view, to Watch again, and back. Every web view is marked the way a person's work
// marks it (a value on the page's `window`, a scroll place, words in a text box) and read again after each switch: a page that loaded anew has none of them. It counts the page
// loads each web view finished (`WebBox.loads`), whether the box and the web content process are the same ones, whether the terminal was resized (every resize makes Herdr
// redraw its whole screen) and still shows the same rows, whether a page that is out of sight knows it (`document.hidden`, which is how the reader's pages stop their own polls),
// and times each switch from the click to the moment every page that should be on screen is. The numbers go out as `ui-check: info keepalive ...` lines.
//
//   CONN_UI_CHECK_ONLY=keepalive ./run.sh --fixture --ui-check
import SwiftUI
import WebKit
import ConnCore
import ConnTerminal

@MainActor
enum KeepAliveCheck {
    /// What a page says of itself (see `mark` and `probe`).
    struct Page: Equatable {
        var keep = "", scroll = 0, boxScroll = 0, draft = "", hidden = "", state = "", ticks = 0
        var text: String { "keep=\(keep.isEmpty ? "-" : keep) scroll=\(scroll) box=\(boxScroll) draft=\(draft.isEmpty ? "-" : "set") hidden=\(hidden) state=\(state) ticks=\(ticks)" }
    }

    /// Marks a page the way work marks it: a value on `window` (a load throws it away), a place scrolled to (the page's own, and a small scroller of the check's, because a page
    /// whose own scroll is a box of its own, like the stand-in Reader's, does not move with `scrollTo`), words in a text box, and a timer that counts (what a page that is out of
    /// sight still does). Returns the mark.
    static let markScript = """
    (function () {
      var d = document;
      if (!window.__keep) window.__keep = Math.random().toString(36).slice(2, 8);
      if (!d.getElementById('__pad')) { var pad = d.createElement('div'); pad.id = '__pad'; pad.style.cssText = 'height:4000px;width:1px'; d.body.appendChild(pad); }
      var t = d.getElementById('__draft');
      if (!t) { t = d.createElement('textarea'); t.id = '__draft'; t.style.cssText = 'position:fixed;left:0;bottom:0;width:60px;height:24px;opacity:0.02'; d.body.appendChild(t); }
      var b = d.getElementById('__box');
      if (!b) { b = d.createElement('div'); b.id = '__box'; b.style.cssText = 'position:fixed;right:0;bottom:30px;width:40px;height:40px;overflow:auto;opacity:0.02'; var inner = d.createElement('div'); inner.style.cssText = 'height:4000px;width:1px'; b.appendChild(inner); d.body.appendChild(b); }
      b.scrollTop = 300;
      t.value = 'draft ' + window.__keep;
      if (!window.__ticks) { window.__ticks = 0; setInterval(function () { window.__ticks++; }, 100); }
      window.scrollTo(0, 300);
      return window.__keep;
    })()
    """
    static let probeScript = """
    JSON.stringify((function () {
      var t = document.getElementById('__draft'), b = document.getElementById('__box');
      return { keep: window.__keep || '', scroll: Math.round(window.scrollY), boxScroll: b ? Math.round(b.scrollTop) : -1, draft: t ? t.value : '', hidden: String(document.hidden), state: document.visibilityState, ticks: window.__ticks || 0 };
    })())
    """

    static func page(_ box: WebBox) async -> Page {
        let text = await ReaderPinCheck.js(box, probeScript)
        guard let d = text.data(using: .utf8), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return Page() }
        return Page(keep: o["keep"] as? String ?? "", scroll: o["scroll"] as? Int ?? -1, boxScroll: o["boxScroll"] as? Int ?? -1, draft: o["draft"] as? String ?? "", hidden: o["hidden"] as? String ?? "", state: o["state"] as? String ?? "", ticks: o["ticks"] as? Int ?? 0)
    }

    /// What a page is after it was marked: the mark and the place the page itself settled at (0 for a page that does not scroll with the window).
    static func mark(_ box: WebBox, wait: (Double) async -> Void) async -> (keep: String, scroll: Int) {
        let keep = await ReaderPinCheck.js(box, markScript)
        await wait(0.15)
        return (keep, await page(box).scroll)
    }

    static func mb(_ bytes: UInt64) -> String { String(format: "%.0f MB", Double(bytes) / ProcessUsage.mebibyte) }

    /// Footprint of the web content processes of these boxes (each process once) and how many there are.
    static func footprint(_ boxes: [WebBox]) -> (bytes: UInt64, processes: Int) {
        var seen = Set<Int32>(); var total: UInt64 = 0
        for b in boxes { if let p = b.pid, !seen.contains(p), let u = ProcessUsage.read(p) { seen.insert(p); total += u.footprint } }
        return (total, seen.count)
    }

    static func cpuSeconds(_ boxes: [WebBox]) -> Double {
        var seen = Set<Int32>(); var ns: UInt64 = 0
        for b in boxes { if let p = b.pid, !seen.contains(p), let u = ProcessUsage.read(p) { seen.insert(p); ns += u.cpuNanos } }
        return Double(ns) / 1e9
    }

    /// A left mouse down and up at the middle of a toolbar item, delivered to the window inside this process. Returns right after the up, so a time can be taken from it.
    static func press(_ item: ToolbarCheck.Item, in win: NSWindow, wait: (Double) async -> Void) async -> Bool {
        let p = NSPoint(x: item.midX, y: item.midY)
        let t = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: t, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: p, modifierFlags: [], timestamp: t + 0.05, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
        else { return false }
        win.sendEvent(down)
        await wait(0.1)
        win.sendEvent(up)
        return true
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard let win = Capture.mainWindow(), win.toolbar != nil else { print("ui-check: SKIP keepalive (no toolbar in this launch)"); return }
        let saved = (size: win.contentView?.frame.size ?? NSSize(width: 1500, height: 900), mode: model.mode, watch: model.watchOn, agentView: model.agentViewEnabled, hide: model.hideHerdrSidebar,
                     count: model.watch.count, web: model.showWeb)
        defer {
            if model.fallback.running { model.fallback.stop() }
            win.setContentSize(saved.size); model.agentViewEnabled = saved.agentView; model.hideHerdrSidebar = saved.hide
            model.mode = saved.mode; model.watchOn = saved.watch; model.setWatchCount(saved.count); model.showWeb = saved.web
        }
        func until(_ seconds: Double, _ ok: () -> Bool) async -> Bool { var t = 0.0; while t < seconds, !ok() { await wait(0.02); t += 0.02 }; return ok() }
        func button() -> ToolbarCheck.Item? { ToolbarCheck.groups(ToolbarCheck.items(win), leftCount: 1)?.views.first }

        // The Herdr client view, the Reader column showing, the stand-in client attached, three Watch columns ready to open.
        model.agentViewEnabled = false
        model.watchOn = false
        model.mode = .herdr
        model.showWeb = true; model.webTab = .reader
        model.hideHerdrSidebar = false          // the client reads Herdr's own config; no file is written
        win.setContentSize(NSSize(width: 1500, height: 800)); await wait(1.0)
        model.attachHerdrClient()
        let attached = await until(8) { model.fallback.running }
        await wait(1.2)
        model.setWatchCount(3)
        let reader = model.web.box(.reader)
        let readerReady = await until(25) { reader.phase == .ready && reader.webView.window != nil }
        report("keepalive: the stand-in Herdr client is attached and the Reader column's page is loaded, before the first switch", attached && readerReady, "attached=\(attached) readerReady=\(readerReady) phase=\(reader.phase)")
        guard attached, readerReady, button() != nil else { return }
        // The app's own delayed pin of the Reader (it follows the selected agent) may still load the page: wait until the page has been still for a moment, so the page that is
        // marked is the page that stays.
        func still(_ b: WebBox) async -> Bool {
            var calm = 0.0, last = b.loads, t = 0.0
            while t < 30 {
                await wait(0.1); t += 0.1
                if b.loads != last || b.phase != .ready || b.webView.isLoading || (b.pid ?? 0) == 0 { last = b.loads; calm = 0 } else { calm += 0.1 }
                if calm >= 1.5 { return true }
            }
            return false
        }
        // The page was loaded when the app started: when the window is covered macOS may already have ended its web process (the page then loads again by itself when it is shown),
        // which would be no keep-alive question at all, so a page with no process is loaded afresh first, like the columns' pages are.
        let readerProcessAtStart = reader.pid ?? 0
        if readerProcessAtStart == 0 { reader.reload() }
        let readerStill = await still(reader)
        // A page reports itself hidden when macOS counts the window as covered (another app's window over it), so what "shown" looks like is read from the window's own state.
        func shownHidden() -> String { win.occlusionState.contains(.visible) ? "false" : "true" }
        print("ui-check: info keepalive window visible to macOS=\(win.occlusionState.contains(.visible)) reader had a web process at the start=\(readerProcessAtStart != 0) reader still=\(readerStill)")
        let readerMarked = await mark(reader, wait: wait)
        let readerMark = readerMarked.keep
        await wait(0.4)

        let term = model.fallback
        let termView = ObjectIdentifier(term.view)
        let shell = term.view.process.shellPid
        let rows0 = term.view.visibleRowsText(0..<8).map { $0.trimmingCharacters(in: .whitespaces) }
        let resizes0 = term.resizes
        let readerID = ObjectIdentifier(reader), readerPid = reader.pid, readerLoads0 = reader.loads
        print("ui-check: info keepalive client view: reader loads=\(readerLoads0) web=\(footprint([reader]).bytes > 0 ? mb(footprint([reader]).bytes) : "-") terminal shell=\(shell) resizes=\(resizes0) rows=\(rows0.filter { !$0.isEmpty }.count)")

        /// Every Watch box on screen: the model has one for each open column, each is ready and in the window.
        func watchShown() -> Bool {
            model.watchOn && model.watch.layout.openCount > 0 && model.watch.boxes.count == model.watch.layout.openCount
                && model.watch.boxes.values.allSatisfy { $0.phase == .ready && !$0.released && $0.webView.window != nil && !$0.webView.isLoading }
        }
        func clientShown() -> Bool {
            // The box the model holds now (a build that lets the Reader go makes another one: then the page loads anew and this waits for it).
            guard let r = model.web.readerBox else { return false }
            return !model.watchOn && r.phase == .ready && !r.released && r.webView.window != nil && !r.webView.isLoading && term.view.window != nil
        }

        struct Seen { var id: ObjectIdentifier; var pid: Int32?; var loads: Int; var mark: String; var scroll: Int }
        var columns: [Int: Seen] = [:]     // by column id: the box and what it was when the person last worked in it
        var times: [(String, Double)] = []

        // ---- visit 1 to Watch: the columns load for the first time
        var t0 = Date()
        guard let b1 = button(), await press(b1, in: win, wait: wait) else { report("keepalive: the toolbar's one button can be clicked", false, "no button"); return }
        let in1 = await until(30) { watchShown() }
        let enter1 = Date().timeIntervalSince(t0) - 0.1
        times.append(("client view -> Watch, columns made now", enter1))
        report("keepalive: a click on the one button shows Watch with three columns, each page loaded", in1 && model.watch.layout.openCount == 3, "watchOn=\(model.watchOn) open=\(model.watch.layout.openCount) boxes=\(model.watch.boxes.count) \(String(format: "%.2f", enter1)) s")
        guard in1 else { return }
        await wait(0.5)
        await WatchSetupsCheck.shot("keepalive-1-watch-first.png")
        for slot in model.watch.layout.slots.compactMap({ $0 }) {
            guard let box = model.watch.boxes[slot.id] else { continue }
            let marked = await mark(box, wait: wait)
            columns[slot.id] = Seen(id: ObjectIdentifier(box), pid: box.pid, loads: box.loads, mark: marked.keep, scroll: marked.scroll)
        }
        await wait(0.4)
        let watchBoxes1 = Array(model.watch.boxes.values)
        let fpWatch = footprint(watchBoxes1)
        let readerWhileWatch = await page(reader)
        report("keepalive: while Watch shows, the Reader column's page is still alive (the same web view, its mark kept) and knows it is out of sight",
               model.web.readerBox === reader && !reader.released && model.web.allBoxes.contains { $0 === reader } && readerWhileWatch.keep == readerMark && readerWhileWatch.hidden == "true",
               "released=\(reader.released) page: \(readerWhileWatch.text) want keep=\(readerMark)")
        print("ui-check: info keepalive Watch on: columns=\(columns.count) web content \(mb(fpWatch.bytes)) in \(fpWatch.processes) processes; the Reader box is \(model.web.allBoxes.contains { $0 === reader } ? "still there" : "gone") (\(reader.released ? "released" : "alive")), \(readerWhileWatch.text)")

        // ---- Watch -> the Herdr client view -> Watch, twice
        for round in 1...2 {
            // away
            t0 = Date()
            guard let b = button(), await press(b, in: win, wait: wait) else { return }
            let back = await until(30) { clientShown() }
            let leave = Date().timeIntervalSince(t0) - 0.1
            times.append(("Watch -> client view (round \(round))", leave))
            await wait(0.6)
            await WatchSetupsCheck.shot("keepalive-2-client-back-round-\(round).png")
            let readerNow = model.web.box(.reader)
            let readerPage = await page(readerNow)
            report("keepalive round \(round): back on the Herdr client view the Reader column's page is the one it was: same web view, same process, no page load, its mark, scroll place and words still there",
                   back && ObjectIdentifier(readerNow) == readerID && readerNow.pid == readerPid && readerNow.loads == readerLoads0 && readerPage.keep == readerMark && readerPage.scroll == readerMarked.scroll && readerPage.boxScroll == 300 && readerPage.draft == "draft \(readerMark)" && readerPage.hidden == shownHidden(),
                   "same=\(ObjectIdentifier(readerNow) == readerID) loads=\(readerLoads0)->\(readerNow.loads) pid=\(readerPid.map(String.init) ?? "-")->\(readerNow.pid.map(String.init) ?? "-") page: \(readerPage.text) want keep=\(readerMark) \(String(format: "%.2f", leave)) s")
            let rows = term.view.visibleRowsText(0..<8).map { $0.trimmingCharacters(in: .whitespaces) }
            report("keepalive round \(round): the Herdr client's terminal is the one it was: same view, still running, same process, not resized, the same rows on screen",
                   ObjectIdentifier(term.view) == termView && term.running && term.view.process.shellPid == shell && term.resizes == resizes0 && rows == rows0,
                   "running=\(term.running) shell=\(shell)->\(term.view.process.shellPid) resizes=\(resizes0)->\(term.resizes) rows same=\(rows == rows0) client in window=\(term.view.window != nil)")
            // The columns are out of sight: they are still there, and each knows it is hidden.
            let hiddenPages = await withTaskGroup(of: (Int, Page).self) { g -> [Int: Page] in
                for (id, box) in model.watch.boxes { g.addTask { @MainActor in (id, await page(box)) } }
                var out: [Int: Page] = [:]; for await (id, p) in g { out[id] = p }; return out
            }
            let alive = model.watch.boxes.count == columns.count && model.watch.boxes.values.allSatisfy { !$0.released }
            report("keepalive round \(round): while the Herdr client view shows, the three Watch columns are still alive (their web views are kept, with their marks), and each page knows it is out of sight",
                   alive && hiddenPages.count == columns.count && hiddenPages.allSatisfy { $0.value.hidden == "true" && !$0.value.keep.isEmpty },
                   "boxes=\(model.watch.boxes.count) released=\(model.watch.boxes.values.filter(\.released).count) pages=\(hiddenPages.values.map(\.text))")
            let fpAway = footprint(Array(model.watch.boxes.values) + [readerNow])
            let cpu0 = cpuSeconds(Array(model.watch.boxes.values)); let tick0 = hiddenPages.values.map(\.ticks).reduce(0, +)
            await wait(3)
            let cpu1 = cpuSeconds(Array(model.watch.boxes.values))
            var tick1 = 0; for box in model.watch.boxes.values { tick1 += await page(box).ticks }
            print("ui-check: info keepalive round \(round) client view: Watch columns kept: web content \(mb(fpAway.bytes)) in \(fpAway.processes) processes (Reader column included); hidden columns used \(String(format: "%.2f", cpu1 - cpu0)) s of CPU in 3 s; their 100 ms timers ran \(tick1 - tick0) times in 3 s (a visible page: about 30 each, so \(columns.count * 30) for \(columns.count) pages)")

            // back to Watch
            t0 = Date()
            guard let w = button(), await press(w, in: win, wait: wait) else { return }
            let in2 = await until(30) { watchShown() }
            let enter = Date().timeIntervalSince(t0) - 0.1
            times.append(("client view -> Watch (round \(round))", enter))
            await wait(0.6)
            await WatchSetupsCheck.shot("keepalive-3-watch-back-round-\(round).png")
            var same = true, noLoad = true, marks = true; var detail: [String] = []
            for slot in model.watch.layout.slots.compactMap({ $0 }) {
                guard let box = model.watch.boxes[slot.id], let was = columns[slot.id] else { same = false; detail.append("column \(slot.id): no box"); continue }
                let p = await page(box)
                let isSame = ObjectIdentifier(box) == was.id && box.pid == was.pid
                same = same && isSame; noLoad = noLoad && box.loads == was.loads
                let ok = p.keep == was.mark && p.scroll == was.scroll && p.boxScroll == 300 && p.draft == "draft \(was.mark)" && p.hidden == shownHidden()
                marks = marks && ok
                detail.append("c\(slot.id) same=\(isSame) loads=\(was.loads)->\(box.loads) \(p.text)\(ok ? "" : " WANT keep=\(was.mark)")")
            }
            report("keepalive round \(round): back on Watch every column's page is the one it was: same web view and process, no page load, its mark, scroll place and words still there, and it is visible again (as far as macOS counts the window visible)",
                   in2 && same && noLoad && marks, "\(String(format: "%.2f", enter)) s; " + detail.joined(separator: " | "))
        }

        // One more look at what it cost, and the times of every switch.
        for (what, seconds) in times { print("ui-check: info keepalive time \(what): \(String(format: "%.2f", seconds)) s from the click to every page on screen") }
        let fpAll = footprint(Array(model.watch.boxes.values) + [reader])
        print("ui-check: info keepalive footprint both alive: web content \(mb(fpAll.bytes)) in \(fpAll.processes) processes; Watch alone \(mb(fpWatch.bytes)); Reader alone \(mb(footprint([reader]).bytes)); app \(mb(ProcessUsage.read(getpid())?.footprint ?? 0))")
    }
}
