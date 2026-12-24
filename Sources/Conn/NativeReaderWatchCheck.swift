// `--ui-check` steps for the Watch columns on the native reader (ROADMAP N140, README "Watch view"). With the native reader's setting on, a column is a native pane
// (`NativeColumnPane`): no web view, no web content process. Everything runs in this process on made-up conversations in a temporary folder (`FakeReaderData`); nothing is
// read from the reader's server and nothing is sent. The setting's own web path is checked by the Watch checks (`watch`, `watch-header`, ...), which run with it off.
//   CONN_UI_CHECK_ONLY=native-reader-watch ./run.sh --fixture --native-reader --ui-check
//   CONN_UI_CHECK_SHOT_DIR=<folder>                  pictures of 1, 2 and 4 columns, light and dark, one hidden
//   CONN_NATIVE_READER_CHECK_TURNS=<n>               a smaller long conversation (default 3009)
import SwiftUI
import AppKit
import ConnCore
import ConnReader

/// A reader source that counts its looks at the index (what each visible column's model reads every few seconds).
actor CountingReaderSource: ReaderSource {
    let inner: FolderReaderSource
    private(set) var indexReads = 0
    private(set) var indexBytes = 0
    init(folder: URL) { inner = FolderReaderSource(folder: folder) }
    func index() async throws -> LiveIndex {
        indexReads += 1
        indexBytes += (try? Data(contentsOf: inner.folder.appendingPathComponent("index.json")).count) ?? 0
        return try await inner.index()
    }
    func object(_ path: String) async throws -> Data { try await inner.object(path) }
    func stepOutputs(conversation id: String, machine: String?) async throws -> [String: String] { try await inner.stepOutputs(conversation: id, machine: machine) }
    func reads() -> (Int, Int) { (indexReads, indexBytes) }
}

@MainActor
enum NativeReaderWatchCheck {
    typealias Report = (String, Bool, String) -> Void
    typealias Wait = (Double) async -> Void

    static func sid(_ n: Int) -> String { String(format: "00000000-0000-4000-8000-0000000e2%03d", n) }
    /// The pane labels are shaped like the reader's own (a dash in them), so a reply that names one is drawn as a link to that conversation.
    static func label(_ n: Int) -> String { "watch-col-\(n)" }
    static let linkTurn = 150

    static func run(model: AppModel, report: Report, wait: Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native Watch columns (made-up conversations only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let watch = model.watch
        let saved = (on: model.nativeReaderOn, watchOn: model.watchOn, mode: model.mode, web: model.showWeb, tab: model.webTab, count: watch.count,
                     use: watch.useNativeColumns, make: watch.makeNativeModel, ask: watch.openAskTurnID, state: watch.stateOf, appearance: model.appearance,
                     marks: model.nativeReader.marks.backend, writes: model.nativeReader.marks.writesEnabled)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-watch-check-\(getpid())")
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-watch-cache-\(getpid())")
        let longTurns = Int(ProcessInfo.processInfo.environment["CONN_NATIVE_READER_CHECK_TURNS"] ?? "") ?? 3009
        let longID = sid(99), missingID = sid(98), liveID = sid(1)
        func conversations(liveExtra: Int) -> [FakeReaderData.Conversation] {
            var list: [FakeReaderData.Conversation] = []
            for n in 1...4 {
                var ex = FakeReaderData.exchanges(id: sid(n), turns: 200 + (n == 1 ? liveExtra : 0), seed: UInt64(20 + n))
                // The first column's turn 150 names two other sessions by their pane labels (slice C5's links): one that no column shows yet and one that a column shows.
                if n == 1 { ex[linkTurn]["reply"] = "Next the worker in \(label(5)) takes it, and \(label(2)) already has the other half."; ex[linkTurn]["reply_words"] = 14 }
                // The third conversation was cleared once: the index knows its earlier id too (step 9 opens a column on it).
                list.append(.init(id: sid(n), pane: label(n), exchanges: ex, entryFields: n == 3 ? ["ids": [sid(53), sid(n)]] : [:]))
            }
            list.append(.init(id: sid(5), pane: label(5), exchanges: FakeReaderData.exchanges(id: sid(5), turns: 50, seed: 25)))
            return list
        }
        do { try FakeReaderData.write(conversations(liveExtra: 0), to: folder) } catch { report("native Watch: the made-up conversations are written", false, "\(error)"); return }
        let source = CountingReaderSource(folder: folder)
        var pollSeconds = 0.3
        watch.useNativeColumns = { true }
        watch.makeNativeModel = {
            let m = ReaderModel(source: source, cacheDir: cache)
            m.pollInterval = pollSeconds
            model.configureColumnMarks(m)  // as the app's column: the Reader column's marks
            // The app's own column bar (its sender is the launch's recording stand-in), with a short hold and drafts kept in memory.
            m.bar = model.columnMessageBar(drafts: DraftStore(storage: MemoryDraftStorage()))
            m.bar?.holdSeconds = 0.3
            return m
        }
        watch.openAskTurnID = { _ in nil }
        watch.forgetEverything()
        model.nativeReaderOn = true
        model.mode = .agent; model.showWeb = true; model.webTab = .reader
        model.setWatchCount(3)
        let shots = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map { URL(fileURLWithPath: $0) }
        func shot(_ name: String) async { if let d = shots { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); await Capture.window(to: d.appendingPathComponent(name), webSnapshots: false) } }
        func until(_ timeout: Double, _ done: () -> Bool) async -> Double {
            let start = Date()
            while !done() && Date().timeIntervalSince(start) < timeout { await wait(0.05) }
            return Date().timeIntervalSince(start)
        }
        func native(_ i: Int) -> NativeColumnPane? { watch.layout.slots[i].flatMap { watch.panes[$0.id] as? NativeColumnPane } }
        func allReady(_ n: Int) -> Bool {
            watch.layout.openCount == n && (0..<watch.count).allSatisfy { i in watch.layout.slots[i] == nil || native(i).map { $0.model.phase == .ready && $0.model.whole } == true }
                && watch.panes.count == n
        }
        func use(_ i: Int) {
            guard let tv = native(i)?.model.controller.hostedTextView, let win = tv.window,
                  let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                                           characters: String(UnicodeScalar(NSDownArrowFunctionKey)!), charactersIgnoringModifiers: String(UnicodeScalar(NSDownArrowFunctionKey)!), isARepeat: false, keyCode: 125) else { return }
            tv.keyDown(with: e)
        }
        func columns(_ n: Int) async -> Double {
            _ = watch.apply(WatchSetup(columns: (1...n).map { sid($0) }))
            model.watchOn = true
            return await until(30) { allReady(n) }
        }
        let load0 = uptimeLine()
        defer {
            watch.useNativeColumns = saved.use; watch.makeNativeModel = saved.make; watch.openAskTurnID = saved.ask; watch.stateOf = saved.state
            model.nativeReaderOn = saved.on; model.appearance = saved.appearance
            model.nativeReader.marks.backend = saved.marks; model.nativeReader.marks.writesEnabled = saved.writes
            model.watchOn = saved.watchOn; model.mode = saved.mode; model.showWeb = saved.web; model.webTab = saved.tab
            watch.emptyColumns(); model.setWatchCount(saved.count)
        }

