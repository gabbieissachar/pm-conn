// `--ui-check` steps for Watch focus (README "Watch view", "Hiding a column"): a column's content is blurred by its control and shown by the same one; a hidden session whose turn
// ends leaves a cue that stays; showing it lands on the reply that turn ended with; hidden columns and the cue are kept across a Conn quit. Fixture only: the stand-in Herdr's
// agents (their states are moved with its `fake.set_state`) and the invented lite page, which marks its replies as the reader does (`data-msg="<turn id>:reply"`).
//
//   CONN_UI_CHECK_ONLY=watch-focus ./run.sh --fixture --ui-check            the steps in one launch (also part of the full --ui-check)
//   CONN_UI_CHECK_ONLY=watch-focus-write CONN_UI_CHECK_HANDOFF=FILE ./run.sh --fixture --ui-check
//   CONN_UI_CHECK_ONLY=watch-focus-read  CONN_UI_CHECK_HANDOFF=FILE ./run.sh --fixture --ui-check
//       two launches in a row (a real relaunch: the first leaves a hidden column with a cue and one hidden with none in the test settings, the second reads them back)
import SwiftUI
import WebKit
import ConnCore

@MainActor
enum WatchFocusCheck {
    static func tails(_ l: [String?]) -> [String] { l.map { $0.map { String($0.suffix(4)) } ?? "-" } }
    static func turn(_ sid: String, _ k: Int) -> String { "t-\(String(format: "%04d", WatchCheck.tail(sid)))-\(String(format: "%02d", k))" }

    private static func fake(_ model: AppModel, _ method: String, _ params: [String: Any]) -> Bool {
        guard let sock = UnixLineSocket(path: model.endpoint.socketPath) else { return false }
        defer { sock.close() }
        guard sock.writeLine(["id": "check", "method": method, "params": params]), let reply = sock.readJSON(timeout: 5) else { return false }
        return reply["error"] == nil
    }

    /// Puts the stand-in's agents back at the states they had when a check began, and waits until the snapshot says so. A check that moves agents' states must end with this, not only with a
    /// restore it does not wait for: the next check reads the states when it starts, takes whatever the snapshot still shows for the originals and puts that back, so one agent that was
    /// blocked for the last step stayed blocked for every check after it (the asks check then found a fourth agent that needs you).
    static func putBack(_ model: AppModel, _ states: [(String, AgentState)], wait: (Double) async -> Void) async {
        for (id, s) in states { _ = fake(model, "fake.set_state", ["pane_id": id, "state": s.rawValue]) }
        var t = 0.0
        while t < 6, !states.allSatisfy({ model.snapshot.agent($0.0)?.state == $0.1 }) { await wait(0.1); t += 0.1 }
    }

