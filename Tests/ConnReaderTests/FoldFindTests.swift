import Testing
import Foundation
@testable import ConnReader

/// Slice F1: find reaches the words a closed fold hides, opens the fold and selects the words in the text that is there. No window: the text,
/// the mirror and the model; the picture of it, the top line kept and the find bar itself are the check's.
@Suite("Native reader: find opens folds", .serialized) @MainActor struct FoldFindTests {
    func words(_ n: Int, _ prefix: String = "w") -> String { (1...n).map { "\(prefix)\($0)" }.joined(separator: " ") }
    func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain(done, sourceLocation: sourceLocation)
    }
    func uid(_ n: Int) -> String { FakeReaderData.uid("fold", n) }

    /// 3: a long reply, a second paragraph with a word twice, a code box and a table. 5: a long message among short ones. 7: one run of 14
    /// steps. 9: ten messages with a call after each (the oldest is long).
    func exchanges() -> [[String: Any]] {
        var ex = FakeReaderData.exchanges(id: "fold", turns: 14, seed: 4)
        for n in 0..<14 { ex[n]["reply"] = "Short reply \(n)."; ex[n]["reply_words"] = nil; ex[n]["steps"] = []; ex[n]["narration"] = []; ex[n]["verdict"] = "none" }
        ex[3]["reply"] = words(400, "rep") + "\n\nA hidden needle and another hidden needle here.\n\n```sh\necho codeword\n```\n\n| a | b |\n|---|---|\n| cellword | 2 |\n\nend words"
        ex[5]["narration"] = ["Short message.", words(400, "msg")]
        ex[5]["steps"] = [FakeReaderData.step("ran", turn: 5, index: 0, notesBefore: 1), FakeReaderData.step("read", turn: 5, index: 1, notesBefore: 2)]
        ex[7]["steps"] = (0..<14).map { ["k": "ran", "s": "stepword\($0)", "o": 0] }
        ex[9]["steps"] = (0..<10).map { ["k": "ran", "s": "call \($0)", "o": $0 + 1] }
        ex[9]["narration"] = [words(400, "old"), "Second message."] + (3...10).map { "Message \($0) on the way." }
        return ex
    }

    func open(_ ex: [[String: Any]]) async throws -> ReaderModel {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-foldfind-\(UUID().uuidString)")
        try FakeReaderData.write([.init(id: "fold", pane: "Fold", exchanges: ex)], to: dir)
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.show(session: "fold")
        try await until { m.phase == .ready && m.whole }
        return m
    }

    func finding(_ ex: [[String: Any]]? = nil) async throws -> ReaderModel {
        let m = try await open(ex ?? exchanges())
        m.beginFoldFind()
        try await until { m.foldFindState == .ready }
        return m
    }

    func selected(_ c: ReaderController) -> String { (c.storage.string as NSString).substring(with: c.selectedRange) }

    @Test func aWordInAClosedFoldIsNotFoundUntilTheFindBarIsOnAndGoesWhenItIsOff() async throws {
        let m = try await open(exchanges())
        let c = m.controller
        #expect(c.search("rep400").isEmpty && c.hiddenTextCount == 0)
        m.beginFoldFind()
        #expect(m.foldFindState != .off)
        try await until { m.foldFindState == .ready }
        #expect(m.foldFindState == .ready && c.hiddenTextCount > 0 && m.foldFindStats.segments == c.hiddenTextCount && m.foldFindStats.turns == 14)
        #expect(c.search("rep400").count == 1)
        m.endFoldFind()
        #expect(m.foldFindState == .off && c.hiddenTextCount == 0 && c.search("rep400").isEmpty)
        // And again: the bar can come back.
        m.beginFoldFind(); try await until { m.foldFindState == .ready }
        #expect(c.search("rep400").count == 1)
    }

    @Test func showingAMatchInAReplyFoldOpensTheFoldAndSelectsTheWord() async throws {
        let m = try await finding()
        let c = m.controller
        let before = c.storage.string
        let hit = try #require(c.search("rep400").first)
        guard case .fold = c.mirror.place(hit.location) else { Issue.record("the match is not in hidden text"); return }
        let shown = c.show(hit)
        #expect(m.openKeys(of: uid(3)) == ["reply"] && c.storage.string != before)
        #expect(selected(c) == "rep400" && c.mirror.storageRange(shown) == c.selectedRange)
        // The word is in the open text where the part says it is, and nowhere else.
        #expect((c.storage.string as NSString).range(of: "rep400").location == c.selectedRange.location)
        // The fold is open now, so its words are text: the same search finds the same one match, and the fold has no hidden text.
        #expect(c.search("rep400").count == 1)
        if case .text = c.mirror.place(c.search("rep400")[0].location) {} else { Issue.record("the word is still hidden text") }
    }

    @Test func theSecondMatchInOneFoldIsTheSecondOccurrence() async throws {
        let m = try await finding()
        let c = m.controller
        let hits = c.search("hidden needle")
        #expect(hits.count == 2)
        c.show(hits[1])
        let ns = c.storage.string as NSString
        let first = ns.range(of: "hidden needle")
        let second = ns.range(of: "hidden needle", range: NSRange(location: NSMaxRange(first), length: ns.length - NSMaxRange(first)))
        #expect(c.selectedRange == second && selected(c) == "hidden needle")
    }

    @Test func aWordInAHiddenCodeBoxAndInAHiddenTableAreFoundAndShown() async throws {
        let m = try await finding()
        let c = m.controller
        let code = try #require(c.search("codeword").first)
        c.show(code)
        #expect(selected(c) == "codeword")
        // The table of the same fold is open now too: its words are the table's, and the match is the cell.
        let m2 = try await finding()
        let c2 = m2.controller
        let cell = try #require(c2.search("cellword").first)
        guard case .fold = c2.mirror.place(cell.location) else { Issue.record("the cell word is not hidden text"); return }
        let shown = c2.show(cell)
        guard case .table(let i, let off) = c2.mirror.place(shown.location) else { Issue.record("the match is not in a table"); return }
        #expect(off == 4 && c2.mirror.cellHit(table: i, range: shown).row == 1 && c2.tableFindCurrent()?.row == 1 && c2.tableFindCurrent()?.col == 0)
    }

    @Test func aMessageARunAndTheRestOfARunAreOpenedByTheirWords() async throws {
        let m = try await finding()
        let c = m.controller
        // A long message among the shown ones.
        c.show(try #require(c.search("msg400").first))
        #expect(m.openKeys(of: uid(5)).contains("note:1") && selected(c) == "msg400")
        // A step of a run (the first ten are one fold away).
        c.show(try #require(c.search("stepword4").first))
        #expect(m.openKeys(of: uid(7)) == ["run:0"] && selected(c) == "stepword4")
        // A step past the tenth is two folds away: both open.
        c.show(try #require(c.search("stepword13").first))
        #expect(m.openKeys(of: uid(7)) == ["run:0", "run:0:all"] && selected(c) == "stepword13")
    }

    @Test func wordsOnBothSidesOfAStepsGapAreFoundWithTheRunClosedAndOpen() async throws {
        var ex = exchanges()
        ex[7]["steps"] = [["k": "ran", "s": "npm test", "o": 0, "f": true]]
        let m = try await finding(ex)
        let c = m.controller
        let closed = c.search("npm test failed")
        #expect(closed.count == 1)
        let shown = c.show(try #require(closed.first))
        #expect(m.openKeys(of: uid(7)) == ["run:0"] && selected(c) == "npm test\u{FFFC}failed")
        #expect(c.search("npm test failed") == [shown] && c.search("testfailed").isEmpty)
        #expect(c.mirror.segment(at: shown.location, storage: c.storage.string as NSString).text.contains("npm test failed"))
        #expect(c.copyText(c.selectedRange) == "npm test  failed")
    }

    @Test func aMessageAmongTheEarlierOnesOpensTheEarlierMessagesAndThenItself() async throws {
        let m = try await finding()
        let c = m.controller
        // "Second message." is one of the two earlier messages.
        c.show(try #require(c.search("Second message").first))
        #expect(m.openKeys(of: uid(9)) == ["earlier"] && selected(c) == "Second message")
        // The long first one is a fold inside the earlier ones: its words open both.
        let m2 = try await finding()
        let c2 = m2.controller
        c2.show(try #require(c2.search("old400").first))
        #expect(m2.openKeys(of: uid(9)) == ["earlier", "note:0"] && selected(c2) == "old400")
    }

    @Test func everyHiddenMatchIsShownWhereItsWordsAre() async throws {
        // Walk every match of a word that is in every fold kind of the made-up turns, revealing as the finder would; each lands on the word.
        for word in ["rep7", "hidden", "word", "msg", "stepword", "old", "message", "call"] {
            let m = try await finding()
            let c = m.controller
            var n = 0
            while let hit = c.search(word).first(where: { if case .fold = c.mirror.place($0.location) { return true } else { return false } }), n < 60 {
                let shown = c.show(hit)
                if case .table = c.mirror.place(shown.location) {} else { #expect(selected(c).compare(word, options: [.caseInsensitive]) == .orderedSame, "\(word): \(selected(c))") }
                n += 1
            }
            #expect(!c.search(word).contains { if case .fold = c.mirror.place($0.location) { return true } else { return false } }, "\(word): every fold that held it is open now")
        }
    }

    @Test func aFoldClickedWhileFindingKeepsTheHitsRight() async throws {
        let m = try await finding()
        let c = m.controller
        #expect(c.search("rep400").count == 1)
        m.toggle("reply", atTurn: 3)
        // The words are text now and the turn has no hidden text of its own; no word is found twice.
        #expect(c.search("rep400").count == 1)
        if case .text = c.mirror.place(c.search("rep400")[0].location) {} else { Issue.record("still hidden") }
        #expect(c.search("hidden needle").count == 2)
        // Folding it again hides them again, and the find bar's texts come back with it.
        m.toggle("reply", atTurn: 3)
        if case .fold = c.mirror.place(c.search("rep400")[0].location) {} else { Issue.record("not hidden again") }
        // The mirror is what a fresh one gives for the same text and the same hidden texts.
        let ns = c.storage.string as NSString
        #expect(c.mirror.length >= ns.length && c.mirror.search("needle", in: ns) == c.search("needle"))
    }

    @Test func aLiveTurnThatComesInWhileFindingHasItsHiddenWords() async throws {
        let ex = exchanges()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-foldfind-live-\(UUID().uuidString)")
        try FakeReaderData.write([.init(id: "fold", pane: "Fold", exchanges: ex)], to: dir)
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.show(session: "fold")
        try await until { m.phase == .ready && m.whole }
        m.beginFoldFind(); try await until { m.foldFindState == .ready }
        var more = ex
        var extra = FakeReaderData.exchanges(id: "fold", turns: 1, seed: 8, from: 14)[0]
        extra["reply"] = words(400, "live") + "\n\nlast live words"; extra["reply_words"] = nil; extra["steps"] = []; extra["narration"] = []; extra["verdict"] = "none"
        more.append(extra)
        let conv = try LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": "fold", "exchanges": more]))
        await m.apply(conv)
        #expect(m.controller.uids.count == 15 && m.controller.search("live400").count == 1 && m.controller.search("rep400").count == 1)
        // The bar going drops all of it, including the live turn's.
        m.endFoldFind()
        #expect(m.controller.search("live400").isEmpty && m.controller.hiddenTextCount == 0)
    }

    @Test func hiddenTextIsNeverCopiedAndASelectionNeverIncludesIt() async throws {
        let m = try await finding()
        let c = m.controller
        let whole = c.copyText(NSRange(location: 0, length: c.storage.length))
        #expect(!whole.contains("rep400") && !whole.contains("codeword"))
        #expect(c.hiddenTextCount > 0)
    }

    @Test func aOneCharacterQueryAndAQueryAcrossTheShownAndHiddenWordsAreHandled() async throws {
        let m = try await finding()
        let c = m.controller
        #expect(!c.search("e").isEmpty && c.search("").isEmpty)
        // A query across the last shown word and the first hidden one is not one match.
        let last = try #require(c.turnText(uid(3)).split(whereSeparator: \.isWhitespace).last { $0.hasPrefix("rep") && Int($0.dropFirst(3)) != nil })
        let n = try #require(Int(last.dropFirst(3)))
        #expect(!c.search("rep\(n)").isEmpty && !c.search("rep\(n + 1)").isEmpty && c.search("rep\(n) rep\(n + 1)").isEmpty)
    }

    @Test func aBarOpenedWhileTheConversationIsStillOpeningHasItsHiddenWordsOnceItIsIn() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-foldfind-open-\(UUID().uuidString)")
        try FakeReaderData.write([.init(id: "fold", pane: "Fold", exchanges: exchanges())], to: dir)
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.beginFoldFind()
        m.show(session: "fold")
        try await until { m.phase == .ready && m.whole }
        // The open's own install ends the find state with its views, as the bar goes with them; the bar opens again on the new text.
        #expect(m.foldFindState == .off && m.controller.hiddenTextCount == 0)
        m.beginFoldFind()
        try await until { m.foldFindState == .ready }
        #expect(m.foldFindState == .ready && m.controller.search("rep400").count == 1)
    }

    @Test func aSwitchOfConversationWhileFindingDropsTheOldHiddenWordsAndTheBarCanComeBack() async throws {
        let m = try await finding()
        #expect(m.controller.hiddenTextCount > 0)
        m.reload()
        try await until { m.phase == .ready && m.whole }
        #expect(m.foldFindState == .off && m.controller.hiddenTextCount == 0)
        m.beginFoldFind()
        try await until { m.foldFindState == .ready }
        #expect(m.controller.search("rep400").count == 1)
    }

    @Test func aRevealOfAStepPastTheTenthWorksOutTheTurnsHiddenWordsOnce() async throws {
        let m = try await finding()
        let c = m.controller
        c.show(try #require(c.search("stepword13").first))
        // Both keys are open and the turn's hidden words are those of that state: nothing of the run is hidden any more.
        #expect(m.openKeys(of: uid(7)) == ["run:0", "run:0:all"])
        #expect(c.search("stepword13").allSatisfy { c.hiddenTurn(ofHit: $0) == nil } && c.search("stepword13").count == 1)
    }
}