        // 1. Columns are native panes: none makes a web view. Counts 1 to 4.
        for n in [1, 2, 4, 3] {
            let t = await columns(n)
            let natives = (0..<n).compactMap { native($0) }
            report("native Watch: \(n) \(WatchLayout.columnsNoun(n)) are native panes, each on its own conversation, and none makes a web view",
                   natives.count == n && watch.boxes.isEmpty && watch.hasNativePanes && Set(natives.compactMap(\.shownSession)).count == n && natives.allSatisfy { $0.model.turnCount == 200 },
                   "panes=\(watch.panes.count) webViews=\(watch.boxes.count) turns=\(natives.map(\.model.turnCount)) after=\(String(format: "%.1f", t)) s")
            if n == 1 || n == 4 || n == 2 { await wait(0.4); await shot("native-watch-\(n)-light.png") }
        }

        // 2. The placement rule on four columns: a key in a column counts as use; a session not shown takes the least recently used column in place; one already shown
        // keeps its column, lands on the asking turn and flashes.
        _ = await columns(4)
        let beforePanes = (0..<4).map { native($0) }
        for i in [2, 0, 3, 1] { use(i); await wait(0.05) }
        let flashesBefore = watch.layout.slots.compactMap { $0 }.map { watch.flashes[$0.id] ?? 0 }
        let replacedPlacement = watch.open(session: sid(5))
        _ = await until(20) { native(2)?.model.session == sid(5) && native(2)?.model.phase == .ready && native(2)?.model.whole == true }
        let afterPanes = (0..<4).map { native($0) }
        report("native Watch: a session that is not shown takes the least recently used column, in place: the same pane, the others untouched",
               replacedPlacement.map { if case .replaced = $0 { return $0.column == 2 } else { return false } } == true && beforePanes.enumerated().allSatisfy { $0.element === afterPanes[$0.offset] }
                 && native(2)?.model.turnCount == 50 && (watch.flashes[watch.layout.slots[2]!.id] ?? 0) == flashesBefore[2] + 1 && [0, 1, 3].allSatisfy { native($0)?.model.turnCount == 200 },
               "placement=\(String(describing: replacedPlacement)) turns=\((0..<4).map { native($0)?.model.turnCount ?? -1 }) sessions=\((0..<4).map { String(native($0)?.shownSession?.suffix(3) ?? "-") })")
        let ask = FakeReaderData.uid(sid(4), 150)
        let flash3 = watch.flashes[watch.layout.slots[3]!.id] ?? 0
        let again = watch.open(session: sid(4), message: ask)
        await wait(0.5); native(3)?.model.controller.settle(); await wait(0.3)
        let top = native(3)?.model.controller.turnTop(uid: ask)
        report("native Watch: a session already shown keeps its column, lands on the asking turn and flashes",
               again.map { if case .alreadyOpen = $0 { return $0.column == 3 } else { return false } } == true && top.map { abs($0) < 40 } == true && (watch.flashes[watch.layout.slots[3]!.id] ?? 0) == flash3 + 1 && native(3) === beforePanes[3],
               "top=\(top.map { String(format: "%.0f", $0) } ?? "nil") flashes \(flash3) -> \(watch.flashes[watch.layout.slots[3]!.id] ?? 0)")
        _ = await columns(4)

