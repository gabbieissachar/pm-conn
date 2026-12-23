import Testing
import Foundation
@testable import ConnReader

/// Slice Q6 in the reader's model, on the made-up leader conversation (`FakeReaderData+Wakes.swift`: sixty turns, forty wake-ups): a closed run is its first turn's slot holding the row
/// and the others holding nothing, one slot for each turn all the same; a press or a jump opens it in place; `w` shows every wake-up; the live end updates the last run.
@Suite("Wake-up rows: the model", .serialized) @MainActor struct WakeModelTests {
    typealias FX = FakeReaderData
    static let id = FX.wakesSession

    func uid(_ n: Int) -> String { FX.uid(Self.id, n) }

    func folder(_ ex: [[String: Any]]? = nil) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wake-model-\(UUID().uuidString)")
        var c = FX.wakesConversation()
        if let ex { c = .init(id: c.id, pane: c.pane, exchanges: ex, objectFields: c.objectFields) }
        try FX.write([c], to: dir)
        return dir
    }

    func open(_ ex: [[String: Any]]? = nil, cacheDir: URL? = nil) async throws -> ReaderModel {
        let m = ReaderModel(source: FolderReaderSource(folder: try folder(ex)), cacheDir: cacheDir)
        m.show(session: Self.id)
        try await waitOnMain({ m.phase == .ready && m.whole && m.turnCount == (ex?.count ?? FX.wakesTurns) }, sourceLocation: #_sourceLocation)
        return m
    }

    func decode(_ ex: [[String: Any]]) throws -> LiveConversation { try LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": Self.id, "exchanges": ex])) }

    func text(_ m: ReaderModel) -> String { m.controller.storage.string }

    /// The starts of the slots never go backwards, and the last one is not past the end: what every reader of the slots relies on.
    func sound(_ m: ReaderModel, sourceLocation: SourceLocation = #_sourceLocation) {
        let c = m.controller
        let starts = c.uids.map { c.turnStart($0) ?? -1 }
        #expect(starts == starts.sorted() && (starts.last ?? 0) <= c.length && starts.first == 1, "slot starts \(starts.prefix(12))", sourceLocation: sourceLocation)
        #expect(c.hashes.count == c.uids.count && c.turnCount == c.uids.count, sourceLocation: sourceLocation)
    }

    @Test func aLeadersConversationHasOneSlotForEachTurnAndItsRunsClosed() async throws {
        let m = try await open()
        let c = m.controller
        #expect(c.uids.count == FX.wakesTurns && c.uids == (0..<FX.wakesTurns).map(uid))
        sound(m)
        for run in FX.wakesRuns {
            #expect(text(m).contains("\(run.count) wake-ups, nothing new"), "the run of \(run.count)")
            #expect(c.turnText(uid(run.first)).contains("\(run.count) wake-ups, nothing new"), "its row is its first turn's")
            for k in (run.first + 1)..<(run.first + run.count) { #expect(c.turnText(uid(k)).isEmpty, "turn \(k) has no text of its own") }
        }
        #expect(!text(m).contains("heartbeat 3\n") && !text(m).contains("heartbeat 40"), "a turn of a closed run is not in the text")
        for n in FX.wakesRowTurns { #expect(TurnTextMaker.plain(c.turnText(uid(n))).contains("Wake-up \u{00B7} "), "turn \(n) is a row of its own") }
        let line = TurnTextMaker.plain(c.turnText(uid(FX.wakesLineTurn)))
        #expect(line.contains("Wake-up \u{00B7} ") && line.contains("signal: build done") && line.contains("The build is done and green."), "the wake-up that added something is a line and a card")
        #expect(TurnTextMaker.plain(c.turnText(uid(FX.wakesDoorbellTurn))).hasPrefix("Firstmate rang again \u{00B7} "), "the doorbell is a divider")
        #expect(TurnTextMaker.plain(c.turnText(uid(FX.wakesSessionTurn))).hasPrefix("Session aaaa0000, cleared later \u{00B7} "), "the change of session is a divider")
        #expect(m.countLine.contains("39 wake-ups folded"), "\(m.countLine)")
    }

    @Test func aPressOnARunOpensItInPlaceAndTheRestMovesDown() async throws {
        let m = try await open()
        let c = m.controller
        let afterA = c.turnStart(uid(14))!, lengthBefore = c.length
        #expect(c.activate(link: ReaderAction.turn("wake", "run").link, atOffset: c.turnStart(uid(2))!))
        #expect(m.openKeys(of: uid(2)).contains("wakerun"), "the run is remembered as open")
        let t = text(m)
        #expect(!t.contains("12 wake-ups, nothing new") && t.contains("heartbeat 1") && t.contains("heartbeat 12"), "each turn of the run has its row")
        #expect(t.contains("7 wake-ups, nothing new"), "the other runs stay closed")
        #expect(c.length > lengthBefore && c.turnStart(uid(14))! - afterA == c.length - lengthBefore, "the turns after it moved by the change in length")
        for k in 2...13 { #expect(!c.turnText(uid(k)).isEmpty, "turn \(k) has a row") }
        sound(m)
        #expect(OpenKeys.isFold("wakerun") && OpenKeys.isFold("fold"), "both are kept between launches")
    }

    @Test func aPressOnASingleRowOpensItsReplyUnderIt() async throws {
        let m = try await open()
        let c = m.controller
        let before = c.turnText(uid(32))
        #expect(!before.contains("The command is still running."))
        #expect(c.activate(link: ReaderAction.turn("wake", "fold:7w").link, atOffset: c.turnStart(uid(32))!))
        let after = c.turnText(uid(32))
        #expect(after.contains("The command is still running.") && after.hasPrefix(before.prefix(12)), "the reply card is under the row, and the row stays")
        #expect(m.openKeys(of: uid(32)).contains("fold"))
        sound(m)
    }

    @Test func theKeyWAndThePillShowEveryWakeUpAndFoldThemAgain() async throws {
        let m = try await open()
        let c = m.controller
        // Open one run first: it stays open through both.
        c.activate(link: ReaderAction.turn("wake", "run").link, atOffset: c.turnStart(uid(25))!)
        #expect(m.showWakes == false)
        #expect(c.onKey?("w") == true && m.showWakes)
        try await waitOnMain({ !self.text(m).contains("12 wake-ups, nothing new") && self.text(m).contains("heartbeat 3") }, sourceLocation: #_sourceLocation)
        var line = TurnTextMaker.plain(c.turnText(uid(5)))
        #expect(line.hasPrefix("Wake-up \u{00B7} ") && line.contains("heartbeat 4"), "a folded wake-up is its line now: \(line.debugDescription)")
        #expect(!text(m).contains("wake-ups, nothing new"), "no run while they are shown")
        #expect(c.uids.count == FX.wakesTurns)
        sound(m)
        #expect(HeaderRules.pills(m.headerPillState).first { $0.kind == .wakes }?.pressed == true)
        m.press(.wakes)
        try await waitOnMain({ self.text(m).contains("12 wake-ups, nothing new") }, sourceLocation: #_sourceLocation)
        line = TurnTextMaker.plain(c.turnText(uid(5)))
        #expect(line.isEmpty && !m.showWakes, "a turn of the closed run is empty again")
        #expect(text(m).contains("heartbeat 15") && !text(m).contains("3 wake-ups, nothing new"), "the run that was opened is still open")
        #expect(HeaderRules.pills(m.headerPillState).first { $0.kind == .wakes }?.pressed == false)
        sound(m)
    }

    @Test func aJumpIntoAClosedRunOpensItFirst() async throws {
        let m = try await open()
        let c = m.controller
        #expect(!text(m).contains("heartbeat 16"))
        m.go(to: uid(26))
        #expect(text(m).contains("heartbeat 16") && !text(m).contains("3 wake-ups, nothing new"), "the run that holds the turn is open")
        #expect(text(m).contains("12 wake-ups, nothing new"), "no other run is")
        #expect(!m.pinMissed && !c.turnText(uid(26)).isEmpty)
        // A turn that is not in a run opens nothing.
        let before = c.length
        m.go(to: uid(28))
        #expect(c.length == before)
        // The newest turn is in the last run, which is the end of the text. The "New reply" pill goes to the last turn the page draws on its own (the peer's reply before the run)
        // and opens nothing: the run stays a row below it.
        m.showLatest()
        #expect(text(m).contains("14 wake-ups, nothing new"))
        sound(m)
    }

    @Test func aMarkOnATurnOfAClosedRunLeavesItsSlotEmpty() async throws {
        let m = try await open()
        let c = m.controller
        m.marksChanged([uid(5), uid(2)])
        #expect(c.turnText(uid(5)).isEmpty && c.turnText(uid(2)).contains("12 wake-ups, nothing new"))
        sound(m)
    }

    @Test func twoWakeUpsArrivingAtTheEndOfTheLastRunUpdateItsRowAndNothingElse() async throws {
        var ex = FX.wakesExchanges(id: Self.id)
        let m = try await open(ex)
        let c = m.controller
        #expect(text(m).contains("14 wake-ups, nothing new"))
        let rowStart = c.turnStart(uid(46))!
        ex.append(FX.wakesArrival(id: Self.id, 60))
        await m.apply(try decode(ex))
        #expect(c.uids.count == 61 && text(m).contains("15 wake-ups, nothing new") && !text(m).contains("14 wake-ups, nothing new"), "one arrival")
        ex.append(FX.wakesArrival(id: Self.id, 61))
        await m.apply(try decode(ex))
        #expect(c.uids.count == 62 && text(m).contains("16 wake-ups, nothing new") && !text(m).contains("15 wake-ups, nothing new"), "two arrivals")
        #expect(c.turnStart(uid(46)) == rowStart, "the text before the run did not move")
        #expect(c.turnText(uid(60)).isEmpty && c.turnText(uid(61)).isEmpty)
        sound(m)
        // The same copy again changes nothing.
        let length = c.length
        await m.apply(try decode(ex))
        #expect(c.length == length)
    }

    @Test func aTurnInTheMiddleOfAClosedRunChangingChangesItsRow() async throws {
        var ex = FX.wakesExchanges(id: Self.id)
        let m = try await open(ex)
        let c = m.controller
        let before = c.turnText(uid(2))
        #expect(before.contains("12 wake-ups, nothing new"))
        // The last turn of the run was answered an hour later: the span changes, the count does not, and only the row's slot is built again.
        ex[13]["reply_at"] = (ex[13]["at"] as! Double) + 3600
        await m.apply(try decode(ex))
        let after = c.turnText(uid(2))
        #expect(after.contains("12 wake-ups, nothing new") && after != before, "\(before.debugDescription) then \(after.debugDescription)")
        sound(m)
    }

    @Test func aTurnOfARunThatAddedSomethingSplitsTheRunInTwoAndTheOtherWayBack() async throws {
        var ex = FX.wakesExchanges(id: Self.id)
        let m = try await open(ex)
        let c = m.controller
        ex[8]["folded"] = false
        await m.apply(try decode(ex))
        // Turns 2 to 7 are a run of six, turn 8 is a line and a card, turns 9 to 13 are a run of five.
        #expect(text(m).contains("6 wake-ups, nothing new") && text(m).contains("5 wake-ups, nothing new") && !text(m).contains("12 wake-ups, nothing new"))
        #expect(TurnTextMaker.plain(c.turnText(uid(8))).hasPrefix("Wake-up \u{00B7} ") && c.turnText(uid(7)).isEmpty && c.turnText(uid(9)).contains("5 wake-ups, nothing new"))
        sound(m)
        ex[8]["folded"] = true
        await m.apply(try decode(ex))
        #expect(text(m).contains("12 wake-ups, nothing new") && !text(m).contains("6 wake-ups, nothing new") && c.turnText(uid(8)).isEmpty)
        sound(m)
    }

    @Test func aLiveTurnWhileEveryWakeUpIsShownIsALineAndNoRowIsMade() async throws {
        var ex = FX.wakesExchanges(id: Self.id)
        let m = try await open(ex)
        m.toggleWakes()
        try await waitOnMain({ !self.text(m).contains(" wake-ups, nothing new") }, sourceLocation: #_sourceLocation)
        ex.append(FX.wakesArrival(id: Self.id, 60))
        await m.apply(try decode(ex))
        #expect(m.controller.uids.count == 61 && TurnTextMaker.plain(m.controller.turnText(uid(60))).hasPrefix("Wake-up \u{00B7} ") && !text(m).contains(" wake-ups, nothing new"), "the new wake-up is a line")
        sound(m)
    }

    @Test func aTurnThatChangesWhileTheWakeUpsAreBeingShownIsNotLostToTheRebuild() async throws {
        var ex = FX.wakesExchanges(id: Self.id)
        let m = try await open(ex)
        m.toggleWakes()
        // The live update lands while the rebuild is still being made: what is in the text at the end is the newer words, and every wake-up is a line.
        ex[59]["reply"] = "A reply that grew with grownword in it."
        ex[59]["reply_words"] = 8
        await m.apply(try decode(ex))
        try await waitOnMain({ self.text(m).contains("grownword") && !self.text(m).contains(" wake-ups, nothing new") && TurnTextMaker.plain(m.controller.turnText(self.uid(59))).hasPrefix("Wake-up \u{00B7} ") }, sourceLocation: #_sourceLocation)
        sound(m)
    }

    @Test func aRunThatWasOpenedStaysOpenWhenAnotherWakeUpArrives() async throws {
        var ex = FX.wakesExchanges(id: Self.id)
        let m = try await open(ex)
        let c = m.controller
        c.activate(link: ReaderAction.turn("wake", "run").link, atOffset: c.turnStart(uid(46))!)
        #expect(!text(m).contains("14 wake-ups, nothing new") && text(m).contains("heartbeat 26"))
        ex.append(FX.wakesArrival(id: Self.id, 60))
        await m.apply(try decode(ex))
        #expect(c.uids.count == 61 && text(m).contains("heartbeat 40"), "the new turn is a row under the others")
        #expect(!text(m).contains("15 wake-ups, nothing new") && !text(m).contains("14 wake-ups, nothing new") && text(m).contains("12 wake-ups, nothing new"), "an open run has no row; the others are as they were")
        sound(m)
    }

    @Test func aCopyAcrossAClosedRunHasTheRowsWordsOnly() async throws {
        let m = try await open()
        let c = m.controller
        let copied = c.copyText(c.range(ofTurns: 1, through: 4))
        #expect(copied.contains("12 wake-ups, nothing new") && !copied.contains("heartbeat") && !copied.contains("Nothing new."), "\(copied.debugDescription)")
        #expect(!copied.contains("\u{2002}"), "the gap between the time and the words copies as one space")
    }

    @Test func byTaskIsALinkToThePagesConversationAndOnlyWhenTheConversationHasTasks() async throws {
        let m = try await open()
        #expect(m.hasTasks)
        var opened: [URL] = []
        m.readerPage = URL(string: "http://127.0.0.1:9/reader/index.html")
        m.onOpenPage = { opened.append($0) }
        let kinds = HeaderRules.pills(m.headerPillState).map(\.kind)
        #expect(Array(kinds.prefix(5)) == [.previous, .next, .nextAsk, .wakes, .byTask], "\(kinds)")
        let pill = HeaderRules.pills(m.headerPillState).first { $0.kind == .byTask }
        #expect(pill?.label == "By task" && pill?.help == "Opens the web page: By task works there")
        m.press(.byTask)
        #expect(opened.count == 1 && opened[0].path == "/reader/index.html" && opened[0].fragment == "s=" + Self.id, "\(opened)")
        // No tags: no pill.
        let plain = ReaderModel(source: FolderReaderSource(folder: try folder(FX.wakesExchanges(id: Self.id).map { var e = $0; e["tags"] = nil; return e })), cacheDir: nil)
        plain.show(session: Self.id)
        try await waitOnMain({ plain.phase == .ready && plain.whole }, sourceLocation: #_sourceLocation)
        #expect(!plain.hasTasks && !HeaderRules.pills(plain.headerPillState).contains { $0.kind == .byTask })
    }

    @Test func aTextBuiltWithTheRowsIsKeptWithoutThem() async throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("wake-cache-\(UUID().uuidString)")
        let m = try await open(cacheDir: cache)
        try await waitOnMain({ m.cacheWrites > 0 }, sourceLocation: #_sourceLocation)
        let cached = BuildCache.load(m.cacheDir, id: m.entry!.cacheKey)
        // The cache holds each turn's own text: the run's first turn is a row of its own there, not the run's.
        #expect(cached.count == FX.wakesTurns && !cached[uid(2)]!.text.contains("wake-ups, nothing new") && cached[uid(5)]!.length > 0)
        // A second open of the same conversation shows the same rows, built from that cache.
        let again = ReaderModel(source: FolderReaderSource(folder: try folder()), cacheDir: cache)
        again.show(session: Self.id)
        try await waitOnMain({ again.phase == .ready && again.whole }, sourceLocation: #_sourceLocation)
        #expect(again.controller.storage.string == text(m) && again.stats.built == 0, "built \(again.stats.built)")
    }
}
