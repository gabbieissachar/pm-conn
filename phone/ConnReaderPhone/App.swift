// The iPhone reader app (decision NR4=b): the shared native reader (Sources/ConnReader, compiled into this app by tools/phone/build.sh)
// in a small SwiftUI app, on made-up conversations only. It never talks to a server: the conversations are written into the app's own
// folder at first launch by `FakeReaderData`. With the launch argument `--check` it runs the same steps as Conn's `--ui-check` for the
// native reader where the platform allows, writes one result line each and pictures into its Documents folder, and then `done`
// (tools/phone/sim-check.sh reads them from the simulator).
import SwiftUI
import UIKit

@main
struct ConnReaderPhoneApp: App {
    @StateObject private var store = PhoneStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                List(store.conversations, id: \.id) { e in
                    NavigationLink(value: e.id) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.pane ?? e.id).font(.headline)
                            Text("\(e.turns) turns").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .navigationTitle("Conversations")
                .navigationDestination(for: String.self) { id in
                    ReaderView(model: store.reader)
                        .navigationBarTitleDisplayMode(.inline)
                        .onAppear { store.reader.show(session: id) }
                }
            }
            // The check runs in a task of its own. The view's task is cancelled when `present()` takes this list away, and a cancelled task's `Task.sleep` returns at
            // once, so every wait of the check was empty and each step read the reader before UIKit had laid out what the step had just done.
            .task { await Task { await store.start() }.value }
            // What is open is written when the app leaves the screen (it is otherwise written a second after a change).
            .onChange(of: scenePhase) { _, phase in if phase != .active { store.reader.flushOpenState() } }
        }
    }
}