        // 3. Hide: blurred and inert, still reading the reader's files while hidden; showing a column that has a cue lands it on the newest turn.
        // A change of the number of columns rebuilds them, and a shown column must go on following (ROADMAP N213). The window is sized so that four columns
        // scroll sideways and three fit, so going to three and back rebuilds the row both ways. The waits let SwiftUI draw each count.
        let window = Capture.mainWindow()
        let sizeBefore = window?.contentView?.frame.size
        window?.setContentSize(NSSize(width: (model.sidebarVisible ? 251 : 0) + 1050, height: sizeBefore?.height ?? 800))
        await wait(0.8)
        // The step proves nothing unless column 0's view really goes into a new host, so it looks at what holds the view before and after each change.
        func host() -> NSView? { native(0)?.model.controller.container.superview }
        let hostAtFour = host()
        _ = await columns(3); await wait(0.6)
        let hostAtThree = host()
        _ = await columns(4); await wait(0.6)
        let rebuilt = hostAtThree !== hostAtFour && host() !== hostAtThree
        let turnsShown = native(0)?.model.turnCount ?? 0
        try? FakeReaderData.write(conversations(liveExtra: 1), to: folder)
        let tShown = await until(15) { (native(0)?.model.turnCount ?? 0) > turnsShown }
        let onScreen = native(0)?.model.controller.hostedTextView?.window != nil
        let columnWidth = Int(native(0)?.model.controller.hostedTextView?.frame.width ?? 0)
        report("native Watch: a shown column goes on following the conversation after the number of columns changes", rebuilt && onScreen && (native(0)?.model.turnCount ?? 0) == turnsShown + 1,
               "turns \(turnsShown) -> \(native(0)?.model.turnCount ?? 0) after \(String(format: "%.1f", tShown)) s, rebuilt=\(rebuilt) inWindow=\(onScreen) columnWidth=\(columnWidth)")
        let dictationBars = (0..<4).compactMap { native($0)?.model.bar?.dictation?.keepAlive as? BarDictationSurface }
        let heard = dictationBars.filter { model.dictation.holds($0) }.count
        report("native Watch: after the number of columns changes, dictation still hears every column's bar", dictationBars.count == 4 && heard == 4, "bars=\(dictationBars.count) heard=\(heard)")
        if let size = sizeBefore { window?.setContentSize(size) }
        await wait(0.8)
        let hidden = watch.toggleHidden(column: 0)
        await wait(0.3)
        let focusAfter = native(0)?.model.controller.hostedTextView.map { $0.window?.firstResponder === $0 } ?? false
        report("native Watch: the eye button hides a column's content (blurred, no key) and keeps its pane", hidden == true && native(0)?.contentHidden == true && !focusAfter && watch.isHidden(watch.layout.slots[0]!),
               "hidden=\(String(describing: hidden)) pane=\(native(0)?.contentHidden == true) focus=\(focusAfter)")
        await shot("native-watch-4-one-hidden-light.png")
        let turnsHidden = native(0)?.model.turnCount ?? 0
        try? FakeReaderData.write(conversations(liveExtra: 2), to: folder)  // one more than the shown column's turn above
        let tLive = await until(15) { (native(0)?.model.turnCount ?? 0) > turnsHidden }
        report("native Watch: a hidden column keeps following the conversation (a new turn arrives while it is hidden)", (native(0)?.model.turnCount ?? 0) == turnsHidden + 1,
               "turns \(turnsHidden) -> \(native(0)?.model.turnCount ?? 0) after \(String(format: "%.1f", tLive)) s")
        // Show it, let it work, hide it, finish its turn: the cue is raised, and showing the column lands it on the newest turn.
        var state: AgentState = .working
        watch.stateOf = { $0 == liveID ? state : saved.state($0) }
        _ = watch.toggleHidden(column: 0)
        await wait(0.3)
        let hidAgain = watch.toggleHidden(column: 0)
        state = .idle
        watch.observeStates()
        _ = await until(10) { watch.cue(watch.layout.slots[0]!) != nil }
        let landings0 = native(0)?.landings ?? 0
        let cueBefore = watch.cue(watch.layout.slots[0]!)
        _ = watch.toggleHidden(column: 0)
        _ = await until(5) { (native(0)?.landings ?? 0) > landings0 }
        await wait(0.5)
        report("native Watch: a column that finished while hidden shows its cue, and showing it lands on the newest turn with the blur gone",
               hidAgain == true && cueBefore == .finished && native(0)?.contentHidden == false && (native(0)?.landings ?? 0) == landings0 + 1,
               "hidden=\(String(describing: hidAgain)) cue=\(String(describing: cueBefore)) landings \(landings0) -> \(native(0)?.landings ?? 0) hidden=\(native(0)?.contentHidden == true)")
        watch.stateOf = saved.state

        // 4. Both views stay alive: ending Watch keeps the panes, and Watch comes back with the same ones.
        let keep = (0..<4).map { native($0) }
        model.watchOn = false; await wait(0.6)
        let keptWhileOff = (0..<4).map { native($0) }
        model.watchOn = true; await wait(1.0)
        _ = await until(15) { allReady(4) }
        let kept = (0..<4).allSatisfy { keep[$0] != nil && keep[$0] === keptWhileOff[$0] && keep[$0] === native($0) && keep[$0]?.released == false }
        report("native Watch: ending Watch keeps the panes, and Watch comes back with the same ones, loaded", kept && allReady(4), "same=\(kept) ready=\(allReady(4))")

