// `--ui-check` steps for slice C2 of the native reader: the header (README "The native reader", ROADMAP N133). Everything runs in this process on made-up
// conversations in a temporary folder (`FakeReaderData`, the navigation conversations); the star goes to a recording stand-in writer and no reader route, no pane
// and no network is ever reached; the keys are delivered to the text view as events; nothing takes focus.
//   CONN_UI_CHECK_ONLY=native-reader-header CONN_TEST_DEFAULTS=<id> ./run.sh --fixture --native-reader --ui-check     these steps alone
//   CONN_UI_CHECK_SHOT_DIR=<folder>                                                                                    pictures of the header, light and dark, wide and 300 pt
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderHeaderCheck {
    typealias FX = FakeReaderData

    /// The navigation folder with a `state` route that names one board, for the header's Tasks tabs.
    private actor BoardsStandIn: ReaderRouteSource {
        let folder: FolderReaderSource
        init(folder: URL) { self.folder = FolderReaderSource(folder: folder) }
        func index() async throws -> LiveIndex { try await folder.index() }
        func object(_ path: String) async throws -> Data { try await folder.object(path) }
        func stepOutputs(conversation id: String, machine: String?) async throws -> [String: String] { try await folder.stepOutputs(conversation: id, machine: machine) }
        func route(_ path: String) async throws -> Data {
            guard path == "/api/transcript-reader/state" else { throw ReaderSourceError.status(404) }
            return try JSONSerialization.data(withJSONObject: ["status": "ok", "board": ["page": "/setup/transcript-reader/board/", "boards": [FX.navigationSession: "board-1"]]] as [String: Any])
        }
    }

    /// The height the header takes in a column of `width` pt: the column's height less the text view's, in a window that is never shown.
    private static func headerHeight(_ folder: URL, width: CGFloat, chosen: Bool?, wait: NativeReaderCheck.Wait) async -> CGFloat {
        let m = ReaderModel(source: FolderReaderSource(folder: folder), cacheDir: nil)
        m.headerChoice = HeaderChoice(open: chosen)
        m.show(session: FX.navigationSession)
        _ = await NativeReaderCheck.until(wait, 15) { m.phase == .ready && m.whole }
        let win = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: width, height: 760), styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ReaderView(model: m))
        win.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: 760)
        for _ in 0..<3 { host.layoutSubtreeIfNeeded(); await wait(0.2) }   // the header learns its width in the first pass and lays out again
        let height = 760 - m.controller.container.frame.height
        m.release()
        return height
    }

    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    /// The reader as it is in a column of 300 pt (the least a Reader column is): a model of its own in a window that is never shown, so the Reader column's
    /// own text view stays where it is.
    private static func narrowShot(_ name: String, folder: URL, writer: ReaderWriter, dark: Bool, notice: Bool, wait: NativeReaderCheck.Wait, width: CGFloat = 300, open: Bool? = nil) async -> Bool {
        guard let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return true }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let m = ReaderModel(source: FolderReaderSource(folder: folder), cacheDir: nil)
        m.writer = writer
        m.headerChoice = HeaderChoice(open: open)
        m.follows = true
        m.setStarred([FX.navigationSession])
        m.show(session: FX.navigationSession)
        _ = await NativeReaderCheck.until(wait, 15) { m.phase == .ready && m.whole }
        let win = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: width, height: 420), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: ReaderView(model: m))
        win.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: 420)
        host.layoutSubtreeIfNeeded()
        for _ in 0..<3 { m.controller.scrollToTurn(uid: FX.uid(FX.navigationSession, 8)); m.controller.settle() }   // laying out the window moves a turn placed by estimates
        // The note of a jump that has nowhere to go, for the picture of it.
        if notice { m.controller.scrollToBottom(); m.controller.settle(); m.jump(.nextAsk) }
        await wait(0.5)
        host.layoutSubtreeIfNeeded(); m.controller.settle()
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name), webSnapshots: false, of: win)
        m.release()
        return true
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader header (made-up conversations only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let reader = model.nativeReader, c = reader.controller
        let saved = (on: model.nativeReaderOn, web: model.showWeb, tab: model.webTab, appearance: model.appearance, follows: model.readerFollows,
                     source: reader.source, writer: reader.writer, hidden: reader.isHidden, status: reader.statusText)
        let until = NativeReaderCheck.until

        model.nativeReaderOn = true
        if model.watchOn { model.watchOn = false }
        model.showWeb = true
        model.webTab = .reader
        model.appearance = .light   // the "light" pictures are light whatever the Mac's own setting is (the end puts it back)
        model.readerFollows = true
        guard let shapes = model.snapshot.agents.first(where: { $0.sessionID == FX.fixtureSessions[0] }),
              let two = model.snapshot.agents.first(where: { $0.sessionID == FX.fixtureSessions[1] }) else {
            report("native reader header: the fixture has the agents of its first two conversations", false, "no agent with those sessions"); return
        }

        // 1. Following the selected agent, with the launch's own conversations: an agent selection, a starred chip and the follow toggle drive the native column.
        model.select(shapes.id)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == FX.fixtureSessions[0] }
        report("native reader header: choosing an agent shows its conversation in the Reader column", reader.session == FX.fixtureSessions[0] && reader.title == "Shapes", "session=\(reader.session ?? "none") title=\(reader.title)")
        model.select(two.id)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == FX.fixtureSessions[1] }
        report("native reader header: choosing another agent follows it", reader.session == FX.fixtureSessions[1] && reader.turnCount == 200, "session=\(reader.session ?? "none") turns=\(reader.turnCount)")
        model.openStarred(FX.fixtureSessions[0])
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == FX.fixtureSessions[0] }
        report("native reader header: a starred chip shows its conversation", reader.session == FX.fixtureSessions[0], "session=\(reader.session ?? "none")")
        model.readerFollows = false
        model.select(two.id)
        await wait(1.2)
        report("native reader header: with the follow toggle off an agent selection leaves the column where it was", reader.session == FX.fixtureSessions[0], "session=\(reader.session ?? "none")")
        model.readerFollows = true
        model.select(shapes.id)
        model.select(two.id)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == FX.fixtureSessions[1] }
        report("native reader header: with it on again the column follows", reader.session == FX.fixtureSessions[1], "session=\(reader.session ?? "none")")

        // 1b. The app's own wiring of the picker: the starred group is Conn's chip order, and a conversation a Herdr agent runs says the agent's state.
        let sections = reader.pickerSections
        let starredIDs = sections.first { $0.part == .starred }?.rows.map(\.id) ?? []
        report("native reader header: the picker's starred group is the Reader column's chips, in their order", reader.starredConversations == model.stars.order && starredIDs == model.stars.order.filter { id in reader.conversations.contains { $0.id == id } },
               "starred=\(reader.starredConversations.count) group=\(starredIDs.count)")
        let rowText = sections.flatMap(\.rows).first { $0.id == FX.fixtureSessions[1] }?.text ?? ""
        report("native reader header: a conversation an agent runs says the agent's state first", rowText.hasPrefix("\(two.state.label) \u{00B7} Two hundred turns \u{00B7} 200 turns"), "row=\(rowText)")

        // 2. The navigation conversations in a folder of this check's own.
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-header-\(getpid())")
        let dir = base.appendingPathComponent("live")
        try? FX.write(FX.navigationPickerConversations(), to: dir)
        await wait(0.8)   // an agent selection a moment ago pins the reader again after 0.35 s: let that pass before this check's own folder is read
        reader.source = FolderReaderSource(folder: dir)
        let stub = FixtureReaderWriter()
        reader.writer = stub
        reader.setStarred([FX.navigationStarred])
        reader.statusText = { $0.id == FX.navigationLive ? "working" : nil }
        let session = FX.navigationSession
        func u(_ n: Int) -> String { FX.uid(session, n) }
        reader.show(session: session)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == session && reader.turnCount == FX.navigationTurns }
        c.settle(); await wait(0.5)
        func top(_ n: Int) -> Double { Double(c.turnTop(uid: u(n)) ?? .nan) }
        func at(_ n: Int) -> Bool { abs(top(n) - 8) < 6 }
        func atTop(_ n: Int) { c.scrollToTurn(uid: u(n)); c.settle() }

        // 3. The picker lists the index in the page's order: starred, then the panes that run, newest first, then closed panes; the twins carry their ids; a choice opens.
        let s = reader.pickerSections
        let order = s.map { "\($0.part):\($0.rows.map(\.id).map { String($0.suffix(2)) }.joined(separator: ","))" }
        report("native reader header: the picker lists starred, then live panes newest first, then closed panes (a pane that closed keeps its label and is closed)", s.map(\.part) == [.starred, .running, .closed] && s[0].rows.map(\.id) == [FX.navigationStarred]
               && s[1].rows.map(\.id) == [FX.navigationLive, FX.navigationTwin, FX.navigationSession] && s[2].rows.map(\.id) == [FX.navigationGone, FX.navigationClosed], "sections=\(order)")
        report("native reader header: a live pane's row says its state, turns and open asks; twins carry the start of their ids; the conversation on screen is checked",
               s[1].rows[0].text == "working \u{00B7} worker-alpha \u{00B7} 12 turns \u{00B7} 2 need you" && s[1].rows[1].text.hasPrefix("fm-navigation \u{00B7} 00000000 \u{00B7} 6 turns")
               && s[1].rows[2].checked && s[1].rows.filter(\.checked).count == 1, "rows=\(s[1].rows.map(\.text))")
        reader.choose(conversation: FX.navigationLive)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == FX.navigationLive }
        report("native reader header: a choice in the picker shows that conversation, by its id", reader.session == FX.navigationLive && reader.title == FX.navigationLiveLabel && reader.turnCount == 12, "session=\(reader.session ?? "none") title=\(reader.title)")
        reader.show(session: session)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == session && reader.turnCount == FX.navigationTurns }
        c.settle(); await wait(0.4)

        // 4. The count line: the page's words and numbers for the same turns.
        report("native reader header: the count line numbers the turns by who began them, the wake-ups and the asks that wait on you",
               reader.countLine == "40 turns \u{00B7} 10 from you \u{00B7} 10 from Firstmate \u{00B7} 5 from other sessions \u{00B7} 15 wake-ups folded \u{00B7} 3 need you", "line=\(reader.countLine)")
        atTop(8)
        await wait(0.4)
        await shot(model, "native-reader-header-light.png")

        // 5. The jumps, from three starting places. Turns 0, 4, 8 ... are yours; the asks are 9 and 21 (the folded one at 15 is skipped).
        atTop(0)
        reader.jump(.nextMine); c.settle()
        let n4 = at(4)
        reader.jump(.nextMine); c.settle()
        let n8 = at(8)
        reader.jump(.nextAsk); c.settle()
        let a9 = at(9)
        reader.jump(.nextAsk); c.settle()
        let a21 = at(21)
        report("native reader header: from the top, your next lands on 4 and 8 and the next ask on 9 and then 21, skipping the folded ask", n4 && n8 && a9 && a21 && reader.jumpNotice == nil,
               "tops: \(Int(top(4))), \(Int(top(8))), \(Int(top(9))), \(Int(top(21))) notice=\(reader.jumpNotice ?? "none")")
        reader.jump(.nextAsk)
        report("native reader header: the next ask after the last one says there is none, and stays put", reader.jumpNotice == "No later ask" && at(21), "notice=\(reader.jumpNotice ?? "none") top=\(Int(top(21)))")
        await shot(model, "native-reader-header-notice-light.png")
        atTop(20)
        reader.jump(.previousMine); c.settle()
        let p16 = at(16)
        reader.jump(.nextMine); c.settle()
        let m20 = at(20)
        reader.jump(.nextMine); c.settle()
        report("native reader header: from the middle, your previous lands on 16 (20 is where the window is) and your next on 20 and then 24", p16 && m20 && at(24), "tops: \(Int(top(16))), \(Int(top(20))), \(Int(top(24)))")
        // From the end: the last turn of yours (36) may be inside the window, below its top, so the first press goes toward it as far as the end allows, and the
        // second has nowhere to go.
        c.scrollToBottom(); c.settle(); await wait(0.3)
        reader.jump(.nextMine); c.settle()
        reader.jump(.nextMine)
        let endNotice = reader.jumpNotice
        reader.jump(.previousMine); c.settle()
        let landedAt = c.uids.firstIndex { abs(Double(c.turnTop(uid: $0) ?? 999) - 8) < 6 }
        report("native reader header: from the end, your next says there is none and your previous lands on a turn of yours",
               endNotice == "Nothing later from you" && landedAt.map { FX.navigationSource($0) } == "captain" && reader.jumpNotice == nil, "notice=\(endNotice ?? "none") landed=\(landedAt.map(String.init) ?? "nothing")")
        atTop(0)
        reader.jump(.previousMine)
        let beforeFirst = reader.jumpNotice
        await wait(reader.noticeSeconds + 0.5)
        report("native reader header: your previous from the first turn says there is none, and the note goes after about a second", beforeFirst == "Nothing earlier from you" && reader.jumpNotice == nil, "notice=\(beforeFirst ?? "none") later=\(reader.jumpNotice ?? "none")")
        // A hidden message is not landed on.
        reader.isHidden = { $0 == u(4) && $1 == "message" }
        atTop(0)
        reader.jump(.nextMine); c.settle()
        let skipped = at(8)
        reader.isHidden = saved.hidden
        report("native reader header: a hidden message of yours is skipped", skipped, "turn 8 top=\(Int(top(8)))")

        // 6. The keys j, k and n are the same jumps, delivered to the text view as events; a key with a modifier is not taken.
        func key(_ ch: String, _ flags: NSEvent.ModifierFlags = []) -> Bool {
            guard let tv = c.hostedTextView, let win = tv.window,
                  let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                                           characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: 0) else { return false }
            tv.keyDown(with: e)
            return true
        }
        atTop(0)
        let sent = key("j"); c.settle()
        let j4 = at(4)
        _ = key("n"); c.settle()
        let n9 = at(9)
        _ = key("k"); c.settle()
        let k8 = at(8)
        report("native reader header: j, k and n in the text view are your next, your previous and the next ask", sent && j4 && n9 && k8, "tops: \(Int(top(4))), \(Int(top(9))), \(Int(top(8)))")
        atTop(0)
        _ = key("j", [.command]); c.settle()
        report("native reader header: a key with a modifier is not a jump", abs(top(0) - 8) < 6 && reader.jumpNotice == nil, "turn 0 top=\(Int(top(0)))")

        // 6b. Slice Q5: q takes the next queued reply (nothing is queued here, so it says so), / opens the search of this conversation (part B; the page's key, and the Mac's
        // find bar stays out), and a reply that lands while the window is further up shows the "New reply" pill, which goes to the newest turn.
        atTop(0)
        _ = key("q"); c.settle()
        report("native reader header: q with an empty queue says so", reader.marks.queueHere.isEmpty && reader.marks.notice?.text == "The queue is empty",
               "queued=\(reader.marks.queueHere.count) notice=\(reader.marks.notice?.text ?? "none")")
        reader.marks.dismissNotice()
        _ = key("/")
        _ = await until(wait, 5) { reader.search.isOpen }
        let searching = reader.search.isOpen && reader.search.scope == .here
        let bar = c.hostedTextView?.enclosingScrollView?.isFindBarVisible == true
        report("native reader header: / in the text view opens the search of this conversation, not the Mac's find bar", searching && !bar, "open=\(reader.search.isOpen) scope=\(reader.search.scope) findBar=\(bar)")
        // The search folds the header while it is on: close it, so the checks that follow start from the header as it was.
        reader.search.close()
        if let tv = c.hostedTextView { TextFinderCommand.send(.hideFindInterface, to: tv) }
        await wait(0.3)
        atTop(5)
        var grown = FX.navigationExchanges()
        grown[grown.count - 1]["reply"] = "A reply that grew while the window was further up, with more words than it had before."
        grown[grown.count - 1]["reply_words"] = 999
        if let conv = try? LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": session, "exchanges": grown])) { await reader.apply(conv) }
        c.settle()
        let pill = reader.newReply
        await wait(0.3)
        await shot(model, "native-reader-new-reply-light.png")
        reader.showLatest(); c.settle()
        report("native reader header: a reply that lands while scrolled up shows the New reply pill, and pressing it goes to the newest turn", pill && !reader.newReply && (c.isAtBottom || at(FX.navigationTurns - 1)),
               "shown=\(pill) after=\(reader.newReply) atEnd=\(c.isAtBottom) lastTop=\(Int(top(FX.navigationTurns - 1)))")
        if let conv = try? LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": session, "exchanges": FX.navigationExchanges()])) { await reader.apply(conv) }
        c.scrollToBottom(); c.settle()

        // 7. The star: the right body to the stand-in, an unstar by the star's own id, off with the writes, a refusal said in the header.
        let before = (await stub.calls).count
        report("native reader header: the star is usable with a writer and the conversation is not starred yet", reader.canStar && !reader.isStarred, "reason=\(reader.starDisabledReason ?? "none") starred=\(reader.isStarred)")
        await reader.toggleStar()
        let calls = await stub.calls
        let body = calls.last?.json as? [String: String]
        report("native reader header: the star posts {op: star, conv: the conversation's id} to the stars route and the conversation is starred", calls.count == before + 1 && calls.last?.route == "stars" && body == ["op": "star", "conv": session] && reader.isStarred,
               "calls=\(calls.count - before) route=\(calls.last?.route ?? "none") body=\(body.map { "\($0)" } ?? "none") starred=\(reader.isStarred)")
        await wait(0.3)
        await shot(model, "native-reader-header-starred-light.png")
        await reader.toggleStar()
        let unBody = (await stub.calls).last?.json as? [String: String]
        report("native reader header: the star again posts the unstar and the conversation is not starred", unBody == ["op": "unstar", "conv": session] && !reader.isStarred, "body=\(unBody.map { "\($0)" } ?? "none") starred=\(reader.isStarred)")
        reader.writer = nil
        let off = (reason: reader.starDisabledReason, can: reader.canStar)
        await reader.toggleStar()
        let afterOff = (await stub.calls).count
        report("native reader header: with writes off the star is disabled with a reason and posts nothing", !off.can && off.reason?.hasPrefix("Writes are off") == true && afterOff == before + 2 && !reader.isStarred,
               "reason=\(off.reason ?? "none") calls=\(afterOff - before)")
        let refusing = FixtureReaderWriter { _, _ in throw ReaderWriteError.rejected(status: 409, code: "too_many", message: "Too many stars: unstar some first.") }
        reader.writer = refusing
        await reader.toggleStar()
        report("native reader header: a star the reader refuses is not kept and the reason shows in the header", !reader.isStarred && reader.jumpNotice == "Could not change the star: Too many stars: unstar some first.", "notice=\(reader.jumpNotice ?? "none")")
        await shot(model, "native-reader-header-star-refused-light.png")
        reader.writer = stub

        // 8. Pictures in both appearances, wide (the window) and 300 pt (a window of its own that is never shown). The refusal's note goes first.
        _ = await until(wait, 10) { reader.jumpNotice == nil }
        atTop(8); c.settle()
        reader.setStarred([session])
        model.appearance = .dark; await wait(0.6)
        atTop(8); c.settle(); await wait(0.4)
        await shot(model, "native-reader-header-dark.png")
        model.appearance = .light; await wait(0.4)
        let narrowLight = await narrowShot("native-reader-header-300-light.png", folder: dir, writer: stub, dark: false, notice: false, wait: wait)
        let narrowDark = await narrowShot("native-reader-header-300-dark.png", folder: dir, writer: stub, dark: true, notice: false, wait: wait)
        let narrowNote = await narrowShot("native-reader-header-300-notice-light.png", folder: dir, writer: stub, dark: false, notice: true, wait: wait)
        report("native reader header: the pictures at 300 pt were taken", narrowLight && narrowDark && narrowNote, "wrote to CONN_UI_CHECK_SHOT_DIR when set")

        // 9. A Watch column's model has no picker and no star, and keeps the count line and the jumps.
        if let make = model.watch.makeNativeModel {
            let column = make()
            let hadPicker = column.hasPicker
            let pane = NativeColumnPane(model: column, session: session, message: nil, hidden: false)
            column.source = FolderReaderSource(folder: dir)
            column.show(session: session)
            _ = await until(wait, 15) { column.phase == .ready && column.whole && column.turnCount == FX.navigationTurns }
            column.controller.scrollToTurn(uid: u(0)); column.controller.settle()
            column.jump(.nextMine); column.controller.settle()
            let landedHere = abs(Double(column.controller.turnTop(uid: u(4)) ?? 999) - 8) < 6
            report("native reader header: a Watch column's model has no picker and no star, and its count line and jumps work",
                   hadPicker && !column.hasPicker && !column.canStar && column.countLine.hasPrefix("40 turns \u{00B7} 10 from you") && landedHere,
                   "hadPicker=\(hadPicker) hasPicker=\(column.hasPicker) canStar=\(column.canStar) line=\(column.countLine) landed=\(landedHere)")
            pane.letGo()
        } else {
            report("native reader header: a Watch column's model has no picker and no star", false, "the app has no native column model")
        }

        // 10. The page's header (slice Q4): folded and open, the chevron's choice, the pills, the tabs.
        await headerSteps(model: model, base: base, dir: dir, stub: stub, report: report, wait: wait)

        // Back as it was.
        try? FileManager.default.removeItem(at: base)
        reader.source = saved.source
        reader.writer = saved.writer
        reader.statusText = saved.status
        reader.setStarred(model.stars.order)
        reader.isHidden = saved.hidden
        model.readerFollows = saved.follows
        model.nativeReaderOn = saved.on
        model.showWeb = saved.web
        model.webTab = saved.tab
        model.appearance = saved.appearance
        await wait(0.3)
    }

    private static func headerSteps(model: AppModel, base: URL, dir: URL, stub: FixtureReaderWriter, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        let reader = model.nativeReader
        let until = NativeReaderCheck.until
        let key = NativeReader.headerOpenKey
        let savedChoice = AppModel.defaults.object(forKey: key) as? Bool
        let savedCopy = reader.copyOnSelect.enabled, savedOpener = AppModel.systemOpener

        // Folded and open by width, and the chevron's choice over it.
        let narrow = await headerHeight(dir, width: 400, chosen: nil, wait: wait)
        let wide = await headerHeight(dir, width: 480, chosen: nil, wait: wait)
        let folded = await headerHeight(dir, width: 480, chosen: false, wait: wait)
        report("native reader header: it is folded to two lines at 440 pt or less, open above, and the chevron's choice wins",
               narrow > 44 && narrow <= 80 && wide > 110 && folded > 44 && folded <= 80, "height at 400=\(Int(narrow)) at 480=\(Int(wide)) at 480 folded=\(Int(folded))")
        reader.headerChoice.choose(false)
        let keptFolded = AppModel.defaults.object(forKey: key) as? Bool
        reader.headerChoice.choose(true)
        let keptOpen = AppModel.defaults.object(forKey: key) as? Bool
        let column = model.watch.makeNativeModel?()
        report("native reader header: the chevron's choice is saved, and a Watch column shares it",
               keptFolded == false && keptOpen == true && column?.headerChoice === reader.headerChoice && column?.follows == nil,
               "kept=\(keptFolded.map { "\($0)" } ?? "none"),\(keptOpen.map { "\($0)" } ?? "none")")
        column?.release()

        // A folder with a closed pane's conversation that was opened again, and a board for the navigation conversation.
        let other = base.appendingPathComponent("header")
        try? FX.write(FX.navigationPickerConversations() + [FX.headerReopenedConversation()], to: other)
        let pageSource = reader.source
        reader.source = BoardsStandIn(folder: other)
        reader.writer = stub
        reader.show(session: FX.navigationSession)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == FX.navigationSession }
        await reader.sync()   // the same conversation is on screen already, so the boards are read by a sync
        _ = await until(wait, 10) { reader.headerTabs.count == 4 }
        var opened: [URL] = []
        AppModel.systemOpener = { opened.append($0) }
        for tab in [HeaderTab.Kind.tasks, .allTasks] { reader.open(tab: tab) }
        report("native reader header: the tabs are the page's, and Tasks and All tasks open the reader's own pages",
               reader.headerTabs.map(\.label) == ["Conversation", HeaderRules.documentsLabel(reader.listedDocuments.count), "Tasks", "All tasks"] && opened.count == 2
               && opened[0].path == "/setup/transcript-reader/board" && opened[0].query == "session=board-1" && opened[1].query == nil,
               "tabs=\(reader.headerTabs.map(\.label)) opened=\(opened.map(\.absoluteString))")

        // The pills: the page's words and order; Follow is the Reader column following the selected agent.
        let labels = HeaderRules.pills(reader.headerPillState).map(\.label)
        model.readerFollows = true
        reader.press(.follow)
        let off = (model.readerFollows, reader.follows)
        reader.press(.follow)
        let on = (model.readerFollows, reader.follows)
        let followHelp = HeaderRules.pills(reader.headerPillState).last?.help
        report("native reader header: the pills are in the page's order, and Follow Herdr says what it does and turns the Reader column's following off and on",
               labels.first == "Your previous" && labels.last == "Follow Herdr" && labels.contains("Copy on select") && !labels.contains("Close")
               && off == (false, false) && on == (true, true) && followHelp == "Show the conversation of the agent selected in Conn",
               "pills=\(labels) follow=\(off),\(on) help=\(followHelp ?? "none")")
        await wait(1.0)   // turning it on shows the selected agent's conversation, a moment later
        // That conversation is not in this check's folder: back to one that is, for the steps and the picture that follow.
        reader.show(session: FX.navigationSession)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == FX.navigationSession }
        reader.press(.copyOnSelect)
        let toggled = reader.copyOnSelect.enabled
        reader.press(.copyOnSelect)
        reader.press(.pins)
        let pinsOpen = reader.marks.panel == .pins
        reader.open(tab: .conversation)
        report("native reader header: Copy on select and Pins act, and the Conversation tab closes what lies over the text",
               toggled != savedCopy && reader.copyOnSelect.enabled == savedCopy && pinsOpen && reader.marks.panel == nil, "toggled=\(toggled) pins=\(pinsOpen)")
        await shot(model, "native-reader-header-open-light.png")

        reader.headerChoice.choose(false)
        await wait(0.5)
        reader.controller.scrollToBottom(); reader.controller.settle(); await wait(0.3)
        let tall = reader.controller.viewportHeight
        reader.headerChoice.choose(true)
        await wait(0.5)
        let short = reader.controller.viewportHeight
        report("native reader header: opening the header at the newest turn keeps the end in view",
               short < tall - 48 && reader.controller.isAtBottom, "textHeight=\(Int(tall)),\(Int(short)) below=\(Int(reader.controller.documentHeight - reader.controller.scrollY - short))")

        // Close: offered for the reopened closed pane alone, posts to the close route and goes on to another conversation.
        reader.show(session: FX.headerReopened)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == FX.headerReopened }
        let offered = reader.headerPillState.canClose
        let origin = reader.originLine
        let before = (await stub.calls).count
        await reader.closeConversation()
        let calls = await stub.calls
        let body = calls.last?.json as? [String: String]
        _ = await until(wait, 15) { reader.phase == .ready && reader.session != FX.headerReopened }
        report("native reader header: Close posts the closed pane's session to the close route and goes on to another conversation",
               offered && calls.count == before + 1 && calls.last?.route == "close" && body == ["session_id": FX.headerReopened] && reader.session != FX.headerReopened,
               "offered=\(offered) route=\(calls.last?.route ?? "none") session=\(reader.session ?? "none")")
        report("native reader header: the origin line says where the conversation is",
               origin.hasPrefix("Herdr pane closed, was in default \u{00B7} docs home \u{00B7} sample-project \u{00B7} ") && origin.hasSuffix("session 00000000"), "line=\(origin)")

        // Sync reads again and says when.
        await reader.sync()
        report("native reader header: Sync reads the list again and the line says when", reader.syncLine.hasPrefix("Synced ") && !reader.isSyncing, "line=\(reader.syncLine)")

        for (name, dark) in [("light", false), ("dark", true)] {
            _ = await narrowShot("native-reader-header-open-480-\(name).png", folder: dir, writer: stub, dark: dark, notice: false, wait: wait, width: 480, open: true)
            _ = await narrowShot("native-reader-header-folded-480-\(name).png", folder: dir, writer: stub, dark: dark, notice: false, wait: wait, width: 480, open: false)
            _ = await narrowShot("native-reader-header-open-300-\(name).png", folder: dir, writer: stub, dark: dark, notice: false, wait: wait, width: 300, open: true)
        }

        AppModel.systemOpener = savedOpener
        reader.copyOnSelect.enabled = savedCopy
        reader.source = pageSource
        reader.headerChoice.choose(savedChoice)
    }
}
