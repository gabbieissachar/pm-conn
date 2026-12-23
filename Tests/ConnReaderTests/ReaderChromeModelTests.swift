import Testing
import Foundation
@testable import ConnReader

/// The folds and clicks of slice B in the model and the controller: a fold opens one turn in place, stays open across live updates and
/// reloads, never reaches the build cache, and a click on the reader's own links lands where it should. No window: the text and its mirror.
@Suite("Native reader: folds and clicks", .serialized) @MainActor struct ReaderChromeModelTests {
    func words(_ n: Int, _ prefix: String = "w") -> String { (1...n).map { "\(prefix)\($0)" }.joined(separator: " ") }
    func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain(done, sourceLocation: sourceLocation)
    }
    func table(_ n: Int) -> String { "| a | b |\n|---|---|\n| t\(n)x needle | t\(n)y |" }

    /// A conversation with a long reply at turn 10 (with a code box and a table after the fold), a table turn before it and one after it.
    func exchanges() -> [[String: Any]] {
        var ex = FakeReaderData.exchanges(id: "chrome", turns: 30, seed: 4)
        ex[5]["reply"] = "Before.\n\n" + table(5)
        ex[10]["reply"] = words(400, "long") + "\n\n```sh\nls -la\ncat file\n```\n\n" + table(10) + "\n\nlast words"
        ex[10]["reply_words"] = nil
        ex[10]["verdict"] = "none"
        ex[10]["steps"] = (0..<12).map { ["k": "ran", "s": "cmd \($0)", "o": 0] }
        ex[10]["narration"] = []
        ex[15]["reply"] = "After.\n\n" + table(15)
        return ex
    }
    func open(_ ex: [[String: Any]], cache: URL? = nil) async throws -> (ReaderModel, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-chrome-\(UUID().uuidString)")
        try FakeReaderData.write([.init(id: "chrome", pane: "Chrome", exchanges: ex)], to: dir)
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: cache)
        m.show(session: "chrome")
        try await until { m.phase == .ready && m.whole }
        return (m, dir)
    }
    func decode(_ ex: [[String: Any]]) throws -> LiveConversation { try LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": "chrome", "exchanges": ex])) }
    func uid(_ n: Int) -> String { FakeReaderData.uid("chrome", n) }

    @Test func aFoldOpensOneTurnInPlaceAndFoldsBackToTheSameText() async throws {
        let ex = exchanges()
        let (m, _) = try await open(ex)
        let c = m.controller
        let folded = c.storage.string
        let tables0 = c.tableCount
        #expect(!folded.contains("long400") && folded.contains("Show full reply ("))
        let startsBefore = c.turnStarts
        m.toggle("reply", atTurn: 10)
        #expect(m.openKeys(of: uid(10)) == ["reply"])
        #expect(c.storage.string.contains("long400") && c.storage.string.contains("Show less") && c.storage.string.contains("ls -la"))
        #expect(c.uids.count == 30 && c.tableCount == tables0 + 1, "the table after the fold is a table now")
        // Everything after the turn moved by the same amount, and the turns before it did not move.
        let delta = c.turnStarts[11] - startsBefore[11]
        #expect(delta > 0 && c.turnStarts[10] == startsBefore[10] && (0..<10).allSatisfy { c.turnStarts[$0] == startsBefore[$0] })
        #expect((11..<30).allSatisfy { c.turnStarts[$0] - startsBefore[$0] == delta } && c.length == folded.utf16.count + delta)
        // The text, the starts and the mirror are what a fresh assembly of the same turns gives.
        let conv = try decode(ex)
        let fresh = Assembler.assemble(conv.turns.map { TurnTextMaker.make($0, open: $0.uid == uid(10) ? ["reply"] : []) })
        #expect(c.storage.string == fresh.text.string && c.turnStarts == fresh.starts)
        #expect(c.mirror.offsets == fresh.mirror.offsets && c.mirror.starts == fresh.mirror.starts && c.mirror.storageLength == fresh.mirror.storageLength)
        let ns = c.storage.string as NSString
        #expect(c.mirror.search("needle", in: ns) == fresh.mirror.search("needle", in: fresh.text.string as NSString))
        // Folding again gives the folded text back, character for character.
        m.toggle("reply", atTurn: 10)
        #expect(c.storage.string == folded && c.turnStarts == startsBefore && c.tableCount == tables0 && m.openKeys(of: uid(10)).isEmpty)
    }

    @Test func aRunOpensToTenRowsThenAllAndClosingItClosesTheRest() async throws {
        let (m, _) = try await open(exchanges())
        let c = m.controller
        m.toggle("run:0", atTurn: 10)
        #expect(c.storage.string.contains("cmd 9") && !c.storage.string.contains("cmd 10") && c.storage.string.contains("2 more steps"))
        m.toggle("run:0:all", atTurn: 10)
        #expect(c.storage.string.contains("cmd 11") && !c.storage.string.contains("more steps"))
        #expect(m.openKeys(of: uid(10)) == ["run:0", "run:0:all"])
        m.toggle("run:0", atTurn: 10)
        #expect(m.openKeys(of: uid(10)).isEmpty && !c.storage.string.contains("cmd 0"))
        // A turn that is not there, and a key for a part the turn does not have, do nothing harmful.
        m.toggle("reply", atTurn: 99); m.toggle("reply", atTurn: -1)
        m.toggle("note:7", atTurn: 3)
        #expect(c.uids.count == 30)
    }

    @Test func anOpenTurnStaysOpenAcrossALiveAppendAndAReloadAndIsNotWrittenToTheCache() async throws {
        var ex = exchanges()
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("reader-chrome-cache-\(UUID().uuidString)")
        let (m, dir) = try await open(ex, cache: cache)
        try await until { m.cacheWrites > 0 }
        m.toggle("reply", atTurn: 10)
        // A new turn at the end: the open turn is not folded again.
        ex += FakeReaderData.exchanges(id: "chrome", turns: 1, seed: 9, from: 30)
        await m.apply(try decode(ex))
        #expect(m.controller.uids.count == 31 && m.controller.storage.string.contains("long400"))
        // An older turn changed above it: the text from there is built again, and the open turn is still open.
        ex[2]["reply"] = "changed early"
        await m.apply(try decode(ex))
        #expect(m.controller.storage.string.contains("changed early") && m.controller.storage.string.contains("long400"))
        // A reload builds every turn again from the file; the open one is still open.
        try FakeReaderData.write([.init(id: "chrome", pane: "Chrome", exchanges: ex)], to: dir)
        m.reload()
        try await until { m.phase == .ready && m.whole && m.controller.uids.count == 31 }
        #expect(m.controller.storage.string.contains("long400") && m.controller.storage.string.contains("Show less"))
        // The cache file holds the folded form: the open turn is built again at the next open, and the folded form was kept for the rest.
        try await until { m.cacheWrites > 1 }
        let cached = BuildCache.load(cache, id: "chrome")
        #expect(cached[uid(10)].map { !$0.opened && $0.text.contains("Show full reply (") } ?? true)
        #expect(cached[uid(11)] != nil && !cached.values.contains { $0.opened })
    }

    @Test func aClickOnTheReadersOwnLinksLandsWhereItShould() async throws {
        let (m, _) = try await open(exchanges())
        let c = m.controller
        var opened: [String] = [], copied: [String] = []
        m.onOpenFile = { opened.append($0) }
        c.onCopyCode = { copied.append($0) }
        c.copyNoteSeconds = 0.2
        // A fold, through the same function a click on its line calls.
        let fold = try #require(c.offset(ofLink: ReaderAction.toggle("reply").link, inTurn: uid(10)))
        #expect(c.activate(link: ReaderAction.toggle("reply").link, atOffset: fold))
        #expect(c.storage.string.contains("long400"))
        // Copy on the code box.
        let copy = try #require(c.offset(ofLink: ReaderAction.copyCode.link, inTurn: uid(10)))
        let before = c.turnText(uid(10)), next = c.turnStart(uid(11))!
        #expect(c.activate(link: ReaderAction.copyCode.link, atOffset: copy))
        #expect(copied == ["ls -la\ncat file"])
        // The button says so for a moment, then is Copy again: only its word changes, and what comes after moves with it.
        #expect(c.turnText(uid(10)) == before.replacingOccurrences(of: "Copy\n", with: "Copied\n"))
        #expect(c.turnStart(uid(11)) == next + 2)
        try await until { c.turnText(uid(10)) == before }
        #expect(c.turnStart(uid(11)) == next)
        // A file path, and links that are not the reader's own.
        #expect(c.activate(link: ReaderAction.file("/tmp/plan.md").link, atOffset: 0))
        #expect(opened == ["/tmp/plan.md"])
        #expect(!c.activate(link: "https://example.com/x", atOffset: 0))
        #expect(!c.activate(link: "conn-reader:toggle?k=BAD KEY", atOffset: 0) && !c.activate(link: "conn-reader:file?p=relative.md", atOffset: 0))
        #expect(opened == ["/tmp/plan.md"])
        // Copy away from a box does nothing.
        #expect(c.codeText(at: 0) == nil)
    }

    @Test func onlyTheClickedBoxSaysCopied() async throws {
        var ex = exchanges()
        ex[10]["reply"] = "```\none\n```\n\n```\ntwo\n```"; ex[10]["reply_words"] = 6
        let (m, _) = try await open(ex)
        let c = m.controller
        c.onCopyCode = { _ in }
        let second = try #require(c.offset(ofLink: ReaderAction.copyCode.link, inTurn: uid(10), index: 1))
        #expect(c.activate(link: ReaderAction.copyCode.link, atOffset: second))
        let text = c.turnText(uid(10))
        #expect(text.contains("Copy\none\n") && text.contains("Copied\ntwo\n"))
        // The first box next, while the second still says so, and then the second again, whose place has moved.
        for (index, words) in [(0, ["Copied\none\n", "Copy\ntwo\n"]), (1, ["Copy\none\n", "Copied\ntwo\n"])] {
            let at = try #require(c.offset(ofLink: ReaderAction.copyCode.link, inTurn: uid(10), index: index))
            #expect(c.activate(link: ReaderAction.copyCode.link, atOffset: at))
            #expect(words.allSatisfy { c.turnText(uid(10)).contains($0) })
        }
    }

    @Test func aClickAtTheFarEndOfAStepRowFindsItsStep() async throws {
        let (m, _) = try await open(exchanges())
        let c = m.controller
        // A column with a width, as a window gives it: with none the text container is narrower than nothing (the first Mac run read -24) and no row has a
        // far end. And the row is on screen, as it is for a person who clicks it: TextKit places what is above the window by estimate until it is laid out.
        c.container.frame = CGRect(x: 0, y: 0, width: 640, height: 700)
        m.toggle("run:0", atTurn: 10)
        let at = try #require(c.offset(ofLink: ReaderAction.step(0).link, inTurn: uid(10)))
        c.bringLineOnScreen(atOffset: at)
        let width = try #require(c.textView?.textLayoutManager?.textContainer?.size.width)
        #expect(width > 400, "width=\(width)")
        let y = c.y(ofOffset: at)
        let hit = (0..<30).lazy.compactMap { c.button(at: CGPoint(x: width - 20, y: y + CGFloat($0))) }.first
        #expect(hit?.url.absoluteString == ReaderAction.step(0).link, "width=\(width) y=\(y) view=\(String(describing: c.textView?.frame))")
    }

    @Test func aCodeBoxIsOneBoxWithNoSeamBetweenItsLineWithCopyAndItsCode() async throws {
        let (m, _) = try await open(exchanges())
        let c = m.controller
        c.container.frame = CGRect(x: 0, y: 0, width: 640, height: 700)
        m.toggle("reply", atTurn: 10)
        let at = try #require(c.offset(ofLink: ReaderAction.copyCode.link, inTurn: uid(10)))
        c.bringLineOnScreen(atOffset: at)
        let tlm = try #require(c.textView?.textLayoutManager)
        var slices: [ReaderBoxFragment] = []
        tlm.enumerateTextLayoutFragments(from: tlm.documentRange.location, options: [.ensuresLayout]) { f in
            if let box = f as? ReaderBoxFragment, !box.tinted, box.card == .off, box.sent == nil { slices.append(box) }
            return slices.count < 2
        }
        let head = try #require(slices.first), code = try #require(slices.last)
        #expect(head.isHead && !code.isHead)
        // In the text's coordinates the head's box ends where the code's begins (the code's first line keeps 3 pt of leading above its text).
        let headEnd = head.layoutFragmentFrame.minY + head.box.maxY, codeStart = code.layoutFragmentFrame.minY + code.box.minY
        #expect(abs(headEnd - codeStart) < 0.01, "head ends \(headEnd), code begins \(codeStart)")
        #expect(abs((head.layoutFragmentFrame.minX + head.box.minX) - (code.layoutFragmentFrame.minX + code.box.minX)) < 0.01 && abs(head.box.width - code.box.width) < 0.01, "the same left edge and width")
    }

    @Test func aCopyAcrossACodeBoxGivesItsLinesAsLines() async throws {
        let (m, _) = try await open(exchanges())
        let c = m.controller
        m.toggle("reply", atTurn: 10)
        let text = c.copyText(c.range(ofTurns: 10, through: 10))
        #expect(text.contains("ls -la\ncat file") && !text.contains("\u{2028}"))
        #expect(c.storage.string.contains("\u{2028}"), "in the storage the box is one paragraph")
    }

    // MARK: A fold clicked while a build is under way (code review finding 1)

    actor Gate {
        private var released = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func wait() async { if released { return }; await withCheckedContinuation { waiters.append($0) } }
        func release() { released = true; waiters.forEach { $0.resume() }; waiters = [] }
    }
    /// A folder source whose whole-conversation object waits at a gate, so a test can act between the newest turns and the rest.
    struct GatedSource: ReaderSource {
        let inner: FolderReaderSource
        let gate: Gate
        func index() async throws -> LiveIndex { try await inner.index() }
        func object(_ path: String) async throws -> Data { if path.hasPrefix("s/") { await gate.wait() }; return try await inner.object(path) }
    }

    @Test func aFoldClickedWhileTheRestOfTheConversationIsStillBuildingIsKept() async throws {
        var ex = FakeReaderData.exchanges(id: "chrome", turns: 400, seed: 6)
        ex[395]["reply"] = words(120, "long"); ex[395]["reply_words"] = 120; ex[395]["verdict"] = "none"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-chrome-gate-\(UUID().uuidString)")
        try FakeReaderData.write([.init(id: "chrome", pane: "Chrome", exchanges: ex)], to: dir)
        let gate = Gate()
        let m = ReaderModel(source: GatedSource(inner: FolderReaderSource(folder: dir), gate: gate), cacheDir: nil)
        m.show(session: "chrome")
        // The newest turns are on screen and the rest is waiting.
        try await until { m.phase == .ready && !m.whole }
        let i = try #require(m.controller.uids.firstIndex(of: uid(395)))
        m.toggle("reply", atTurn: i)
        #expect(m.controller.turnText(uid(395)).contains("Show less"))
        await gate.release()
        try await until { m.whole }
        #expect(m.controller.uids.count == 400)
        #expect(m.openKeys(of: uid(395)) == ["reply"])
        #expect(m.controller.turnText(uid(395)).contains("long120") && m.controller.turnText(uid(395)).contains("Show less"), "the install that was under way did not fold it again")
    }

    @Test func aFoldClickedWhileTheWholeConversationIsBeingBuiltIsKept() async throws {
        var ex = FakeReaderData.exchanges(id: "chrome", turns: 400, seed: 6)
        ex[395]["reply"] = words(120, "long"); ex[395]["reply_words"] = 120; ex[395]["verdict"] = "none"
        let (m, _) = try await {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-chrome-build-\(UUID().uuidString)")
            try FakeReaderData.write([.init(id: "chrome", pane: "Chrome", exchanges: ex)], to: dir)
            let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
            // The click comes after the build of every turn and before its text is put in place, on the newest turns already on screen.
            m.afterBuild = { [unowned m] in
                guard !m.whole, let i = m.controller.uids.firstIndex(of: self.uid(395)) else { return }
                m.toggle("reply", atTurn: i)
                m.afterBuild = nil
            }
            m.show(session: "chrome")
            try await until { m.phase == .ready && m.whole }
            return (m, dir)
        }()
        #expect(m.controller.uids.count == 400)
        #expect(m.openKeys(of: uid(395)) == ["reply"])
        #expect(m.controller.turnText(uid(395)).contains("long120") && m.controller.turnText(uid(395)).contains("Show less"), "the install that was under way did not fold it again")
    }

    @Test func aFoldClickedWhileALiveUpdateIsBeingBuiltIsKept() async throws {
        var ex = exchanges()
        let (m, _) = try await open(ex)
        m.afterBuild = { [unowned m] in m.toggle("reply", atTurn: 10); m.afterBuild = nil }
        // A live update that changes turn 2 (so turn 10 is built again with it).
        ex[2]["reply"] = "changed early"
        await m.apply(try decode(ex))
        #expect(m.openKeys(of: uid(10)) == ["reply"])
        #expect(m.controller.turnText(uid(10)).contains("long400") && m.controller.turnText(uid(10)).contains("Show less"), "the apply that was under way did not fold it again")
        #expect(m.controller.storage.string.contains("changed early"))
    }

    @Test func aTurnBuiltWithAnOpenSetThatIsNoLongerTheReadersIsBuiltAgain() async throws {
        let (m, _) = try await open(exchanges())
        let conv = try decode(exchanges())
        let used: [String: Set<String>] = [:]
        let built = conv.turns.map { TurnTextMaker.make($0) }
        #expect(m.rebuilt(built, from: conv.turns, used: used) == nil, "nothing was clicked since")
        m.toggle("reply", atTurn: 10)
        let fixed = try #require(m.rebuilt(built, from: conv.turns, used: used))
        #expect(fixed[10].text.contains("Show less") && fixed[10].opened)
        #expect((0..<30).filter { $0 != 10 }.allSatisfy { fixed[$0].text == built[$0].text }, "only the turn whose open parts changed is built again")
        // The other way: a turn that was built open and has been folded since.
        let openBuilt = conv.turns.map { TurnTextMaker.make($0, open: $0.uid == uid(10) ? ["reply"] : []) }
        m.toggle("reply", atTurn: 10)
        #expect(m.rebuilt(openBuilt, from: conv.turns, used: [uid(10): ["reply"]])?[10].text.contains("Show less") == false)
    }

    // MARK: Edge cases of the plan (code review finding 7)

    @Test func aFoldAtTheEndOfTheConversationWhileFollowingTheEndOpensInPlace() async throws {
        var ex = exchanges()
        ex[29]["reply"] = words(400, "last"); ex[29]["reply_words"] = 400; ex[29]["verdict"] = "none"
        let (m, _) = try await open(ex)
        let c = m.controller
        c.scrollToBottom()
        #expect(c.followsEnd && c.turnText(uid(29)).contains("Show full reply ("))
        m.toggle("reply", atTurn: 29)
        #expect(c.uids.count == 30 && c.turnText(uid(29)).contains("last400") && c.turnText(uid(29)).contains("Show less"))
        #expect(NSMaxRange(c.range(ofTurns: 0, through: 29)) == c.length, "the last turn's range reaches the end of the text")
        m.toggle("reply", atTurn: 29)
        #expect(!c.turnText(uid(29)).contains("last400") && c.turnText(uid(29)).contains("Show full reply ("))
    }

    @Test func aTurnThatALiveUpdateChangesIsBuiltAgainWithItsFoldsStillOpen() async throws {
        var ex = exchanges()
        let (m, _) = try await open(ex)
        m.toggle("reply", atTurn: 10)
        m.toggle("run:0", atTurn: 10)
        // The reply of the open turn is rewritten by the reader: the new text is built, with the same parts open.
        ex[10]["reply"] = words(150, "rewritten")
        await m.apply(try decode(ex))
        let t = m.controller.turnText(uid(10))
        #expect(t.contains("rewritten150") && !t.contains("long400") && t.contains("Show less") && t.contains("cmd 0"))
        #expect(m.openKeys(of: uid(10)) == ["reply", "run:0"])
        #expect(m.controller.uids.count == 30)
    }
}