    static func shot(_ name: String) async {
        if let d = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] { await Capture.window(to: URL(fileURLWithPath: d).appendingPathComponent(name)) }
    }

    static func settle(_ model: AppModel, wait: (Double) async -> Void, timeout: Double = 20) async {
        var t = 0.0
        while t < timeout, !(model.watch.boxes.count >= model.watch.layout.openCount && model.watch.boxes.values.allSatisfy { $0.phase == .ready && $0.hideApplied }) { await wait(0.25); t += 0.25 }
        await wait(0.6)
    }

    /// What the page says about itself: whether it is blurred, whether it is inert and whether it takes clicks, and whether its message bar is left out of the hiding (the page is hidden and
    /// the bar is sharp, not inert and takes clicks; false for a page that is not hidden). A page with a message bar that is a child of body (`#dock`, the reader's own page and the fixture's) is hidden child by child, the bar excepted, so all of the other
    /// children are looked at; any other page is hidden as a whole, so its root is looked at.
    static func pageState(_ b: WebBox?) async -> (blurred: Bool, inert: Bool, clicks: Bool, bar: Bool) {
        guard let b = b else { return (false, false, true, false) }
        let r = await ReaderPinCheck.js(b, """
            (() => {
              const d = document, bar = d.getElementById('dock'), blurOf = (e) => getComputedStyle(e).filter.indexOf('blur') >= 0;
              if (bar && bar.parentNode === d.body) {
                const kids = [...d.body.children].filter((e) => e !== bar && !/^(SCRIPT|STYLE|LINK|META)$/.test(e.tagName));
                const hid = kids.length > 0 && kids.every(blurOf), sharp = !blurOf(bar) && !bar.inert && getComputedStyle(bar).pointerEvents !== 'none';
                return [hid, kids.length > 0 && kids.every((e) => e.inert), !kids.every((e) => getComputedStyle(e).pointerEvents === 'none'), hid && sharp].join(',');
              }
              const s = getComputedStyle(d.documentElement);
              return [blurOf(d.documentElement), !!(d.body && d.body.inert), s.pointerEvents !== 'none', false].join(',');
            })()
            """)
        let p = r.split(separator: ",").map(String.init)
        return p.count == 4 ? (p[0] == "true", p[1] == "true", p[2] == "true", p[3] == "true") : (false, false, true, false)
    }

    // MARK: one launch

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.endpoint.isStandIn else { print("ui-check: SKIP Watch focus (needs the stand-in Herdr: the checks move its agents' states)"); return }
        let saved = (count: model.watch.count, mode: model.mode, web: model.showWeb, tab: model.webTab)
        let agents = model.snapshot.prioritized.filter { $0.sessionID != nil }
        guard let a = agents.first(where: { $0.state == .working }), let b = agents.first(where: { $0.state == .idle && $0.id != a.id }), let c = agents.first(where: { $0.state == .idle && $0.id != a.id && $0.id != b.id }),
              let sa = a.sessionID, let sb = b.sessionID, let sc = c.sessionID else { report("Watch focus: a working agent and two idle ones with a conversation", false, "agents=\(agents.count)"); return }
        let first = (a: a.state, b: b.state, c: c.state)
        defer {
            for (id, s) in [(a.pane, first.a), (b.pane, first.b), (c.pane, first.c)] { _ = fake(model, "fake.set_state", ["pane_id": id, "state": s.rawValue]) }
            model.watchOn = false; model.watch.forgetEverything(); model.setWatchCount(saved.count); model.mode = saved.mode; model.showWeb = saved.web; model.webTab = saved.tab
        }
        func until(_ timeout: Double, _ done: () -> Bool) async { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 } }
        func set(_ id: String, _ s: AgentState) async { _ = fake(model, "fake.set_state", ["pane_id": id, "state": s.rawValue]); await until(6) { model.snapshot.agent(id)?.state == s } }
        func box(_ i: Int) -> WebBox? { model.watch.layout.slots[i].flatMap { model.watch.boxes[$0.id] } }
        func column(_ i: Int) -> WatchColumn? { model.watch.layout.slots[i] }
        func flashes(_ i: Int) -> Int { column(i).flatMap { model.watch.flashes[$0.id] } ?? 0 }
        func js(_ i: Int, _ s: String) async -> String { guard let b = box(i) else { return "-" }; return await ReaderPinCheck.js(b, s) }
        func outlined(_ i: Int) async -> String { await js(i, "((document.querySelector('.is-linked')||{dataset:{}}).dataset.msg||'').replace(/:reply$/,'')") }
        func below(_ i: Int, _ msg: String) async -> Int { Int(await js(i, "(() => { const n = document.querySelector('[data-msg=\"\(msg):reply\"]'); const h = document.querySelector('header'); return n ? String(Math.round(n.getBoundingClientRect().top - (h ? h.offsetHeight : 0))) : '-999'; })()")) ?? -999 }
        func atBottom(_ i: Int) async -> Bool { await js(i, "String(window.innerHeight + window.scrollY >= document.body.scrollHeight - 4)") == "true" }

        model.mode = .agent; model.showWeb = true; model.webTab = .reader
        model.watch.openAskTurnID = { _ in nil }
        model.watch.forgetEverything()
        model.setWatchCount(3); model.watchOn = true; await settle(model, wait: wait)
        model.watch.emptyColumns()
        for s in [sa, sb, sc] { model.watch.open(session: s) }
        await settle(model, wait: wait)
        guard model.watch.layout.sessions == [sa, sb, sc], (0...2).allSatisfy({ box($0) != nil }) else { report("Watch focus: three columns showing the three agents", false, "columns=\(tails(model.watch.layout.slots.map { $0?.session }))"); return }

        // 0. The newest reply is named the way the reader now names it (`data-turn` on every reply card, the reader's README "A reply card names its turn"), and a reader that has not
        // got it yet is still understood (`data-msg="<turn id>:reply"`). The script is run over three small documents of their own.
        func newest(_ html: String) async -> String {
            let quoted = html.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            return await js(0, "(function (document) { return \(WebBox.lastReplyScript); })(new DOMParser().parseFromString('\(quoted)', 'text/html'))")
        }
        let current = await newest("<main id=\"main\"><div class=\"input\">hi</div><div class=\"reply\" data-turn=\"t-1\" data-msg=\"t-1:reply\">a</div><div class=\"input\">more</div><div class=\"reply\" data-turn=\"t-2\">b</div><div class=\"input\">and</div></main>")
        let older = await newest("<main><div class=\"user\" data-msg=\"t-1:in\">hi</div><div class=\"reply\" data-msg=\"t-1:reply\">a</div><div class=\"reply\" data-msg=\"t-2x\">tools</div><div class=\"reply\" data-msg=\"t-2:reply\">b</div></main>")
        let none = await newest("<main><div class=\"input\" data-msg=\"t-1:in\">hi</div></main>")
        report("the newest reply is the last card with data-turn (an input has none, a card with no data-msg counts); a reader without data-turn is read by data-msg; no reply gives nothing",
               current == "t-2" && older == "t-2" && none.isEmpty, "current=\(current) older=\(older) none='\(none)'")

        // 1. The control hides a column's content and shows it again; the other columns are not touched.
        let before = await pageState(box(0))
        let hid = model.watch.toggleHidden(column: 0)
        await settle(model, wait: wait)
        let after = await pageState(box(0)), others = [await pageState(box(1)), await pageState(box(2))]
        report("the hide control blurs the column's page and the page takes no click or key; the other columns are untouched",
               hid == true && model.watch.isHidden(column(0)!) && !before.blurred && after.blurred && after.inert && !after.clicks && others.allSatisfy { !$0.blurred && $0.clicks } && !model.watch.isHidden(column(1)!),
               "returned=\(String(describing: hid)) before=\(before) after=\(after) others=\(others)")
        await shot("watch-focus-1-hidden.png")

        // 2. A session that was working when hidden: no cue while it works; its turn ends and the cue comes once it has stayed stopped.
        await wait(0.8)
        report("while the hidden session is still working there is no cue", model.watch.cue(column(0)!) == nil && model.watch.isHidden(column(0)!), "cue=\(String(describing: model.watch.cue(column(0)!)))")
        let flash0 = flashes(0)
        await set(a.pane, .idle)
        report("the turn has just ended: the cue waits for the session to stay stopped", model.watch.cue(column(0)!) == nil, "cue=\(String(describing: model.watch.cue(column(0)!)))")
        await until(8) { model.watch.cue(column(0)!) != nil }
        report("a few seconds later the column carries the cue \"finished\", highlighted once, and counts the one reply", model.watch.cue(column(0)!) == .finished && flashes(0) == flash0 + 1 && model.watch.cueTime(column(0)!) != nil && model.watch.pending(column(0)!) == 1,
               "cue=\(String(describing: model.watch.cue(column(0)!))) flash \(flash0) -> \(flashes(0)) pending=\(model.watch.pending(column(0)!))")
        await shot("watch-focus-2-cue.png")

        // 3. A pause between two tool calls is not a turn ending.
        _ = model.watch.toggleHidden(column: 1)
        await set(b.pane, .working); await wait(0.5); await set(b.pane, .idle); await wait(1.0); await set(b.pane, .working)
        await wait(WatchAttention.settle + 1.2)
        report("a session that stops for a moment and works again raises no cue and counts no reply", model.watch.isHidden(column(1)!) && model.watch.cue(column(1)!) == nil && model.watch.pending(column(1)!) == 0, "cue=\(String(describing: model.watch.cue(column(1)!))) pending=\(model.watch.pending(column(1)!))")
        await set(b.pane, .done)
        await until(8) { model.watch.cue(column(1)!) != nil }
        report("... and when it does stop for good the cue comes, with one reply", model.watch.cue(column(1)!) == .finished && model.watch.pending(column(1)!) == 1, "cue=\(String(describing: model.watch.cue(column(1)!))) pending=\(model.watch.pending(column(1)!))")

        // 4. A turn that ends on a question says the session needs the person.
        _ = model.watch.toggleHidden(column: 2)
        await set(c.pane, .working); await wait(0.4); await set(c.pane, .blocked)
        await until(8) { model.watch.cue(column(2)!) != nil }
        report("a turn that ends waiting on the person raises the cue \"needs you\", with one reply", model.watch.cue(column(2)!) == .needsYou && model.watch.pending(column(2)!) == 1, "cue=\(String(describing: model.watch.cue(column(2)!))) pending=\(model.watch.pending(column(2)!))")
        await shot("watch-focus-3-three-hidden.png")

        // 4b. Count the replies: column 0 is hidden with its cue (one reply); its session works again and stops again, and the strip says two. A turn that is only a pause adds none.
        let firstCueAt = model.watch.cueTime(column(0)!)
        await set(a.pane, .working); await wait(0.6); await set(a.pane, .idle); await wait(1.0); await set(a.pane, .working)
        await wait(WatchAttention.settle + 1.2)
        report("a pause in the next turn adds no reply to the count", model.watch.pending(column(0)!) == 1, "pending=\(model.watch.pending(column(0)!))")
        await set(a.pane, .idle)
        await until(8) { model.watch.cueTime(column(0)!) != firstCueAt }
        report("a second turn ended while hidden: the strip counts two replies and says so in words", model.watch.cue(column(0)!) == .finished && model.watch.pending(column(0)!) == 2 && WatchModel.pendingText(model.watch.pending(column(0)!)) == "2 replies" && WatchModel.pendingText(1) == "1 reply" && WatchModel.pendingText(100) == "99+ replies" && WatchModel.pendingText(99) == "99 replies",
               "cue=\(String(describing: model.watch.cue(column(0)!))) pending=\(model.watch.pending(column(0)!)) cueAt \(String(describing: firstCueAt)) -> \(String(describing: model.watch.cueTime(column(0)!)))")
        await shot("watch-focus-3b-second-turn.png")
        // The strip in a narrower column (four across): the count stays, the time and then the end of the title give way.
        model.setWatchCount(4); await settle(model, wait: wait)
        report("with four columns the three hidden ones still hold their cues and counts", (0...2).map { model.watch.pending(column($0)!) } == [2, 1, 1] && (0...2).allSatisfy { model.watch.isHidden(column($0)!) }, "pending=\((0...2).map { model.watch.pending(column($0)!) })")
        await shot("watch-focus-3c-four-columns.png")
        model.setWatchCount(3); await settle(model, wait: wait)

        // 5. What is kept: session ids and the cue, no text.
        let stored = AppModel.defaults.data(forKey: WatchModel.hiddenKey)
        let kept = WatchAttention.decode(stored)
        let text = stored.map { String(decoding: $0, as: UTF8.self) } ?? ""
        report("the hidden sessions and their cues are written to Conn's settings, and nothing from any conversation",
               kept.isHidden(sa) && kept.isHidden(sb) && kept.isHidden(sc) && kept.cue(for: sa) == .finished && kept.cue(for: sc) == .needsYou && !text.contains("Turn ") && !text.contains("Notes in")
                   && kept.pending(for: sa) == 2 && kept.pending(for: sb) == 1 && kept.pending(for: sc) == 1,
               "hidden=\(kept.holds.count) cues=\(kept.holds.values.compactMap(\.cue).map(\.rawValue)) pending=\([sa, sb, sc].map { kept.pending(for: $0) }) bytes=\(stored?.count ?? 0)")

        // 6. Leaving Watch and coming back: the same columns are hidden, their pages blurred before they are drawn, the cues still up.
        model.watchOn = false; await wait(0.8)
        model.watchOn = true; await settle(model, wait: wait)
        let back = await [pageState(box(0)), pageState(box(1)), pageState(box(2))]
        report("after leaving Watch and coming back the columns are still hidden (pages blurred) and the cues are still there",
               back.allSatisfy { $0.blurred && !$0.clicks } && model.watch.cue(column(0)!) == .finished && model.watch.cue(column(1)!) == .finished && model.watch.cue(column(2)!) == .needsYou && (0...2).allSatisfy { box($0)?.hideApplied == true }
                   && (0...2).map({ model.watch.pending(column($0)!) }) == [2, 1, 1],
               "pages=\(back) cues=\((0...2).map { model.watch.cue(column($0)!)?.rawValue ?? "-" }) pending=\((0...2).map { model.watch.pending(column($0)!) })")

        // 7. Showing a column with a cue lands it on the reply that turn ended with (just under the header, outlined), and the blur is lifted after it has moved.
        let scrollHidden = await js(0, "String(Math.round(scrollY))")
        let landings0 = box(0)?.landings ?? -1
        let shown = model.watch.toggleHidden(column: 0)
        report("showing the column hands the cue back: no cue, no count, no longer hidden", shown == false && !model.watch.isHidden(column(0)!) && model.watch.cue(column(0)!) == nil && model.watch.pending(column(0)!) == 0, "returned=\(String(describing: shown)) pending=\(model.watch.pending(column(0)!))")
        await until(8) { !(box(0)?.contentHidden ?? true) }
        await wait(0.6)
        let want = turn(sa, 12)
        // The page outlines the reply a moment after it lands, which took more than 0.6 s once on a busy machine (a full run, 22 of 23 steps passed): wait for the outline, not for a fixed time.
        var landed = await outlined(0)
        for _ in 0..<30 where landed != want { await wait(0.2); landed = await outlined(0) }
        let off = await below(0, want), bottom = await atBottom(0)
        let now = await pageState(box(0))
        report("... the page lands on that turn's reply, outlined, and the blur is gone and the page takes clicks again",
               box(0)?.landings == landings0 + 1 && box(0)?.lastLanded == want && landed == want && (abs(off - 8) <= 24 || bottom) && !now.blurred && !now.inert && now.clicks,
               "landings \(landings0) -> \(box(0)?.landings ?? -1) landed=\(box(0)?.lastLanded ?? "-") outlined=\(landed) below header=\(off) atBottom=\(bottom) page=\(now) scrollY \(scrollHidden)")
        await shot("watch-focus-4-landed.png")

        // 8. Hiding and showing with no turn ended in between moves nothing.
        let scroll1 = await js(0, "String(Math.round(scrollY))")
        _ = model.watch.toggleHidden(column: 0); await settle(model, wait: wait)
        _ = model.watch.toggleHidden(column: 0); await wait(0.8)
        let scroll2 = await js(0, "String(Math.round(scrollY))")
        report("hiding a column and showing it with no turn ended in between does not move the page or land on anything", box(0)?.landings == landings0 + 1 && scroll1 == scroll2 && !model.watch.isHidden(column(0)!), "scrollY \(scroll1) -> \(scroll2) landings=\(box(0)?.landings ?? -1)")

        // 8b. The count starts again when the column is hidden again: one turn since then is one reply, not the two from before.
        await set(a.pane, .working)
        _ = model.watch.toggleHidden(column: 0)
        await wait(0.6)
        report("hidden again, the column starts with no reply counted", model.watch.isHidden(column(0)!) && model.watch.pending(column(0)!) == 0 && model.watch.cue(column(0)!) == nil, "pending=\(model.watch.pending(column(0)!))")
        await set(a.pane, .idle)
        await until(8) { model.watch.cue(column(0)!) != nil }
        report("... and a turn that ends then is one reply", model.watch.cue(column(0)!) == .finished && model.watch.pending(column(0)!) == 1, "pending=\(model.watch.pending(column(0)!))")
        _ = model.watch.toggleHidden(column: 0); await settle(model, wait: wait)
        report("... shown again, it is back to none", !model.watch.isHidden(column(0)!) && model.watch.pending(column(0)!) == 0, "pending=\(model.watch.pending(column(0)!))")

        // 9. A column that is closed or replaced is no longer hidden.
        model.watch.close(column: 2)
        report("closing a hidden column forgets it", !model.watch.attention.isHidden(sc) && !WatchAttention.decode(AppModel.defaults.data(forKey: WatchModel.hiddenKey)).isHidden(sc), "stillHidden=\(model.watch.attention.isHidden(sc))")
        let other = agents.first { $0.sessionID != nil && ![sa, sb, sc].contains($0.sessionID!) }!.sessionID!
        model.watch.open(session: other)
        let replaced = model.watch.layout.index(of: other)
        let freshState = await pageState(replaced.flatMap { box($0) })
        report("a session that opens in a column is not hidden because an earlier one there was", replaced != nil && !model.watch.isHidden(column(replaced!)!) && !freshState.blurred, "column=\(replaced.map(String.init) ?? "-") page=\(freshState)")
        await putBack(model, [(a.pane, first.a), (b.pane, first.b), (c.pane, first.c)], wait: wait)
    }

    // MARK: a relaunch

    struct Handoff: Codable { var withCue: String; var quiet: String; var other: String }
    static func handoffURL() -> URL? { ProcessInfo.processInfo.environment["CONN_UI_CHECK_HANDOFF"].map { URL(fileURLWithPath: $0) } }

    /// Launch one: two columns hidden, one with a cue (its turn ended while hidden) and one with none, a third column in plain view; then quit with all of it in the settings.
    static func writeLaunch(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.endpoint.isStandIn, let url = handoffURL() else { report("Watch focus (launch 1): a stand-in Herdr and a hand-off file", false, "missing"); return }
        let agents = model.snapshot.prioritized.filter { $0.sessionID != nil }
        guard let a = agents.first(where: { $0.state == .working }), let b = agents.first(where: { $0.state == .idle && $0.id != a.id }), let c = agents.first(where: { $0.state == .idle && $0.id != a.id && $0.id != b.id }),
              let sa = a.sessionID, let sb = b.sessionID, let sc = c.sessionID else { report("Watch focus (launch 1): agents", false, ""); return }
        model.mode = .agent; model.showWeb = true; model.webTab = .reader
        model.watch.openAskTurnID = { _ in nil }
        model.watch.forgetEverything()
        model.setWatchCount(3); model.watchOn = true; await settle(model, wait: wait)
        model.watch.emptyColumns()
        for s in [sa, sb, sc] { model.watch.open(session: s) }
        await settle(model, wait: wait)
        _ = model.watch.toggleHidden(column: 0); _ = model.watch.toggleHidden(column: 1)
        _ = fake(model, "fake.set_state", ["pane_id": a.pane, "state": "idle"])
        var t = 0.0
        while t < 9, model.watch.cue(model.watch.layout.slots[0]!) == nil { await wait(0.1); t += 0.1 }
        let wrote = (try? JSONEncoder().encode(Handoff(withCue: sa, quiet: sb, other: sc))).flatMap { try? $0.write(to: url) } != nil
        report("launch 1 left two hidden columns, the first with a cue and the second with none, and a third in plain view",
               wrote && model.watch.cue(model.watch.layout.slots[0]!) == .finished && model.watch.isHidden(model.watch.layout.slots[1]!) && model.watch.cue(model.watch.layout.slots[1]!) == nil && !model.watch.isHidden(model.watch.layout.slots[2]!),
               "wrote=\(wrote) cue=\(model.watch.cue(model.watch.layout.slots[0]!)?.rawValue ?? "-")")
        model.watchOn = false
        // Quit with everything in place: this launch's settings are the next launch's start.
    }

    /// Launch two: the settings hold what launch one left. Watch turned on shows the same columns hidden (their pages blurred before they are drawn) and the cue still on the first;
    /// showing that column lands on the last reply, and the one hidden with no cue stays hidden.
    static func readLaunch(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, let url = handoffURL(), let data = try? Data(contentsOf: url), let h = try? JSONDecoder().decode(Handoff.self, from: data) else { report("Watch focus (launch 2): a hand-off file from launch 1", false, "missing or unreadable"); return }
        model.mode = .agent; model.showWeb = true; model.webTab = .reader
        model.watch.openAskTurnID = { _ in nil }
        report("launch 2 starts with the two sessions hidden and the cue on the first (one reply counted), before Watch is turned on", model.watch.attention.pending(for: h.withCue) == 1 && model.watch.attention.isHidden(h.withCue) && model.watch.attention.isHidden(h.quiet) && !model.watch.attention.isHidden(h.other) && model.watch.attention.cue(for: h.withCue) == .finished,
               "hidden=\(model.watch.attention.holds.count)")
        model.watchOn = true; await settle(model, wait: wait)
        func box(_ i: Int) -> WebBox? { model.watch.layout.slots[i].flatMap { model.watch.boxes[$0.id] } }
        let pages = await [pageState(box(0)), pageState(box(1)), pageState(box(2))]
        report("Watch turned on shows the same columns hidden (pages blurred, no clicks) and the other one in plain view",
               model.watch.layout.sessions == [h.withCue, h.quiet, h.other] && pages[0].blurred && pages[1].blurred && !pages[2].blurred && !pages[0].clicks && pages[2].clicks,
               "columns=\(tails(model.watch.layout.slots.map { $0?.session })) pages=\(pages)")
        await shot("watch-focus-5-after-relaunch.png")
        _ = model.watch.toggleHidden(column: 0)
        var t = 0.0
        while t < 8, box(0)?.contentHidden ?? false { await wait(0.1); t += 0.1 }
        await wait(0.6)
        var landed = "-"
        if let b = box(0) { landed = await ReaderPinCheck.js(b, "((document.querySelector('.is-linked')||{dataset:{}}).dataset.msg||'').replace(/:reply$/,'')") }
        report("showing the first column after the relaunch lands on its last reply", box(0)?.lastLanded == turn(h.withCue, 12) && landed == turn(h.withCue, 12) && model.watch.attention.isHidden(h.quiet), "landed=\(box(0)?.lastLanded ?? "-") outlined=\(landed)")
    }
}