        // 5. A session the reader does not list: the column's notice. A closed column lets go of its pane and its turns.
        let missingPlacement = watch.open(session: missingID)
        let mi = missingPlacement?.column ?? 0
        _ = await until(10) { native(mi)?.model.phase == .missing }
        report("native Watch: a session the reader does not list shows the reader's own notice in its column", native(mi)?.model.phase == .missing && native(mi)?.model.controller.turnCount == 0,
               "phase=\(String(describing: native(mi)?.model.phase)) textLength=\(native(mi)?.model.controller.length ?? -1)")
        let closing = native(1)
        watch.close(column: 1)
        await wait(0.3)
        report("native Watch: closing a column lets go of its pane", closing?.released == true && watch.panes.count == 3 && closing?.model.controller.turnCount == 0,
               "released=\(String(describing: closing?.released)) panes=\(watch.panes.count) textLength=\(closing?.model.controller.length ?? -1)")
        _ = await columns(4)

        // 6. Pictures in the dark.
        model.appearance = .dark; await wait(0.6)
        await shot("native-watch-4-dark.png")
        _ = await columns(2); await wait(0.4); await shot("native-watch-2-dark.png")
        model.appearance = saved.appearance; await wait(0.4)

        // 7. The message bar in a column (slice E2, task 7). Every send goes to the launch's recording stand-in: no pane, no reader route.
        let recorder = model.nativeReader.bar?.sender as? FixtureSender
        report("native Watch: the launch's sender is the recording stand-in, so no column can reach a pane", recorder != nil && !(model.nativeReader.bar?.sender is HTTPReaderSender),
               "sender=\(model.nativeReader.bar?.sender.map { "\(type(of: $0))" } ?? "none")")
        _ = await columns(4)
        func bar(_ i: Int) -> MessageBarModel? { native(i)?.model.bar }
        func barView(_ i: Int) -> NSTextView? { bar(i)?.textView as? NSTextView }
        func calls() async -> [FixtureSender.Call] { await recorder?.calls ?? [] }
        func untilCalls(_ n: Int) async { let t = Date(); while await calls().count < n && Date().timeIntervalSince(t) < 10 { await wait(0.05) } }
        _ = await until(10) { (0..<4).allSatisfy { barView($0) != nil && bar($0)?.conversation == sid($0 + 1) } }
        report("native Watch: each column has its own message bar on its own conversation, drawn under the text",
               (0..<4).allSatisfy { bar($0)?.conversation == sid($0 + 1) && bar($0)?.boxEnabled == true && barView($0) != nil } && Set((0..<4).compactMap { bar($0).map(ObjectIdentifier.init) }).count == 4,
               "bars=\((0..<4).map { bar($0)?.conversation.map { String($0.suffix(3)) } ?? "-" })")
        await wait(0.3); await shot("native-watch-4-bars-light.png")
        // A shown column: type and send from the bar; one message reaches the stand-in, for that column's conversation, exactly as typed.
        let before = await calls().count
        bar(1)?.text = "Please take the second half"
        bar(1)?.press()
        await untilCalls(before + 1)
        let sentFirst = await calls()
        report("native Watch: a message sent from a shown column's bar reaches the stand-in once, for that column's conversation, as typed",
               sentFirst.count == before + 1 && sentFirst.last == FixtureSender.Call(session: sid(2), text: "Please take the second half"), "calls=\(sentFirst.count - before) last=\(String(describing: sentFirst.last))")
        // A key in the bar counts as use for the least-recently-used order: touch the others by their text, the bar of column 3 last: the oldest is column 0, not 3.
        for i in [0, 1, 2] { use(i); await wait(0.05) }
        if let tv = barView(3), let win = tv.window,
           let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                                    characters: String(UnicodeScalar(NSDownArrowFunctionKey)!), charactersIgnoringModifiers: String(UnicodeScalar(NSDownArrowFunctionKey)!), isARepeat: false, keyCode: 125) { tv.keyDown(with: e) }
        let lru = watch.layout.leastRecentlyUsed
        report("native Watch: a key in a column's bar counts as use for the least-recently-used order", lru == 0, "least recently used column=\(String(describing: lru))")
        // Hide column 1: its text is covered and takes no click, its bar is not covered and takes the click.
        let wasHidden = watch.toggleHidden(column: 1)
        await wait(0.4)
        func hitAt(_ v: NSView?) -> NSView? {
            guard let v, let win = v.window else { return nil }
            return WatchResizeCheck.hit(v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil), in: win)
        }
        func inside(_ hit: NSView?, _ v: NSView?) -> Bool { guard let hit, let v else { return false }; return hit === v || hit.isDescendant(of: v) }
        let textHit = hitAt(native(1)?.model.controller.hostedTextView), barHit = hitAt(barView(1))
        report("native Watch: a hidden column covers its text (a click on it reaches the cover) and leaves its bar uncovered (a click on it reaches the bar's box)",
               wasHidden == true && native(1)?.contentHidden == true && !inside(textHit, native(1)?.model.controller.hostedTextView) && inside(barHit, barView(1)?.enclosingScrollView ?? barView(1)),
               "hidden=\(String(describing: wasHidden)) textHit=\(textHit.map { "\(type(of: $0))" } ?? "none") barHit=\(barHit.map { "\(type(of: $0))" } ?? "none")")
        await shot("native-watch-4-hidden-bar-light.png")
        model.appearance = .dark; await wait(0.6)
        await shot("native-watch-4-hidden-bar-dark.png")
        model.appearance = saved.appearance; await wait(0.4)
        // The cue: show the column, let its agent work, hide it, send from its bar, and the turn ends: the cue strip counts the answer as a reply.
        var cueState: AgentState = .working
        watch.stateOf = { $0 == sid(2) ? cueState : saved.state($0) }
        _ = watch.toggleHidden(column: 1); await wait(0.3)
        let hidForCue = watch.toggleHidden(column: 1); await wait(0.3)
        let beforeHidden = await calls().count
        bar(1)?.text = "Send this from the hidden column"
        bar(1)?.press()
        await untilCalls(beforeHidden + 1)
        let sentHidden = await calls()
        cueState = .idle
        watch.observeStates()
        _ = await until(10) { watch.cue(watch.layout.slots[1]!) != nil }
        let col1 = watch.layout.slots[1]!
        report("native Watch: a message sent from a hidden column's bar reaches the stand-in once as typed, and the cue strip counts the answer as 1 reply",
               hidForCue == true && sentHidden.count == beforeHidden + 1 && sentHidden.last == FixtureSender.Call(session: sid(2), text: "Send this from the hidden column")
                 && watch.cue(col1) == .finished && WatchModel.pendingText(watch.pending(col1)) == "1 reply",
               "hidden=\(String(describing: hidForCue)) calls=\(sentHidden.count - beforeHidden) cue=\(String(describing: watch.cue(col1))) pending=\(watch.pending(col1))")
        _ = watch.toggleHidden(column: 1)
        watch.stateOf = saved.state
        await wait(0.3)

        // 8. Session links in a column (slice E2, task 8). Column 0's turn 150 names the conversations of two other columns' sessions by their pane labels.
        _ = await columns(4)
        let linkUID = FakeReaderData.uid(sid(1), NativeReaderWatchCheck.linkTurn)
        let toFifth = NativeReaderLinksCheck.link(session: sid(5)), toSecond = NativeReaderLinksCheck.link(session: sid(2))
        func c0() -> ReaderController? { native(0)?.model.controller }
        c0()?.scrollToTurn(uid: linkUID); c0()?.settle(); await wait(0.5)
        let drawn = (fifth: c0()?.linkCount(prefix: toFifth, inTurn: linkUID) ?? -1, second: c0()?.linkCount(prefix: toSecond, inTurn: linkUID) ?? -1)
        report("native Watch: a session named in a column's reply is drawn as a link to that conversation", drawn.fifth == 1 && drawn.second == 1, "links to the fifth=\(drawn.fifth) to the second=\(drawn.second)")
        await shot("native-watch-4-links-light.png")
        // Touch order: column 1 is the least recently used, then 2, 3; the link is clicked in column 0.
        for i in [1, 2, 3, 0] { use(i); await wait(0.05) }
        let panes0 = (0..<4).map { native($0) }
        let flashes = watch.layout.slots.compactMap { $0 }.map { watch.flashes[$0.id] ?? 0 }
        let at5 = c0()?.offset(ofLink: toFifth, inTurn: linkUID) ?? 0
        _ = c0()?.activate(link: toFifth, atOffset: at5)
        _ = await until(20) { native(1)?.model.session == sid(5) && native(1)?.model.phase == .ready && native(1)?.model.whole == true }
        let flashes2 = watch.layout.slots.compactMap { $0 }.map { watch.flashes[$0.id] ?? 0 }
        report("native Watch: a click on a session link opens it by the placement rule: the least recently used column other than the clicked one, in place, with its flash",
               native(1)?.model.session == sid(5) && native(0)?.model.session == sid(1) && (0..<4).allSatisfy { native($0) === panes0[$0] } && flashes2[1] == flashes[1] + 1,
               "sessions=\((0..<4).map { String(native($0)?.shownSession?.suffix(3) ?? "-") }) flashes=\(flashes) -> \(flashes2)")
        // A session a column already shows keeps its column: the same link again flashes the column that has it now and replaces nothing.
        let flashFifth = watch.flashes[watch.layout.slots[1]!.id] ?? 0, sessionsNow = watch.layout.sessions
        _ = c0()?.activate(link: toFifth, atOffset: at5)
        await wait(0.4)
        report("native Watch: a link to a session a column already shows keeps that column and flashes it",
               watch.layout.sessions == sessionsNow && (watch.flashes[watch.layout.slots[1]!.id] ?? 0) == flashFifth + 1 && (0..<4).allSatisfy { native($0) === panes0[$0] },
               "sessions same=\(watch.layout.sessions == sessionsNow) flashes \(flashFifth) -> \(watch.flashes[watch.layout.slots[1]!.id] ?? 0)")
        // A Cmd-click leaves Watch for the Reader column on that session: the columns are not touched.
        var toReader: [String] = []
        let readerDoor = watch.onOpenInReader
        watch.onOpenInReader = { session, _ in toReader.append(session) }
        let layoutBefore = watch.layout.sessions, flashesAtCmd = watch.flashes
        native(0)?.model.commandHeld = { true }
        _ = c0()?.activate(link: toFifth, atOffset: at5)
        await wait(0.3)
        native(0)?.model.commandHeld = ReaderModel.systemCommandHeld
        report("native Watch: a Cmd-click on a session link hands that session to the Reader column and leaves the columns as they were",
               toReader == [sid(5)] && watch.layout.sessions == layoutBefore && watch.flashes == flashesAtCmd, "toReader=\(toReader.map { String($0.suffix(3)) }) sessions same=\(watch.layout.sessions == layoutBefore)")
        watch.onOpenInReader = readerDoor
        // A column that was closed lets go of its doors: a click after it went opens nothing.
        let closed = native(3), closedID = watch.layout.slots[3]!.id
        report("native Watch: a column's bar and the Reader column's bar share one send hold", bar(3).map { $0.hold === model.nativeReader.bar?.hold } == true, "")
        // A message still in its Undo window goes nowhere when its column closes.
        let beforeClose = await calls().count
        bar(3)?.holdSeconds = 1
        bar(3)?.text = "Closed before the window ended"
        bar(3)?.press()
        let heldOnClose = bar(3)?.isHeld == true
        watch.close(column: 3)
        await wait(1.6)
        let afterClose = await calls().count
        report("native Watch: a message in its Undo window goes nowhere when its column closes", heldOnClose && afterClose == beforeClose, "held=\(heldOnClose) calls=\(afterClose - beforeClose)")
        await wait(0.3)
        let after = watch.layout.sessions
        let nothing = watch.sessionLinkClicked(columnID: closedID, session: sid(5), inReader: false)
        report("native Watch: a closed column's link opens nothing", closed?.released == true && closed?.onSessionLink == nil && nothing == nil && watch.layout.sessions == after, "released=\(String(describing: closed?.released)) placement=\(String(describing: nothing))")
        _ = await columns(4)

        // 9. The marks in a column (ROADMAP N140): each column follows the Reader column's marks, here on a stand-in store of this step's own, which
        // holds a pin in the first column's conversation and a pin of a hidden message in one no column shows.
        func turn(_ n: Int, _ t: Int) -> String { FakeReaderData.uid(sid(n), t) }
        let farPin = Mark(key: MarksStore.key(turn(5, 20), .message), conv: sid(5), at: 2, stamp: 2)
        let nearPin = Mark(key: MarksStore.key(turn(3, 40), .reply), conv: sid(3), at: 3, stamp: 3)
        var hiddenMarks = [Mark(key: MarksStore.key(turn(5, 20), .message), conv: sid(5), at: 2, stamp: 2)]
        for n in [39, 40] {  // two neighbouring turns of the third conversation, both parts: showing them makes the one above the pinned one grow
            for part in [MarkPart.message, MarkPart.reply] { hiddenMarks.append(Mark(key: MarksStore.key(turn(3, n), part), conv: sid(3), at: 3, stamp: 3)) }
        }
        // The queued reply is queued now: the store, as the reader's, drops one that has waited 14 days.
        let queuedNow = Date().timeIntervalSince1970 * 1000
        let store = FixtureMarks(pins: [Mark(key: MarksStore.key(turn(1, 190), .reply), conv: sid(1), at: 1, stamp: 1), farPin, nearPin], hidden: hiddenMarks,
                                 queues: [QueueEntry(conv: sid(4), items: [QueueItem(key: MarksStore.key(turn(4, 30), .reply), at: 4, queued: queuedNow)])])
        watch.emptyColumns(); model.watchOn = false; await wait(0.3)
        model.appearance = .light  // so that the pictures named light are light on a Mac set to dark too
        model.nativeReader.marks.backend = store
        model.nativeReader.marks.writesEnabled = true
        _ = await columns(4)
        func marks(_ i: Int) -> MarksModel? { native(i)?.model.marks }
        func pinWrites() async -> Int { await store.writes[.pin] ?? 0 }
        func buttons(_ i: Int, _ uid: String) -> Bool {
            ["pin&v=in", "hide&v=in", "pin&v=reply", "hide&v=reply", "queue&v=reply"].allSatisfy { native(i)?.model.controller.offset(ofLink: "conn-reader:turn?a=\($0)", inTurn: uid) != nil }
        }
        _ = await until(15) { (0..<4).allSatisfy { marks($0)?.loaded == true } }
        let pills = native(0).map { HeaderRules.pills($0.model.headerPillState).map(\.kind) } ?? []
        report("native Watch: each column's turns carry Pin, Hide and Queue and its header the Pins and Queue pills, from the Reader column's marks",
               (0..<4).allSatisfy { buttons($0, turn($0 + 1, 199)) && marks($0)?.loaded == true && marks($0)?.canWrite == true } && marks(0)?.pinsHere.count == 1
                 && pills.contains(.pins) && pills.contains(.queue),
               "buttons=\((0..<4).map { buttons($0, turn($0 + 1, 199)) }) pins=\(marks(0)?.pinsHere.count ?? -1) pills=\(pills.map { "\($0)" })")
        func click(_ i: Int, _ link: String, _ uid: String) -> Bool {
            guard let c = native(i)?.model.controller, let at = c.offset(ofLink: link, inTurn: uid) else { return false }
            return c.activate(link: link, atOffset: at)
        }
        let pinReply = "conn-reader:turn?a=pin&v=reply"
        native(1)?.model.controller.scrollToTurn(uid: turn(2, 198)); native(1)?.model.controller.settle(); await wait(0.3)
        let pinned = click(1, pinReply, turn(2, 198))
        _ = await until(5) { marks(1)?.pinsHere.count == 1 }
        await wait(0.3)
        let written = await pinWrites()
        report("native Watch: a pin made in a column reaches the store and the column shows it", pinned && written == 1 && marks(1)?.pinsHere.count == 1
                 && native(1)?.model.openKeys(of: turn(2, 198)) == ["pinned:reply"], "clicked=\(pinned) writes=\(written) pins=\(marks(1)?.pinsHere.count ?? -1)")
        await shot("native-watch-4-marks-light.png")
        // The Reader column's writes switch holds for every column.
        model.nativeReader.marks.writesEnabled = false
        await wait(0.2)
        let offClick = click(1, pinReply, turn(2, 198))
        await wait(0.5)
        let offWrites = await pinWrites()
        let offSaid = marks(1)?.notice?.text == MarksModel.writesOffText && (0..<4).allSatisfy { marks($0)?.canWrite == false }
        model.nativeReader.marks.writesEnabled = true
        await wait(0.2)
        report("native Watch: with writes turned off a column's button says why and sends nothing, and turned on again it can write",
               offClick && offSaid && offWrites == 1 && (0..<4).allSatisfy { marks($0)?.canWrite == true }, "clicked=\(offClick) said=\(offSaid) writes=\(offWrites)")
        marks(1)?.dismissNotice()
        // The panel in a narrow column (four in a window that makes them their least width), in both appearances.
        window?.setContentSize(NSSize(width: (model.sidebarVisible ? 251 : 0) + 1050, height: sizeBefore?.height ?? 800))
        await wait(0.8)
        marks(0)?.pinsOfEveryConversation = true
        marks(0)?.togglePanel(.pins)
        await wait(0.5); await shot("native-watch-4-pins-panel-light.png")
        model.appearance = .dark; await wait(0.6); await shot("native-watch-4-pins-panel-dark.png")
        model.appearance = .light; await wait(0.4)
        // A column that is hidden closes its panel: the cover would sit over it with the keys still on it.
        _ = watch.toggleHidden(column: 0); await wait(0.3)
        let closedByHide = marks(0)?.panel == nil
        _ = watch.toggleHidden(column: 0); await wait(0.3)
        report("native Watch: hiding a column closes its Pins panel", closedByHide, "panel=\(String(describing: marks(0)?.panel))")
        // A pin of another conversation goes by the column rule, as a link does: the column it was tapped in keeps its conversation and its bar.
        for i in [1, 2, 3, 0] { use(i); await wait(0.05) }
        marks(0)?.togglePanel(.pins)
        let panesBefore = (0..<4).map { native($0) }
        marks(0)?.open(farPin)
        _ = await until(20) { native(1)?.model.session == sid(5) && native(1)?.model.phase == .ready && native(1)?.model.whole == true && marks(1)?.loaded == true }
        await wait(0.5); native(1)?.model.controller.settle(); await wait(0.3)
        let farTop = native(1)?.model.controller.turnTop(uid: turn(5, 20))
        let farText = TurnTextMaker.plain(native(1)?.model.controller.turnText(turn(5, 20)) ?? "")
        let stayed = native(0)?.model.session == sid(1) && native(0)?.model.bar?.conversation == sid(1) && marks(0)?.showHidden == false && marks(0)?.panel == nil
        let opened = native(1)?.model.session == sid(5) && (0..<4).allSatisfy { native($0) === panesBefore[$0] }
        let landed = marks(1)?.showHidden == true && farTop.map { abs($0) < 40 } == true && farText.contains("Show again")
        report("native Watch: a pin of another conversation opens it in another column at that turn, with its hidden part shown, and the column it was tapped in stays",
               stayed && opened && landed,
               "sessions=\((0..<4).map { String(native($0)?.shownSession?.suffix(3) ?? "-") }) top=\(farTop.map { String(format: "%.0f", $0) } ?? "nil") showHidden=\(marks(1)?.showHidden == true)")
        await shot("native-watch-4-pin-elsewhere-light.png")
        if let size = sizeBefore { window?.setContentSize(size) }
        await wait(0.5)
        // A pin of a conversation a column already shows, here under the earlier id: that column goes to the turn, the hidden turn above it shown too.
        let earlier = sid(53)
        _ = watch.apply(WatchSetup(columns: [sid(1), sid(2), earlier, sid(4)]))
        _ = await until(30) { allReady(4) && (0..<4).allSatisfy { marks($0)?.loaded == true } }
        let panesNow = (0..<4).map { native($0) }
        marks(0)?.togglePanel(.pins)
        marks(0)?.open(nearPin)
        _ = await until(10) { marks(2)?.showHidden == true }
        await wait(0.8); native(2)?.model.controller.settle(); await wait(0.3)
        let nearTop = native(2)?.model.controller.turnTop(uid: turn(3, 40))
        let sameColumns = native(2)?.model.session == earlier && (0..<4).allSatisfy { native($0) === panesNow[$0] }
        let there = marks(2)?.showHidden == true && nearTop.map { abs($0) < 40 } == true
        report("native Watch: a pin of a conversation a column already shows, under an id it had before a /clear, takes that column to the turn with the hidden parts shown",
               sameColumns && there,
               "sessions=\((0..<4).map { String(native($0)?.shownSession?.suffix(3) ?? "-") }) top=\(nearTop.map { String(format: "%.0f", $0) } ?? "nil") showHidden=\(marks(2)?.showHidden == true)")
        // The page's `q` in a column goes to its next queued reply.
        if let tv = native(3)?.model.controller.hostedTextView, let win = tv.window,
           let q = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                                    characters: "q", charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12) { tv.keyDown(with: q) }
        await wait(0.8); native(3)?.model.controller.settle(); await wait(0.3)
        let queuedTop = native(3)?.model.controller.turnTop(uid: turn(4, 30))
        report("native Watch: q in a column goes to its next queued reply", queuedTop.map { abs($0) < 1500 } == true, "top=\(queuedTop.map { String(format: "%.0f", $0) } ?? "nil")")

        model.appearance = saved.appearance

        // 10. The cost. Index reads: every visible column's model looks at the index at the default interval.
        pollSeconds = 2
        watch.emptyColumns(); model.watchOn = false; await wait(0.5)
        let appBase = NativeReaderCheck.footprintMB()
        _ = await columns(4)
        await wait(1)
        let r0 = await source.reads()
        let t0 = Date()
        await wait(6)
        let r1 = await source.reads()
        let perSecond = Double(r1.0 - r0.0) / Date().timeIntervalSince(t0)
        let bytesPerRead = (r1.0 - r0.0) > 0 ? (r1.1 - r0.1) / (r1.0 - r0.0) : 0
        let native4 = NativeReaderCheck.footprintMB()
        report("native Watch: four visible columns read the reader's index about twice a second", perSecond > 0.5 && perSecond < 6, "reads=\(String(format: "%.2f", perSecond))/s bytes=\(bytesPerRead)")
        // One column on the long conversation (written now: the 3,009 turns are made for the run), then the same four columns as web views on the invented lite page.
        var all = conversations(liveExtra: 2)  // as step 3 left the live one
        all.append(.init(id: longID, pane: "Long conversation", exchanges: FakeReaderData.tablesNeverFold(FakeReaderData.exchanges(id: longID, turns: longTurns, seed: 7))))
        try? FakeReaderData.write(all, to: folder)
        watch.emptyColumns(); model.watchOn = false; await wait(0.5)
        model.setWatchCount(1)
        _ = watch.apply(WatchSetup(columns: [longID]))
        model.watchOn = true
        let tLong = await until(120) { native(0)?.model.phase == .ready && native(0)?.model.whole == true && native(0)?.model.turnCount == longTurns }
        let long1 = NativeReaderCheck.footprintMB()
        report("native Watch: a column opens the \(longTurns)-turn conversation", native(0)?.model.turnCount == longTurns, "turns=\(native(0)?.model.turnCount ?? 0) after=\(String(format: "%.1f", tLong)) s")
        watch.emptyColumns(); model.watchOn = false; await wait(1)
        watch.useNativeColumns = { false }
        model.setWatchCount(4)
        let webSessions = model.snapshot.prioritized.compactMap(\.sessionID).filter { WatchAddress.validSession($0) }
        _ = watch.apply(WatchSetup(columns: Array(webSessions.prefix(4))))
        model.watchOn = true
        _ = await until(30) { watch.boxes.count == 4 && watch.boxes.values.allSatisfy { $0.phase == .ready } }
        await wait(1)
        let web = KeepAliveCheck.footprint(Array(watch.boxes.values))
        let webTotal = Double(web.bytes) / ProcessUsage.mebibyte + NativeReaderCheck.footprintMB()
        report("native Watch: with the setting off the same four columns are web views (the fallback is intact)", watch.boxes.count == 4 && !watch.hasNativePanes, "webViews=\(watch.boxes.count) native=\(watch.hasNativePanes)")
        print("ui-check: info native Watch cost: load \(load0) at the start, \(uptimeLine()) at the end. The app alone: \(Int(appBase)) MB with no column, \(Int(native4)) MB with four native 200-turn columns, \(Int(long1)) MB with one native \(longTurns)-turn column. Four web columns on the invented lite page: \(web.processes) web content processes with \(Int(Double(web.bytes) / ProcessUsage.mebibyte)) MB, \(Int(webTotal)) MB with the app. Index reads: \(String(format: "%.2f", perSecond)) a second for four columns, \(bytesPerRead) bytes a read")
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: cache)
    }

    static func uptimeLine() -> String {
        var l = [Double](repeating: 0, count: 3)
        getloadavg(&l, 3)
        return l.map { String(format: "%.1f", $0) }.joined(separator: " ")
    }
}