@MainActor final class PhoneStore: ObservableObject {
    @Published var conversations: [LiveIndex.Entry] = []
    let folder: URL
    let reader: ReaderModel
    nonisolated static let longID = "00000000-0000-4000-8000-00000000c3k0"
    /// The chrome turns again under an id of their own for the folds check, so what the earlier steps left open is not its state.
    nonisolated static let foldsID = "00000000-0000-4000-8000-0000000000f1"

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        folder = caches.appendingPathComponent("live")
        // What is open is remembered between launches. A check run keeps it in a domain of its own, emptied at its start, so a fold a
        // run left open is not open at the next one.
        let defaults: UserDefaults = {
            guard ProcessInfo.processInfo.arguments.contains("--check"), let d = UserDefaults(suiteName: "dev.local.conn.phone.check") else { return .standard }
            d.removePersistentDomain(forName: "dev.local.conn.phone.check")
            return d
        }()
        let files = FixtureDocuments()
        reader = ReaderModel(source: FixtureDocumentSource(FolderReaderSource(folder: folder), documents: files), cacheDir: caches.appendingPathComponent("turns"), openStore: DefaultsOpenStateStore(defaults: defaults))
        // The header's chevron (slice Q4) is remembered, as on the Mac. This app has no reader page, so the three tabs that open one are off.
        let headerKey = "conn.reader.native.headerOpen"
        reader.headerChoice = HeaderChoice(open: defaults.object(forKey: headerKey) as? Bool)
        reader.headerChoice.onChanged = { defaults.set($0, forKey: headerKey) }
        // The Documents view's choices (slice Q10) are remembered the same way.
        let documentsKey = "conn.reader.native.documents"
        reader.documentsChoice = DocumentsChoice(defaults.data(forKey: documentsKey).flatMap { try? JSONDecoder().decode(DocumentsChoice.Value.self, from: $0) } ?? DocumentsChoice.Value())
        reader.documentsChoice.onChanged = { defaults.set(try? JSONEncoder().encode($0), forKey: documentsKey) }
        // The made-up source keeps the pinned folders, so the stand-in writer hands it the one write that changes them.
        let pins: () -> FixtureReaderWriter = {
            FixtureReaderWriter { route, json in route == "folder-pins" ? files.changePins(json) : ReaderReply(status: 200, body: Data(#"{"status":"ok"}"#.utf8)) }
        }
        reader.writer = pins()
        // The writes switch is live here too (slice Q1): on unless the phone's own defaults say off, and the bar's Turn on builds the same stand-ins again. Nothing reaches a server.
        reader.writesMaker = { WritesKit(writer: pins(), sender: FixtureSender()) }
        reader.onWritesChanged = { defaults.set($0, forKey: Self.writesKey) }
        // The marks (C3) are kept in memory, seeded on the made-up marks conversation: the phone app never reaches a reader.
        reader.marks.backend = FakeReaderData.marksSeeded()
        reader.sheetFix.backend = FixtureSheetFlags()  // Q9: the Sheet button's marks, in memory too
        // A click on a session named in a reply shows that conversation here: the app's one reader (slice C5).
        reader.onOpenSession = { [weak reader] id in reader?.show(session: id) }
        // The message bar sends to a stand-in that sends nothing: this app talks to no server and no pane (slice D1).
        reader.bar = MessageBarModel(drafts: DraftStore(storage: DefaultsDraftStorage()), sender: FixtureSender())
        // The answer sheet's picks are kept in the app's preferences, apart from the bar's drafts (slice D4).
        reader.answerSheet.useStorage(SheetPickStorage(defaults: defaults))
        if defaults.object(forKey: Self.writesKey) as? Bool == false { reader.setWrites(false, saving: false) }
    }

    /// The saved writes switch (the phone's own defaults; the Mac's key, so a person who knows one knows the other).
    nonisolated static let writesKey = "conn.reader.native.writes"

    var turns: Int { Int(ProcessInfo.processInfo.environment["CONN_PHONE_TURNS"] ?? "") ?? 3009 }

    func writeData(_ long: [[String: Any]]) throws {
        // The made-up conversations every launch has (`FakeReaderData.fixtureConversations`), then this app's own long one.
        try FakeReaderData.write(FakeReaderData.fixtureConversations.map { $0() } + [.init(id: Self.foldsID, pane: "Folds", exchanges: FakeReaderData.chromeExchanges(id: Self.foldsID)), FakeReaderData.wakesConversation(), .init(id: Self.longID, pane: "Long conversation", exchanges: long)], to: folder, machines: FakeReaderData.fixtureMachines())
    }

    func start() async {
        let n = turns
        if !FileManager.default.fileExists(atPath: folder.appendingPathComponent("index.json").path) {
            let long = await Task.detached { FakeReaderData.tablesNeverFold(FakeReaderData.exchanges(id: PhoneStore.longID, turns: n, seed: 7)) }.value
            try? writeData(long)
        }
        conversations = (try? await FolderReaderSource(folder: folder).index().conversations) ?? []
        if ProcessInfo.processInfo.arguments.contains("--check") { await PhoneCheck(store: self).run() }
    }
}

/// The check: the reader in the app's window, the same steps as Conn's NativeReaderCheck where they apply.
@MainActor struct PhoneCheck {
    let store: PhoneStore
    var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    func line(_ s: String) {
        let url = docs.appendingPathComponent("check.txt")
        let data = Data((s + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() } else { try? data.write(to: url) }
        print(s)
    }
    func report(_ name: String, _ ok: Bool, _ detail: String) { line("\(ok ? "PASS" : "FAIL") \(name) \(detail)") }
    func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
    func until(_ timeout: Double, _ done: () -> Bool) async { let t = Date(); while !done() && Date().timeIntervalSince(t) < timeout { await wait(0.05) } }
    func ms(_ s: Double?) -> String { s.map { String(format: "%.0f ms", $0 * 1000) } ?? "none" }

    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return r == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    func shot(_ name: String) {
        guard let w = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        let img = UIGraphicsImageRenderer(bounds: w.bounds).image { _ in w.drawHierarchy(in: w.bounds, afterScreenUpdates: true) }
        try? img.pngData()?.write(to: docs.appendingPathComponent(name + ".png"))
    }

    /// Shows the reader full screen in the key window (the list's navigation is for a person).
    func present() {
        guard let w = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        let host = UIHostingController(rootView: ReaderView(model: store.reader))
        w.rootViewController = host
    }

    /// The step groups, in order, are declared in `Checks/Groups.swift`: a slice adds a file `Checks/<Slice>.swift` with an extension of
    /// `PhoneCheck` holding its steps, and one line there. This file keeps the set-up, the report helpers and the first groups.
    func run() async {
        for f in ["check.txt", "done"] { try? FileManager.default.removeItem(at: docs.appendingPathComponent(f)) }
        line("INFO turns=\(store.turns) memory=\(Int(Self.footprintMB())) MB")
        present()
        let waitStart = Date()
        await wait(1)
        let waited = Date().timeIntervalSince(waitStart)
        report("the check's waits wait: its task is not cancelled when the reader replaces the list", !Task.isCancelled && waited > 0.9, "waited \(ms(waited)) of 1000 ms")
        for group in Self.groups { await group.steps(self)() }
        line("INFO idle memory=\(Int(Self.footprintMB())) MB")
        try? Data().write(to: docs.appendingPathComponent("done"))
    }

    /// The shapes: a table placed over the text, find inside it, copy as tab-separated rows.
    func readingSteps() async {
        let r = store.reader, c = r.controller
        r.show(session: FakeReaderData.fixtureSessions[0])
        await until(15) { r.phase == .ready && r.whole }
        // The wide table's reply is longer than 90 words: it is clipped by height, inside its table, until it is opened.
        let clipped = !c.storage.string.contains("After the table.")
        r.toggle("reply", atTurn: 0)
        c.settle()
        report("a long reply with a table is clipped by height and whole once it opens", clipped && c.storage.string.contains("After the table.") && c.tableCount == 1, "clipped=\(clipped) openTables=\(c.tableCount)")
        c.scrollToTable(0); c.settle(); await wait(0.6); c.settle()
        report("the shapes conversation opens and its table is placed by a pooled host", r.turnCount == 5 && c.placedTables == 1 && TablePool.made >= 1, "turns=\(r.turnCount) placed=\(c.placedTables) made=\(TablePool.made) textKit2=\(c.isTextKit2)")
        shot("phone-shapes-table")
        let hits = c.search(FakeReaderData.tableWord)
        if let h = hits.first { c.show(h) }
        await wait(0.6)
        let cur = c.tableFindCurrent()
        report("find reaches a word inside a table", hits.count == 1 && cur?.row == 6 && cur?.col == 13, "hits=\(hits.count) current=\(cur.map { "row \($0.row) col \($0.col)" } ?? "none")")
        shot("phone-find-in-table")
        c.clearHighlights()
        let copy = c.copyText(c.range(ofTurns: 0, through: 0))
        let header = copy.components(separatedBy: "\n").first { $0.hasPrefix("Col 1 ") } ?? ""
        report("copy across a table gives tab-separated rows", header.components(separatedBy: "\t").count == 14 && !copy.contains("\u{FFFC}"), "chars=\(copy.count) headerCells=\(header.components(separatedBy: "\t").count)")
    }

    /// The turn chrome: a fold opens in place, tags, a code box with Copy, steps, links, pictures.
    func chromeSteps() async {
        let r = store.reader, c = r.controller
        let chrome = FakeReaderData.chromeSession
        func cu(_ n: Int) -> String { FakeReaderData.uid(chrome, n) }
        func click(_ link: String, turn n: Int, index: Int = 0) -> Bool {
            guard let at = c.offset(ofLink: link, inTurn: cu(n), index: index) else { return false }
            return c.activate(link: link, atOffset: at)
        }
        r.show(session: chrome)
        await until(15) { r.phase == .ready && r.whole && r.session == chrome && r.turnCount == 13 }
        c.settle(); await wait(0.5)
        let folded0 = c.turnText(cu(0))
        report("the chrome conversation clips a long reply by height, with its word count", r.turnCount == 13 && folded0.contains("alpha1 ") && !folded0.contains("The end of the long reply.") && folded0.contains("Show full reply ("), "turn0 chars=\(folded0.count)")
        shot("phone-chrome-top")
        // A fold is clicked in the window, so the turn is on screen: its top line stays where it was, and what is below it moves down.
        c.scrollToTurn(uid: cu(0)); c.settle(); await wait(0.5); c.settle()
        let foldTop0 = c.turnTop(uid: cu(0)) ?? .nan, foldTop1 = c.turnTop(uid: cu(1)) ?? .nan, folded = c.length
        let opened = click("conn-reader:toggle?k=reply", turn: 0)
        c.settle(); await wait(0.4); c.settle()
        let foldTop0After = c.turnTop(uid: cu(0)) ?? .nan, foldTop1After = c.turnTop(uid: cu(1)) ?? .nan
        report("opening a fold in the window keeps its top line still and moves what is below it down", opened && c.length > folded && c.turnText(cu(0)).contains("The end of the long reply.") && abs(foldTop0After - foldTop0) < 1 && foldTop1After > foldTop1 + 20,
               "grew \(c.length - folded) chars; turn 0's top \(Int(foldTop0)) to \(Int(foldTop0After)) pt; turn 1's top \(Int(foldTop1)) to \(Int(foldTop1After)) pt")
        c.scrollToTurn(uid: cu(0)); c.settle(); await wait(0.5); c.settle()
        shot("phone-chrome-open")
        c.onCopyCode = nil
        let copyAt = click("conn-reader:copy", turn: 0)
        let copied = UIPasteboard.general.string ?? ""
        report("a code box is drawn by the box fragment and its Copy puts exactly its code on the pasteboard", copyAt && copied == FakeReaderData.chromeCode && c.boxFragmentCount() >= 3, "boxFragments=\(c.boxFragmentCount()) copied=\(copied == FakeReaderData.chromeCode ? "exact" : "different")")
        _ = click("conn-reader:toggle?k=reply", turn: 0); c.settle()
        report("folding again gives the folded text back", c.length == folded, "length \(folded) to \(c.length)")
        let tagsOK = c.turnText(cu(1)).hasPrefix("You") && ["Needs you": 1, "Answered": 2, "Asked": 3, "No reply": 5, "Answered below": 6].allSatisfy { c.turnText(cu($0.value)).prefix(400).contains($0.key) }
        report("the header carries its tags, and a long open ask with nothing to list folds like any reply, with no box", tagsOK && c.turnText(cu(1)).contains("Show full reply (") && c.askBoxFragmentCount() == 0, "tags=\(tagsOK)")
        c.scrollToTurn(uid: cu(1)); c.settle(); await wait(0.4)
        shot("phone-chrome-tags")
        let t9 = c.turnText(cu(9))
        _ = click("conn-reader:toggle?k=run:0", turn: 9)
        let t9open = c.turnText(cu(9))
        report("a run of steps is one folded row that opens to its steps, and a long message folds",
               t9.contains("\u{25B6}\u{FE0E} 7 steps · 1 failed") && !t9.contains("grep -rn") && t9.contains("Show full message (") && t9open.components(separatedBy: "Ran\tgrep -rn").count - 1 == 7, "closed chars=\(t9.count) open chars=\(t9open.count)")
        c.scrollToTurn(uid: cu(9)); c.settle(); await wait(0.4)
        shot("phone-chrome-steps")
        // The step sheet (the owner's answer Q3): a click on a step row opens it as a bottom sheet; its output is fetched and shown as its last lines.
        _ = click("conn-reader:toggle?k=run:7", turn: 9)
        let stepOpened = click("conn-reader:step?i=0", turn: 9)
        await until(10) { if case .ready = r.stepOutputs { return true }; return false }
        await wait(0.6)
        var firstOutput = ""
        if case .code(let text, _)? = r.sheetContent?.output.first { firstOutput = text }
        report("a click on a step row opens its sheet with the command and the last lines of its output", stepOpened && r.sheet?.index == 0 && r.sheetContent?.command?.original == "cd /r && grep -rn column Sources/ | head -20; echo done" && firstOutput.hasPrefix("match 29") && r.sheetContent?.output.contains(.showAll(total: 40)) == true,
               "position=\(r.sheetContent?.position ?? "-") outputLines=\(firstOutput.components(separatedBy: "\n").count)")
        shot("phone-step-sheet")
        r.openStep(3, atTurn: c.uids.firstIndex(of: cu(9)) ?? 0)
        await wait(0.6)
        var failedOutput = ""
        if case .code(let text, let bad)? = r.sheetContent?.output.first, bad { failedOutput = text }
        report("a failed step's sheet shows its output in red", r.sheetContent?.failed == true && failedOutput.hasSuffix("got 2"), "failedLines=\(failedOutput.components(separatedBy: "\n").count)")
        shot("phone-step-sheet-failed")
        r.openStep(7, atTurn: c.uids.firstIndex(of: cu(9)) ?? 0)
        await wait(0.6)
        shot("phone-step-sheet-diff")
        r.closeStep()
        report("Close takes the sheet away", r.sheet == nil, "sheet=\(r.sheet == nil ? "closed" : "open")")

        // The phone has no Editor: a markdown path stays plain text there. A web link and the pictures are as on the Mac.
        let t8 = c.turnText(cu(8)), t11 = c.turnText(cu(11))
        report("a markdown path is plain text on the phone, a web link stays a link, a picture is its description",
               t8.contains(FakeReaderData.chromePath) && c.linkCount(prefix: "conn-reader:file", inTurn: cu(8)) == 0 && c.offset(ofLink: "https://example.com/notes", inTurn: cu(11)) != nil && !t11.contains("Picture") && !t11.contains("[image:"),
               "fileLinks=\(c.linkCount(prefix: "conn-reader:file", inTurn: cu(8)))")
        c.scrollToTurn(uid: cu(8)); c.settle(); await wait(0.4)
        shot("phone-chrome-code")
    }

    /// The long conversation: cold, then warm; a sweep through its tables; the live turns.
    func longSteps() async {
        let r = store.reader, c = r.controller
        // The long conversation: cold, then warm.
        let m0 = Self.footprintMB()
        let writes = r.cacheWrites
        r.show(session: PhoneStore.longID)
        await until(180) { r.phase == .ready && r.whole && r.turnCount == store.turns }
        let cold = r.stats
        report("a never-opened long conversation shows its newest turns first, then every turn", r.turnCount == store.turns && cold.wholePaint != nil,
               "first=\(ms(cold.firstPaint)) whole=\(ms(cold.wholePaint)) built=\(cold.built) tables=\(c.tableCount) memory \(Int(m0)) to \(Int(Self.footprintMB())) MB")
        shot("phone-long-newest")
        // This conversation's own cache file, not the writes counter: another conversation's write finishing late must not end the wait early.
        let longCacheFile = r.cacheDir?.appendingPathComponent("\(PhoneStore.longID).turns")
        await until(60) { longCacheFile.map { FileManager.default.fileExists(atPath: $0.path) } ?? (r.cacheWrites > writes) }
        r.reload()
        await until(60) { r.phase == .ready && r.whole && r.turnCount == store.turns }
        let warm = r.stats
        report("from the build cache the whole conversation opens", warm.cached == store.turns && warm.built == 0, "whole=\(ms(warm.wholePaint)) first=\(ms(warm.firstPaint)) cached=\(warm.cached)")

        // A sweep through every table: placed when scrolled to, few hosts, memory bounded.
        let made0 = TablePool.made
        let s0 = Self.footprintMB()
        var peak = s0, placedAll = 0
        var undrawn: [String] = []
        for i in 0..<c.tableCount {
            autoreleasepool { c.scrollToTable(i); c.settle() }
            await wait(0.001)
            if c.tableIsDrawn(i) { placedAll += 1 } else if undrawn.count < 8 { undrawn.append("\(i):\(c.tableInViewport(i) ? "in" : "out")@\(Int(c.scrollY))") }
            if i % 100 == 0 { peak = max(peak, Self.footprintMB()) }
        }
        peak = max(peak, Self.footprintMB())
        report("a sweep through every table keeps a few pooled hosts", placedAll == c.tableCount && TablePool.made - made0 <= 8,
               "tables=\(c.tableCount) placedWhenScrolledTo=\(placedAll) notPlaced=\(undrawn.joined(separator: ",")) hostsMade=\(TablePool.made - made0) memory \(Int(s0)) to peak \(Int(peak)) MB")

        // Live: a turn while scrolled up (no jump), then at the end (followed), timing the follow.
        var long = FakeReaderData.tablesNeverFold(FakeReaderData.exchanges(id: PhoneStore.longID, turns: store.turns, seed: 7))
        let watched = FakeReaderData.uid(PhoneStore.longID, store.turns / 2)
        c.scrollToTurn(uid: watched); c.settle(); await wait(0.5)
        let top0 = c.turnTop(uid: watched) ?? .nan
        long += FakeReaderData.exchanges(id: PhoneStore.longID, turns: 1, seed: 99, from: store.turns)
        try? store.writeData(long)
        // The view's own 2-second poll may be the one that takes the turn: wait for it either way.
        await r.pollOnce(); await until(10) { r.turnCount == store.turns + 1 }; c.settle(); await wait(0.5)
        let top1 = c.turnTop(uid: watched) ?? .nan
        report("a new turn while scrolled up appends with no jump", r.turnCount == store.turns + 1 && abs(top1 - top0) < 1, "turns=\(r.turnCount) top \(Int(top0)) to \(Int(top1)) pt")
        c.scrollToBottom(); c.settle(); await wait(0.5)
        long += FakeReaderData.exchanges(id: PhoneStore.longID, turns: 1, seed: 98, from: store.turns + 1)
        try? store.writeData(long)
        let t0 = Date()
        await r.pollOnce()
        await until(10) { r.turnCount == store.turns + 2 }
        let applied = Date().timeIntervalSince(t0)
        c.settle(); await wait(0.5)
        report("a new turn at the end is followed", r.turnCount == store.turns + 2 && c.visibleTurns()?.contains(store.turns + 1) == true,
               "visible=\(c.visibleTurns().map { "\($0.lowerBound)...\($0.upperBound)" } ?? "none") poll+apply+follow=\(ms(applied))")
        // The follow above is read by character places; this reads what is drawn, so a window left below the last line (blank) fails.
        let end = c.endInWindow
        report("after the follow the last line of the text is in the window", end.map { $0 > 0 && $0 <= c.viewportHeight + 1 } == true,
               "end=\(end.map { "\(Int($0))" } ?? "not drawn") window=\(Int(c.viewportHeight)) scroll=\(Int(c.scrollY)) document=\(Int(c.documentHeight)) pt")
        shot("phone-long-end")

        // Right after a follow, TextKit still holds older places above the window. A fold opened on the newest reply read its place from them and threw the window two turns up.
        // The line at the window's top is read, not where the newest turn starts: that can be above the window, in text never laid out, where its place is only a guess.
        let newest = c.turnCount - 1, uid = c.uids[newest]
        let line = c.offset(atY: c.scrollY + 1) ?? 0, short = c.turnText(uid).count
        let before = c.y(ofOffset: line) - c.scrollY
        r.toggle("reply", atTurn: newest); c.settle(); await wait(0.5)
        let still = c.offset(atY: c.scrollY + 1) == line
        let after = c.y(ofOffset: line) - c.scrollY, opened = c.turnText(uid).count > short
        report("a fold opened on the newest reply after a follow stays where it is", opened && !c.followsEnd && still && abs(after - before) < 1 && c.visibleTurns()?.contains(newest) == true,
               "opened=\(opened) following=\(c.followsEnd) topLineStill=\(still) at \(Int(before)) to \(Int(after)) pt visible=\(c.visibleTurns().map { "\($0.lowerBound)...\($0.upperBound)" } ?? "none") scroll=\(Int(c.scrollY)) document=\(Int(c.documentHeight))")
        shot("phone-long-fold")
        r.toggle("reply", atTurn: newest); c.settle(); await wait(0.5)
    }
}
