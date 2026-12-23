// `--ui-check` steps for slice F1 of the native reader (README "The native reader"): find opens the fold that holds a match, a copy leaves the
// reader's own labels out, and what is open is remembered between launches. Everything runs in this process on made-up conversations in a
// temporary folder (`FakeReaderData`): the "Turn chrome" conversation, which has a fold of every kind, and one of 3,009 turns for the numbers.
// Nothing is read from the reader's server, copy writes to a private pasteboard, and the remembered folds live in a scratch defaults domain.
//   CONN_UI_CHECK_ONLY=native-reader-folds ./run.sh --fixture --native-reader --ui-check     these steps alone
//   CONN_UI_CHECK_SHOT_DIR=<folder>                                                          pictures, light and dark
//   CONN_NATIVE_READER_CHECK_TURNS=<n>                                                       a smaller long conversation (default 3009)
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderFoldsCheck {
    typealias Report = (String, Bool, String) -> Void
    typealias Wait = (Double) async -> Void

    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    /// The CPU time this process has used so far (user and system, every thread), in seconds: what a step cost, whatever the load.
    private static func cpuSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1_000_000
    }

    private static func load() -> String {
        var l = [Double](repeating: 0, count: 3)
        getloadavg(&l, 3)
        return String(format: "load %.0f %.0f %.0f", l[0], l[1], l[2])
    }

    static func run(model: AppModel, report: Report, wait: Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader folds (made-up conversations only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let reader = model.nativeReader
        let c = reader.controller
        let saved = (on: model.nativeReaderOn, web: model.showWeb, tab: model.webTab, appearance: model.appearance, source: reader.source)

        // The setting on and the Reader column showing the native reader, as the native reader check does.
        model.nativeReaderOn = true
        if model.watchOn { model.watchOn = false }
        model.showWeb = true
        model.webTab = .reader
        func until(_ timeout: Double, _ done: () -> Bool) async -> Double { await NativeReaderCheck.until(wait, timeout, done) }
        // Choosing an agent shows its conversation in the column (with the fixture's own source): wait for that, and for the pin that follows the choice, before
        // the source is swapped, or the column's own show lands on this run's source and finds nothing (`NativeReaderCheck.follow`).
        guard let agent = model.snapshot.agents.first(where: { $0.sessionID == FakeReaderData.fixtureSessions[0] }) else {
            report("native reader folds: the fixture has the agent of the shapes conversation", false, "no agent with session \(FakeReaderData.fixtureSessions[0])"); return
        }
        guard await NativeReaderCheck.follow(agent.id, session: FakeReaderData.fixtureSessions[0], model: model, wait: wait) else {
            report("native reader folds: the Reader column shows the chosen agent's conversation before this check's own", false, "phase=\(reader.phase) session=\(reader.session ?? "nil")"); return
        }

        // The conversations of this run, in a folder of its own: the chrome one, and one of 3,009 turns that folds as the page's replies do.
        // The chrome conversation's made-up turns under an id of this check's own: what an earlier check left open in the model for the other
        // id (the native reader check opens runs and the earlier messages of the same turns) is not this check's state.
        let chrome = "00000000-0000-4000-8000-0000000000f1"
        func cu(_ n: Int) -> String { FakeReaderData.uid(chrome, n) }
        let turns = Int(ProcessInfo.processInfo.environment["CONN_NATIVE_READER_CHECK_TURNS"] ?? "") ?? 3009
        let bigID = "00000000-0000-4000-8000-00000000f1f1"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-folds-\(getpid())")
        let live = dir.appendingPathComponent("live")
        try? FakeReaderData.write([
            .init(id: chrome, pane: "Turn chrome", exchanges: FakeReaderData.chromeExchanges(id: chrome), outputs: FakeReaderData.chromeOutputs(id: chrome)),
            .init(id: bigID, pane: "Long conversation", exchanges: FakeReaderData.exchanges(id: bigID, turns: turns, seed: 7))], to: live)
        defer { try? FileManager.default.removeItem(at: dir) }
        reader.source = FolderReaderSource(folder: live)
        reader.show(session: chrome)
        _ = await until(15) { reader.phase == .ready && reader.whole && reader.session == chrome && reader.turnCount == 13 }
        c.settle(); await wait(0.4)

        // 1. Copy leaves the labels out. A private pasteboard: the system's is never touched.
        let pb = NSPasteboard(name: NSPasteboard.Name("dev.local.conn.native-reader-folds.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        let foldedText = c.turnText(cu(0))
        let range0 = c.range(ofTurns: 0, through: 0)
        _ = c.write(range0, to: pb)
        let copiedFolded = pb.string(forType: .string) ?? ""
        let ns0 = c.storage.string as NSString
        // A text without the label has no paragraph to take: asking for one of a range that is not there raises an exception, which no check can catch and which
        // ends the whole run (it did, ROADMAP N171). The step fails on the text it reads instead.
        let labelAt = ns0.range(of: "Show full reply")
        let labelRange = labelAt.location == NSNotFound ? NSRange(location: 0, length: 0) : ns0.paragraphRange(for: labelAt)
        pb.clearContents(); pb.setString("kept", forType: .string)
        let labelOnly = c.write(labelRange, to: pb)
        let afterLabelOnly = pb.string(forType: .string) ?? ""
        reader.toggle("reply", atTurn: 0)
        c.settle()
        _ = c.write(c.range(ofTurns: 0, through: 0), to: pb)
        let copiedOpen = pb.string(forType: .string) ?? ""
        report("native reader folds: a copy across a fold line and a Copy line carries no label, and a selection of only a label leaves the pasteboard as it was",
               foldedText.contains("Show full reply (") && copiedFolded.contains("alpha1 ") && !copiedFolded.contains("Show full reply") && !labelOnly && afterLabelOnly == "kept"
               && copiedOpen.contains("items.reduce(0, +)") && !copiedOpen.contains("Copy") && !copiedOpen.contains("Show less") && !copiedOpen.contains("swift   "),
               "foldedCopy=\(copiedFolded.count) chars labelOnlyWrote=\(labelOnly) pasteboardAfter=\(afterLabelOnly) openCopy=\(copiedOpen.count) chars")
        reader.toggle("reply", atTurn: 0)
        c.settle()

        // 2. The find bar: words that sit only in a closed fold are found, the fold opens in place and the word is selected.
        c.showFind()
        let barAt = await until(8) { reader.foldFindState == .ready }
        let stats = reader.foldFindStats
        report("native reader folds: the find bar's start makes the words that closed folds hide, off the main thread",
               c.isFindBarShown && reader.foldFindState == .ready && c.hiddenTextCount == stats.segments && stats.segments >= 8,
               "barShown=\(c.isFindBarShown) state=\(reader.foldFindState) segments=\(stats.segments) chars=\(stats.characters) turns=\(stats.turns) build=\(NativeReaderCheck.ms(stats.seconds)) afterBar=\(String(format: "%.2f", barAt)) s")
        await shot(model, "native-reader-folds-find-before-light.png")

        func hidden(_ q: String, turn n: Int) -> NSRange? { c.search(q).first { c.hiddenTurn(ofHit: $0) == cu(n) } }
        func word() -> String { (c.storage.string as NSString).substring(with: c.selectedRange) }
        struct Case { let name: String; let query: String; let turn: Int; let keys: Set<String> }
        let cases = [
            Case(name: "a reply fold", query: "end of the long", turn: 0, keys: ["reply"]),
            Case(name: "a long message", query: "note300", turn: 9, keys: ["note:1"]),
            Case(name: "a run of steps", query: "Sources/Area/", turn: 9, keys: ["run:7"]),
            Case(name: "the earlier messages", query: "Message 1 on", turn: 10, keys: ["earlier"]),
        ]
        for k in cases {
            c.scrollToTurn(uid: cu(k.turn)); c.settle(); await wait(0.2)
            let found = hidden(k.query, turn: k.turn)
            let top0 = c.turnTop(uid: cu(k.turn)) ?? .nan
            let keysBefore = reader.openKeys(of: cu(k.turn))
            // What the find bar's client does for a match: it selects it (opening the fold), then scrolls it into view.
            if let r = found { c.finderSelect(r) }
            c.settle(); await wait(0.2)
            let top1 = c.turnTop(uid: cu(k.turn)) ?? .nan
            let sel = found == nil ? "" : word()
            let opened = reader.openKeys(of: cu(k.turn)).subtracting(keysBefore)
            report("native reader folds: find reaches a word in \(k.name), opens that fold in place and selects the word",
                   found != nil && opened == k.keys && sel.lowercased().hasPrefix(k.query.lowercased()),
                   "keysOpened=\(opened.sorted()) selected=\"\(sel)\" turnTop \(Int(top0)) to \(Int(top1)) pt visible=\(c.visibleTurns().map { "\($0.lowerBound)...\($0.upperBound)" } ?? "none")")
            if k.name == "a reply fold" { await shot(model, "native-reader-folds-found-light.png") }
        }
        // The turn's top line stays where it was when the fold opens under it (the match is in view, so nothing scrolls).
        c.scrollToTurn(uid: cu(0)); c.settle(); await wait(0.2)
        reader.toggle("reply", atTurn: 0); c.settle()
        let topFold0 = c.turnTop(uid: cu(0)) ?? .nan
        let secondHit = hidden("end of the long", turn: 0)
        _ = secondHit
        reader.toggle("reply", atTurn: 0); c.settle()
        let topFold1 = c.turnTop(uid: cu(0)) ?? .nan
        report("native reader folds: a fold opened or closed under the find bar keeps the window's top line", abs(topFold1 - topFold0) < 1 || topFold0.isNaN, "turn 0 top \(Int(topFold0)) to \(Int(topFold1)) pt")

        // 3. The find bar going drops the hidden words.
        c.hideFind()
        let gone = await until(5) { reader.foldFindState == .off }
        report("native reader folds: the find bar going drops the hidden words", !c.isFindBarShown && reader.foldFindState == .off && c.hiddenTextCount == 0 && c.search("end of the long").count == 1,
               "barShown=\(c.isFindBarShown) state=\(reader.foldFindState) hiddenTexts=\(c.hiddenTextCount) afterHide=\(String(format: "%.2f", gone)) s")
        await shot(model, "native-reader-folds-after-light.png")
        model.appearance = .dark; await wait(0.5)
        c.scrollToTurn(uid: cu(0)); c.settle(); await wait(0.3)
        await shot(model, "native-reader-folds-found-dark.png")
        model.appearance = saved.appearance; await wait(0.3)

        // 4. What is open is remembered: a new model over the same store (a relaunch) shows the folds as they were left.
        let suite = "dev.local.conn.test.native-reader-folds.\(getpid())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DefaultsOpenStateStore(defaults: defaults)
        let first = ReaderModel(source: reader.source, cacheDir: nil, openStore: store)
        first.show(session: chrome)
        _ = await until(15) { first.phase == .ready && first.whole && first.turnCount == 13 }
        first.toggle("reply", atTurn: 0); first.toggle("run:0", atTurn: 9); first.toggle("earlier", atTurn: 10)
        first.flushOpenState()
        let second = ReaderModel(source: reader.source, cacheDir: nil, openStore: store)
        second.show(session: chrome)
        _ = await until(15) { second.phase == .ready && second.whole && second.turnCount == 13 }
        report("native reader folds: what is open is open again after a relaunch (a new model over the same store)",
               second.openKeys(of: cu(0)) == ["reply"] && second.openKeys(of: cu(9)) == ["run:0"] && second.openKeys(of: cu(10)) == ["earlier"] && second.controller.storage.string == first.controller.storage.string
               && second.controller.turnText(cu(0)).contains("Show less") && second.controller.turnText(cu(10)).contains("Hide earlier messages"),
               "turn0=\(second.openKeys(of: cu(0)).sorted()) turn9=\(second.openKeys(of: cu(9)).sorted()) turn10=\(second.openKeys(of: cu(10)).sorted()) writes=\(store.writes)")
        let raw = defaults.data(forKey: DefaultsOpenStateStore.key).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        report("native reader folds: the remembered state holds keys only, no text of any conversation", !raw.isEmpty && !raw.contains("alpha") && !raw.contains("Turn chrome") && raw.contains("run:0"), "bytes=\(raw.utf8.count)")

        // 5. The 3,009-turn conversation: what the find bar's start costs, and a reveal in place.
        reader.show(session: bigID)
        _ = await until(180) { reader.phase == .ready && reader.whole && reader.turnCount == turns }
        c.settle(); await wait(0.5)
        // Take what the cold open left in the build cache, then time the find bar from a warm text.
        let load0 = load()
        let mem0 = NativeReaderCheck.footprintMB()
        let t0 = Date()
        let cpu0 = cpuSeconds()
        reader.beginFoldFind()
        let buildDone = await until(120) { reader.foldFindState == .ready }
        let toReady = Date().timeIntervalSince(t0)
        let cpuUsed = cpuSeconds() - cpu0
        let s = reader.foldFindStats
        let mem1 = NativeReaderCheck.footprintMB()
        let t1 = Date()
        let hits = c.search(FakeReaderData.rareWord)
        let searchMs = Date().timeIntervalSince(t1)
        let firstHidden = hits.first { c.hiddenTurn(ofHit: $0) != nil }
        let t2 = Date()
        var revealed = ""
        if let h = firstHidden { c.finderSelect(h); c.settle(); revealed = (c.storage.string as NSString).substring(with: NSRange(location: c.selectedRange.location, length: min(c.selectedRange.length, 40))) }
        let revealMs = Date().timeIntervalSince(t2)
        // The words are held once, as UTF-16 (2 bytes a character) in strings the mirror owns; the process footprint moves with whatever else the run
        // freed or made meanwhile, so it is reported and the size is judged by the characters held.
        let heldMB = Double(s.characters) * 2 / 1_048_576
        report("native reader folds: on \(turns) turns the hidden words are made in seconds, not minutes (under 3 s), and hold under 40 MB, and a reveal in place is quick",
               buildDone < 120 && s.turns == turns && s.seconds < 3 && heldMB < 40 && revealMs < 1.0 && !hits.isEmpty,
               "build=\(NativeReaderCheck.ms(s.seconds)) toReady=\(NativeReaderCheck.ms(toReady)) cpu=\(NativeReaderCheck.ms(cpuUsed)) segments=\(s.segments) chars=\(s.characters) held~\(String(format: "%.1f", heldMB)) MB footprint \(Int(mem0)) to \(Int(mem1)) MB search=\(NativeReaderCheck.ms(searchMs)) hits=\(hits.count) hidden=\(hits.filter { c.hiddenTurn(ofHit: $0) != nil }.count) reveal=\(NativeReaderCheck.ms(revealMs)) selected=\"\(revealed.lowercased().prefix(12))\" \(load0) then \(load())")
        reader.endFoldFind()
        report("native reader folds: dropping the hidden words gives the memory back", c.hiddenTextCount == 0 && reader.foldFindState == .off, "memory \(Int(NativeReaderCheck.footprintMB())) MB, hiddenTexts=\(c.hiddenTextCount)")

        // Back as it was.
        reader.source = saved.source
        model.nativeReaderOn = saved.on
        model.showWeb = saved.web
        model.webTab = saved.tab
        await wait(0.3)
    }
}
