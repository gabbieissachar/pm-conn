import Testing
import Foundation
@testable import ConnReader

/// Slice Q5 part B: the search panel's state and rules (`SearchModel`), with a stand-in for the reader around it, and the part spans the text maker records for the marks.
@Suite("Native reader: the search panel's model", .serialized) @MainActor struct SearchModelTests {
    /// The reader around the search, as a test sees it.
    @MainActor final class Host: SearchHost {
        var conversation: String? = "a"
        var partial = false
        var reading = SearchReading(turn: 0, bottom: false)
        var listed = 4
        var shown: [String] = []
        var marksCalls = 0
        var closedWith: [[OpenedFold]] = []
        var openEvents: [Bool] = []
        var pinned: Set<String> = []
        var waiting: [() -> Void] = []
        var searchConversation: String? { conversation }
        var searchPartial: Bool { partial }
        var searchReading: SearchReading { reading }
        var searchListed: Int { listed }
        func searchName(of c: String) -> String { "Conversation \(c)" }
        var same: [Set<String>] = []
        func searchSame(_ a: String, _ b: String) -> Bool { a == b || same.contains { $0.contains(a) && $0.contains(b) } }
        func searchIsPinned(_ key: String) -> Bool { pinned.contains(key) }
        func searchWhenWhole(_ run: @escaping () -> Void) { waiting.append(run) }
        func searchShow(_ hit: FindHit) { shown.append(hit.key) }
        func searchMarksChanged() { marksCalls += 1 }
        func searchClosed(opened: [OpenedFold]) { closedWith.append(opened) }
        func searchOpenChanged(_ open: Bool) { openEvents.append(open) }
    }

    func turn(_ uid: String, at: Double, message: String = "", reply: String = "", verdict: String = "", source: String = "captain", notes: [String] = [], steps: [TurnStep] = []) -> Turn {
        Turn(uid: uid, who: source == "captain" ? "You" : "Firstmate", at: at, message: message, reply: reply, replyAt: at + 1, notes: notes, steps: steps, verdict: verdict, source: source)
    }

    /// The stand-ins stay alive for the run (the model keeps its host weakly, as the reader does).
    static var keep: [Host] = []

    /// Two conversations: "a" has three turns, "b" two.
    func make() async -> (SearchModel, Host) {
        let s = SearchModel()
        s.typeDelay = 0.01
        let h = Host()
        Self.keep.append(h)
        s.host = h
        s.learn(conversation: "a", turns: [
            turn("a1", at: 100, message: "Where is the zanzibar manifest?", reply: "It is in the cargo folder."),
            turn("a2", at: 200, message: "and the okapi list", reply: "Zanzibar is on the list. Which one did you want?", verdict: "needs-you"),
            turn("a3", at: 300, message: "run it", reply: "Ran it.", steps: [TurnStep(kind: "ran", summary: "grep zanzibar cargo", command: "grep zanzibar cargo/*"), TurnStep(kind: "read", summary: "Read the list", path: "src/okapi.txt")]),
        ])
        s.learn(conversation: "b", turns: [
            turn("b1", at: 150, message: "zanzibar again", reply: "Nothing new."),
            turn("b2", at: 400, message: "the newest zanzibar word", reply: "Done."),
        ])
        await s.settled()
        return (s, h)
    }

    /// Types words in the box: the search runs a moment after the last key.
    func type(_ s: SearchModel, _ q: String) async {
        s.query = q
        await s.settled()
    }

    // MARK: Opening

    @Test func openingTheSearchOfThisConversationFindsMatchesInItAlone() async {
        let (s, h) = await make()
        s.open(.here)
        #expect(s.isOpen && s.scope == .here && h.openEvents == [true])
        await type(s, "zanzibar")
        #expect(s.hits.map(\.key) == ["a1:in", "a2:reply", "a3:steps"])
        #expect(s.terms == ["zanzibar"])
    }

    @Test func theCountSaysTheCurrentMatchOrHowManyMessages() async {
        let (s, _) = await make()
        s.open(.here)
        #expect(s.count == "")
        await type(s, "z")
        #expect(s.count == "" && s.note == "Type at least two characters.")
        await type(s, "zanzibar")
        #expect(s.count == "1 of 3")
        await type(s, "nonesuch")
        #expect(s.count == "No matches")
        await type(s, "zanzibar")
        s.set(who: .you)
        await s.settled()
        #expect(s.hits.map(\.key) == ["a1:in"])
        #expect(s.countHelp == "1 message with 1 occurrence. Each message counts once; every occurrence in it is marked.")
    }

    @Test func allConversationsOpensTheListAndNamesWhatItLooksIn() async {
        let (s, h) = await make()
        s.open(.all)
        #expect(s.scope == .all && s.listShown)
        await type(s, "zanzibar")
        // The conversation with the newest match first, the newest first inside each.
        #expect(s.hits.map { "\($0.conv):\($0.key)" } == ["b:b2:in", "b:b1:in", "a:a3:steps", "a:a2:reply", "a:a1:in"])
        #expect(s.listRows.first?.group?.name == "Conversation b")
        #expect(s.listRows.filter { $0.group != nil }.count == 2)
        #expect(s.note == "Looks in the conversations this app has loaded (2 of 4). Open a conversation to load it.")
        h.listed = 2
        #expect(s.note == "Looks in 2 conversations on the reader.")
    }

    @Test func allConversationsCannotBeSwitchedOnWhileThisConversationHasItsOwnSearch() async {
        let (s, _) = await make()
        s.open(.here)
        s.press(scope: .all)
        #expect(s.scope == .here)
        #expect(s.note == "This conversation has its own search on. Close it first to search all conversations.")
        #expect(s.allChipOff && s.allChipHelp == "Off while this conversation has its own search. Close that search first.")
        s.open(.all)  // the keys say the same
        #expect(s.scope == .here)
        s.close()
        s.open(.all)
        #expect(s.scope == .all && s.allChipHelp == "Every conversation on this page")
        // From all conversations to this one is allowed.
        s.press(scope: .here)
        #expect(s.scope == .here)
    }

    @Test func theRefusalGoesAfterAFewSeconds() async throws {
        let (s, _) = await make()
        s.sayDelay = 0.02
        s.open(.here)
        s.press(scope: .all)
        #expect(!s.say.isEmpty)
        // Waited for, not slept for: in a loaded whole run the main actor can take longer than any short sleep.
        try await waitOnMain({ s.say.isEmpty }, sourceLocation: #_sourceLocation)
    }

    @Test func aPartialConversationIsWaitedForBeforeTheSearchOpens() async {
        let (s, h) = await make()
        h.partial = true
        s.open(.here)
        #expect(!s.isOpen && h.waiting.count == 1)
        h.partial = false
        h.waiting.removeFirst()()
        #expect(s.isOpen)
    }

    // MARK: Stepping

    @Test func theArrowsGoRoundAndEnterIsTheArrow() async {
        let (s, h) = await make()
        s.open(.here)
        await type(s, "zanzibar")
        // The first match at or after the turn being read is picked while typing.
        #expect(h.shown.last == s.current)
        let first = s.hits.firstIndex { $0.key == s.current }!
        s.submit()
        #expect(s.current == s.hits[(first + 1) % 3].key)
        s.submit(backwards: true)
        #expect(s.current == s.hits[first].key)
        s.step(-1); s.step(-1)
        #expect(s.hits.firstIndex { $0.key == s.current } == (first + 3 - 2) % 3)
        #expect(!s.listShown)
    }

    @Test func theMatchNearestTheReadingPlaceIsPickedFirst() async {
        let (s, h) = await make()
        h.reading = SearchReading(turn: 1, bottom: false)
        s.open(.here)
        await type(s, "zanzibar")
        #expect(s.current == "a2:reply")
        // At the end of the conversation: going back lands on the last match, going on starts again from the first.
        h.reading = SearchReading(turn: 0, bottom: true)
        #expect(s.nearest(s.hits, dir: -1)?.index == 2)
        #expect(s.nearest(s.hits, dir: 1)?.index == 0)
    }

    @Test func choosingAMatchClosesTheListAndShowsIt() async {
        let (s, h) = await make()
        s.open(.all)
        await type(s, "okapi")
        #expect(s.listShown && !s.hits.isEmpty)
        let hit = s.hits[0]
        s.choose(hit)
        #expect(!s.listShown && s.current == hit.key && h.shown.last == hit.key)
        s.toggleList()
        #expect(s.listShown)
    }

    // MARK: Each conversation's own search

    @Test func aSearchOfThisConversationWaitsForItsConversationAndComesBack() async {
        let (s, h) = await make()
        s.open(.here)
        await type(s, "zanzibar")
        s.set(who: .replies)
        await s.settled()
        let words = s.query, cur = s.current
        #expect(cur == "a2:reply")
        s.noteOpened(OpenedFold(conv: "a", uid: "a3", key: "run:0"))
        // Another conversation is shown: the search goes to wait, with its marks off and nothing folded back.
        h.conversation = "b"
        s.conversationChanged(to: "b")
        #expect(!s.isOpen && s.own["a"]?.query == words && h.closedWith.last == [] && h.openEvents.last == false)
        // Back again: it is on, with the same words, filter and match, and what it opened.
        h.conversation = "a"
        s.conversationChanged(to: "a")
        await s.settled()
        #expect(s.isOpen && s.scope == .here && s.query == words && s.who == .replies && s.current == cur && s.opened == [OpenedFold(conv: "a", uid: "a3", key: "run:0")] && s.own["a"] == nil)
    }

    @Test func aSearchOfAllConversationsStaysOnAcrossThem() async {
        let (s, h) = await make()
        s.open(.all)
        await type(s, "zanzibar")
        h.conversation = "b"
        s.conversationChanged(to: "b")
        #expect(s.isOpen && s.scope == .all && !s.hits.isEmpty)
    }

    @Test func closingTheSearchKeepsTheWordsAndHandsBackWhatItOpened() async {
        let (s, h) = await make()
        s.open(.here)
        await type(s, "okapi")
        s.noteOpened(OpenedFold(conv: "a", uid: "a3", key: "run:0"))
        s.noteOpened(OpenedFold(conv: "a", uid: "a3", key: "run:0"))
        s.close()
        #expect(!s.isOpen && s.query == "okapi" && s.hits.isEmpty && s.current == nil)
        #expect(h.closedWith.last == [OpenedFold(conv: "a", uid: "a3", key: "run:0")] && h.openEvents == [true, false])
        s.open(.here)
        await s.settled()
        #expect(!s.hits.isEmpty)
    }

    // MARK: The list

    @Test func theListHoldsAtMost300RowsAndSaysSo() async {
        let s = SearchModel()
        let h = Host(); Self.keep.append(h); s.host = h
        s.learn(conversation: "a", turns: (0..<340).map { turn("t\($0)", at: Double($0), message: "needle number \($0)") })
        await s.settled()
        s.open(.here)
        s.set(query: "needle"); s.typed()
        await s.settled()
        #expect(s.hits.count == 340 && s.listRows.count == 300 && s.hasMore)
        #expect(SearchLook.capLine(340) == "The first 300 of 340 are listed, and the arrows reach them all. Add a word, or pick Replies or You, to narrow it.")
        // In this conversation the rows are not grouped.
        #expect(s.listRows.allSatisfy { $0.group == nil })
    }

    @Test func aRowKnowsItsWordsItsPinAndItsCount() async {
        let (s, h) = await make()
        h.pinned = ["a2:reply"]
        s.open(.here)
        await type(s, "zanzibar")
        let reply = s.hits.first { $0.key == "a2:reply" }!
        #expect(s.isPinned(reply) && reply.needs && reply.label == "Reply")
        let sn = s.snippet(reply)!
        #expect(sn.pieces.contains { $0.hit && $0.text.lowercased() == "zanzibar" })
        #expect(!sn.cutBefore && !sn.cutAfter)
    }

    // MARK: What is loaded

    @Test func onlyTheConversationsMostRecentlyLoadedAreKept() async {
        let s = SearchModel()
        let h = Host(); Self.keep.append(h); s.host = h; h.conversation = "c0"
        for n in 0..<(SearchModel.maxLoaded + 3) { s.learn(conversation: "c\(n)", turns: [turn("t", at: 1, message: "word \(n)")]); await s.settled() }
        #expect(s.loaded == SearchModel.maxLoaded)
        #expect(s.latest["c0"] != nil, "the conversation on screen is never dropped")
        #expect(s.latest["c1"] == nil)
        #expect(s.latest["c\(SearchModel.maxLoaded + 2)"] != nil)
    }

    @Test func aConversationThatIsTheSameIsNotMadeAgainAndAChangedOneIs() async {
        let (s, _) = await make()
        s.open(.here)
        await s.settled()
        #expect(s.builds == 0, "the parts are made when a search first needs them, not when the conversation is learned or the box is empty")
        await type(s, "zanzibar")
        #expect(s.builds == 1)
        let same = [
            turn("a1", at: 100, message: "Where is the zanzibar manifest?", reply: "It is in the cargo folder."),
            turn("a2", at: 200, message: "and the okapi list", reply: "Zanzibar is on the list. Which one did you want?", verdict: "needs-you"),
            turn("a3", at: 300, message: "run it", reply: "Ran it.", steps: [TurnStep(kind: "ran", summary: "grep zanzibar cargo", command: "grep zanzibar cargo/*"), TurnStep(kind: "read", summary: "Read the list", path: "src/okapi.txt")]),
        ]
        s.learn(conversation: "a", turns: same)
        await s.settled()
        #expect(s.builds == 1, "the same turns are not made again")
        // A step that failed has the same sizes and another hash: the parts are made again, and the Failed filter finds it.
        var failed = same
        failed[2] = turn("a3", at: 300, message: "run it", reply: "Ran it.", steps: [TurnStep(kind: "ran", summary: "grep zanzibar cargo", failed: true, command: "grep zanzibar cargo/*"), TurnStep(kind: "read", summary: "Read the list", path: "src/okapi.txt")])
        s.learn(conversation: "a", turns: failed)
        await s.settled()
        #expect(s.builds == 2)
        await type(s, "zanzibar")
        s.set(who: .failed)
        await s.settled()
        #expect(s.hits.map(\.key) == ["a3:steps"])
        // A turn added.
        s.learn(conversation: "a", turns: [turn("a1", at: 100, message: "x"), turn("a9", at: 900, message: "late zanzibar")])
        await s.settled()
        #expect(s.known["a"]?.turns.count == 2)
    }

    @Test func enterAfterTypingGoesToTheNewMatchesNotTheOldOnes() async {
        let (s, h) = await make()
        s.open(.here)
        await s.settled()
        #expect(s.builds == 0 && s.hits.isEmpty)
        // Enter before the typing settled: the words are searched, then the step goes to the new matches (the page searches at once).
        h.reading = SearchReading(turn: 0, bottom: false)
        s.query = "zanzibar"
        s.submit()
        await s.settled()
        #expect(s.hits.count == 3)
        #expect(s.current == "a2:reply", "the nearest match (the first) was picked, and Enter went on to the next")
    }

    @Test func aClearThatGivesTheConversationANewIdKeepsTheSearchWithIt() async {
        let (s, h) = await make()
        h.same = [["a", "a2"]]
        s.open(.here)
        await type(s, "zanzibar")
        #expect(s.isOpen)
        h.conversation = "a2"
        s.conversationChanged(to: "a2")
        #expect(s.isOpen && s.scope == .here && s.parkedConversations.isEmpty)
        s.learn(conversation: "a2", turns: [turn("x1", at: 1, message: "the zanzibar again")])
        await s.settled()
        #expect(s.hitKeys == ["x1:in"] && s.latest["a"] == nil)
    }

    // MARK: The parts the text records for the marks

    @Test func theTextMakerSaysWhereEachPartIs() {
        let t = Turn(uid: "u1", at: 100, message: "alpha message", reply: "beta reply words", replyAt: 101, notes: ["gamma note"], steps: [TurnStep(kind: "ran", summary: "delta step", notesBefore: 1)], source: "captain")
        let made = TurnTextMaker.makeParts(t)
        #expect(made.text.text == TurnTextMaker.make(t).text, "make is makeParts' text")
        let ns = made.text.text as NSString
        func words(_ p: FindPart) -> [String] { made.spans.filter { $0.part == p }.map { ns.substring(with: NSRange(location: $0.start, length: $0.end - $0.start)) } }
        #expect(words(.input).joined().contains("alpha message") && !words(.input).joined().contains("beta"))
        #expect(words(.reply).joined().contains("beta reply words") && !words(.reply).joined().contains("alpha"))
        #expect(words(.notes).joined().contains("gamma note"))
        #expect(!words(.steps).isEmpty)
        #expect(made.spans.map(\.start) == made.spans.map(\.start).sorted())
    }

    @Test func aHiddenPartHasNoSpan() {
        let t = Turn(uid: "u1", at: 100, message: "alpha message", reply: "beta reply words", replyAt: 101)
        let made = TurnTextMaker.makeParts(t, open: ["hidden:in"])
        #expect(!made.spans.contains { $0.part == .input } && made.spans.contains { $0.part == .reply })
        #expect(TurnTextMaker.makeParts(t, open: ["hidden:in", "hidden:reply"]).spans.isEmpty)
    }
}

/// Slice Q5 part B: the search over a real reader model and its text: the marks, the way to a match through a closed fold, and what closing the search folds back. No window: the text,
/// the mirror and the model; the picture of it and the keys are the check's.
@Suite("Native reader: the search in the text", .serialized) @MainActor struct SearchReaderTests {
    func words(_ n: Int, _ prefix: String = "w") -> String { (1...n).map { "\(prefix)\($0)" }.joined(separator: " ") }
    func uid(_ n: Int) -> String { FakeReaderData.uid("srch", n) }
    func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws { try await waitOnMain(done, sourceLocation: sourceLocation) }

    func open() async throws -> ReaderModel {
        var ex = FakeReaderData.exchanges(id: "srch", turns: 8, seed: 3)
        for n in 0..<8 { ex[n]["reply"] = "Short reply \(n)."; ex[n]["reply_words"] = nil; ex[n]["steps"] = []; ex[n]["narration"] = []; ex[n]["verdict"] = "none"; ex[n]["input"] = "Message \(n)." }
        ex[2]["reply"] = "The quokka lives here and the quokka is happy."
        ex[4]["input"] = "A quokka in the message."
        ex[1]["reply"] = words(120, "rep") + "\n\nThe hidden quokka sits at the end of a long reply.\n\nMore words after it."
        ex[6]["steps"] = [["k": "ran", "s": "grep quokka Sources", "o": 0], ["k": "ran", "s": "ls", "o": 0]]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-search-\(UUID().uuidString)")
        try FakeReaderData.write([.init(id: "srch", pane: "Search", exchanges: ex)], to: dir)
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.show(session: "srch")
        try await until { m.phase == .ready && m.whole && m.session == "srch" }
        await m.search.settled()
        m.controller.settle()
        return m
    }

    func search(_ m: ReaderModel, _ q: String, scope: SearchScope = .here) async throws {
        m.search.open(scope)
        m.search.set(query: q)
        m.search.typed()
        await m.search.settled()
    }

    @Test func theMatchingPartsAreFoundAndTheirWordsMarked() async throws {
        let m = try await open()
        try await search(m, "quokka")
        #expect(m.search.hits.map(\.key) == [uid(1) + ":reply", uid(2) + ":reply", uid(4) + ":in", uid(6) + ":steps"])
        // The reading place is the end, so the match nearest it is read: the last turn's, going back first.
        try await until { m.search.lastMarks.drawn > 0 }
        // Two words in the reply of turn 2 and one in the message of turn 4; the folded reply's word is hidden. The match being read is the step (the nearest the end), so its run is
        // open: its row holds the word once more, and is tinted.
        #expect(m.search.lastMarks.drawn == 4 && m.search.lastMarks.rows == 1, "drawn \(m.search.lastMarks.drawn) rows \(m.search.lastMarks.rows)")
    }

    @Test func aMatchHiddenInAClosedFoldIsShownWhenItIsReadAndFoldedBackWhenTheSearchCloses() async throws {
        let m = try await open()
        try await search(m, "quokka")
        let hit = m.search.hits.first { $0.key == uid(1) + ":reply" }!
        #expect(!m.openKeys(of: uid(1)).contains("reply"))
        m.search.choose(hit)
        try await until { m.openKeys(of: self.uid(1)).contains("reply") }
        try await until { m.search.lastMarks.currentStart != nil && m.search.lastMarks.drawn >= 1 }
        // The match nearest the end was read first as the words were typed: its run was opened too.
        #expect(m.search.opened.contains(OpenedFold(conv: "srch", uid: uid(1), key: "reply")) && m.search.opened.contains(OpenedFold(conv: "srch", uid: uid(6), key: "run:0")))
        m.search.close()
        #expect(!m.openKeys(of: uid(1)).contains("reply"))
        #expect(m.search.hits.isEmpty && !m.search.isOpen)
    }

    @Test func goingToAMatchInAClosedFoldTakesTheScrollWithTheLastPaint() async throws {
        let m = try await open()
        try await search(m, "quokka")
        let hit = m.search.hits.first { $0.key == uid(1) + ":reply" }!
        m.search.choose(hit)
        // The fold opens, which redraws the marks more than once: the scroll asked for is still taken, by whichever paint is last.
        try await until { m.openKeys(of: self.uid(1)).contains("reply") && m.search.lastMarks.currentStart != nil && m.search.lastMarks.firstMark != nil }
        try await until { m.search.pendingScroll == nil }
        #expect(m.search.lastMarks.drawn >= 1)
    }

    @Test func closingASearchOfAllConversationsFoldsBackWhatItOpenedInAnotherConversation() async throws {
        func exchanges(_ id: String) -> [[String: Any]] {
            var ex = FakeReaderData.exchanges(id: id, turns: 3, seed: 5)
            for n in 0..<3 { ex[n]["reply"] = "Short reply \(n)."; ex[n]["reply_words"] = nil; ex[n]["steps"] = []; ex[n]["narration"] = []; ex[n]["verdict"] = "none" }
            ex[1]["reply"] = words(120, "rep") + "\n\nThe hidden quokka sits at the end of a long reply."
            return ex
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-search-two-\(UUID().uuidString)")
        try FakeReaderData.write([.init(id: "srch", pane: "One", exchanges: exchanges("srch")), .init(id: "srcx", pane: "Two", exchanges: exchanges("srcx"))], to: dir)
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        for id in ["srcx", "srch"] {
            m.show(session: id)
            try await until { m.phase == .ready && m.whole && m.session == id && m.textConversation == id }
        }
        await m.search.settled()
        try await search(m, "quokka", scope: .all)
        #expect(Set(m.search.hitConversations) == ["srch", "srcx"])
        // A match in the conversation that is not on screen: it is shown, and its fold opens.
        let there = m.search.hits.first { $0.conv == "srcx" }!
        m.search.choose(there)
        let theirs = FakeReaderData.uid("srcx", 1)
        try await until { m.session == "srcx" && m.openKeys(of: theirs).contains("reply") }
        m.show(session: "srch")
        try await until { m.phase == .ready && m.whole && m.session == "srch" && m.textConversation == "srch" }
        m.search.close()
        m.show(session: "srcx")
        try await until { m.phase == .ready && m.whole && m.session == "srcx" && m.textConversation == "srcx" }
        #expect(!m.openKeys(of: theirs).contains("reply"), "what the search opened there is folded back, though that conversation was not on screen when it closed")
    }

    // MARK: Closed runs of wake-ups and folded rows (slice Q6): the way to a match opens them too

    let wakes = FakeReaderData.wakesSession
    func wake(_ n: Int) -> String { FakeReaderData.uid(wakes, n) }
    let closedRun = "12 wake-ups, nothing new"

    func show(_ m: ReaderModel, _ session: String) async throws {
        m.show(session: session)
        try await until { m.phase == .ready && m.whole && m.session == session && m.textConversation == session }
        await m.search.settled()
        m.controller.settle()
    }

    /// The made-up leader conversation of the wake-ups (`FakeReaderData+Wakes.swift`, its runs closed) with a word put into two turns of its first run: short in turn 5, past the
    /// fold of a long reply in turn 6. A second, small conversation beside it for a search of all of them. `change` writes more words into the turns; the view is 640 by 500.
    func openWakes(store: OpenStateStore? = nil, folder: URL? = nil, wrap: (FolderReaderSource) -> any ReaderSource = { $0 }, change: (inout [[String: Any]]) -> Void = { _ in }) async throws -> ReaderModel {
        let c = FakeReaderData.wakesConversation()
        var ex = FakeReaderData.wakesExchanges(id: wakes)
        ex[5]["reply"] = "A pangolin sleeps here."; ex[5]["reply_words"] = nil
        ex[6]["reply"] = words(120, "rep") + "\n\nThe hidden pangolin sits at the end of a long reply."; ex[6]["reply_words"] = nil
        change(&ex)
        var other = FakeReaderData.exchanges(id: "srcy", turns: 3, seed: 5)
        for n in 0..<3 { other[n]["reply"] = "Short reply \(n)."; other[n]["reply_words"] = nil; other[n]["steps"] = []; other[n]["narration"] = []; other[n]["verdict"] = "none" }
        let dir = folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("reader-search-wakes-\(UUID().uuidString)")
        try FakeReaderData.write([.init(id: c.id, pane: c.pane, exchanges: ex, objectFields: c.objectFields), .init(id: "srcy", pane: "Other", exchanges: other)], to: dir)
        let m = ReaderModel(source: wrap(FolderReaderSource(folder: dir)), cacheDir: nil, openStore: store)
        m.controller.container.frame = CGRect(x: 0, y: 0, width: 640, height: 500)
        try await show(m, wakes)
        return m
    }

    /// The turn's top is inside the window.
    func inWindow(_ m: ReaderModel, _ uid: String) -> Bool {
        guard let top = m.controller.turnTop(uid: uid) else { return false }
        return top > -1 && top < m.controller.viewportHeight
    }
    func place(_ m: ReaderModel, _ uid: String) -> String { "top \(m.controller.turnTop(uid: uid) ?? .nan) of \(m.controller.viewportHeight)" }

    /// The words that carry a mark's tint in the text now.
    func marked(_ c: ReaderController) -> [String] {
        guard let tlm = c.textView?.textLayoutManager, let content = tlm.textContentManager else { return [] }
        let ns = c.storage.string as NSString
        var out: [String] = []
        tlm.enumerateRenderingAttributes(from: content.documentRange.location, reverse: false) { _, attributes, range in
            if attributes[.backgroundColor] != nil {
                let a = content.offset(from: content.documentRange.location, to: range.location), b = content.offset(from: content.documentRange.location, to: range.endLocation)
                out.append(ns.substring(with: NSRange(location: a, length: b - a)))
            }
            return true
        }
        return out
    }

    @Test func aMatchInAClosedRunOfWakeUpsOpensTheRunAndItsRowAndClosingTheSearchFoldsThemBack() async throws {
        let m = try await openWakes()
        let c = m.controller
        #expect(c.storage.string.contains(closedRun) && c.turnText(wake(6)).isEmpty)
        try await search(m, "pangolin")
        #expect(m.search.hits.map(\.key) == [wake(5) + ":reply", wake(6) + ":reply"])
        // The match nearest the end is read as the words are typed: the run, the turn's row and the long reply open, and the word is marked.
        try await until { m.openKeys(of: self.wake(2)).contains("wakerun") && m.openKeys(of: self.wake(6)).isSuperset(of: ["fold", "reply"]) && m.search.lastMarks.currentStart != nil && m.search.lastMarks.firstMark != nil }
        #expect(TurnTextMaker.plain(c.turnText(wake(6))).contains("hidden pangolin"))
        let top = try #require(m.searchMarkTop)
        #expect(top >= 0 && top < c.viewportHeight, "the word is in the window: \(top) of \(c.viewportHeight)")
        // The other match is in the same run: only its own row opens.
        m.search.choose(m.search.hits[0])
        try await until { m.openKeys(of: self.wake(5)).contains("fold") && m.search.pendingScroll == nil && m.search.lastMarks.currentStart != nil }
        m.search.close()
        #expect(m.openKeys(of: wake(2)).isEmpty && m.openKeys(of: wake(5)).isEmpty && m.openKeys(of: wake(6)).isEmpty)
        #expect(c.storage.string.contains(closedRun) && !c.storage.string.contains("pangolin"))
        #expect(c.turnText(wake(6)).isEmpty, "a turn of the closed run has no text again")
    }

    @Test func aMatchInAFoldedWakeUpRowOpensItAndClosingTheSearchClosesIt() async throws {
        let m = try await openWakes()
        let row = wake(32)
        #expect(!m.controller.turnText(row).contains("still running"))
        try await search(m, "still running")
        try await until { m.openKeys(of: row).contains("fold") && m.search.lastMarks.currentStart != nil }
        #expect(m.controller.turnText(row).contains("still running") && m.search.lastMarks.drawn == 2, "each of the two words once: drawn \(m.search.lastMarks.drawn)")
        m.search.close()
        #expect(m.openKeys(of: row).isEmpty && !m.controller.turnText(row).contains("still running"))
    }

    @Test func aRunTheReaderOpenedStaysOpenWhenTheSearchCloses() async throws {
        let m = try await openWakes()
        let c = m.controller
        c.activate(link: ReaderAction.turn("wake", "run").link, atOffset: c.turnStart(wake(2))!)
        try await search(m, "pangolin")
        try await until { m.openKeys(of: self.wake(6)).contains("fold") && m.search.lastMarks.currentStart != nil }
        m.search.close()
        #expect(m.openKeys(of: wake(2)) == ["wakerun"] && m.openKeys(of: wake(6)).isEmpty)
        #expect(!c.storage.string.contains(closedRun) && !c.turnText(wake(6)).isEmpty, "the run is as the reader left it: a row for each turn")
    }

    @Test func aMatchInAnotherConversationsClosedRunIsFoldedBackToo() async throws {
        let m = try await openWakes()
        try await show(m, "srcy")
        try await search(m, "pangolin", scope: .all)
        let there = try #require(m.search.hits.first { $0.key == wake(6) + ":reply" })
        m.search.choose(there)
        try await until { m.session == self.wakes && m.openKeys(of: self.wake(6)).isSuperset(of: ["fold", "reply"]) && m.search.lastMarks.currentStart != nil }
        #expect(m.openKeys(of: wake(2)).contains("wakerun"))
        m.search.close()
        #expect(m.openKeys(of: wake(2)).isEmpty && m.controller.storage.string.contains(closedRun), "closed while it is on screen")
        // Closed while another conversation is on screen.
        try await show(m, "srcy")
        try await search(m, "pangolin", scope: .all)
        m.search.choose(try #require(m.search.hits.first { $0.key == wake(5) + ":reply" }))
        try await until { m.session == self.wakes && m.openKeys(of: self.wake(5)).contains("fold") && m.search.pendingScroll == nil }
        try await show(m, "srcy")
        m.search.close()
        try await show(m, wakes)
        #expect(m.openKeys(of: wake(2)).isEmpty && m.openKeys(of: wake(5)).isEmpty && m.controller.storage.string.contains(closedRun))
    }

    // MARK: The window, and what a search opened after the conversation moved on

    @Test func closingTheSearchLeavesTheRunsRowInTheWindowAlsoForAMatchInItsLastTurn() async throws {
        let m = try await openWakes { $0[13]["reply"] = words(200, "rep") + "\n\nThe last armadillo of the run."; $0[13]["reply_words"] = nil }
        try await search(m, "armadillo")
        try await until { m.openKeys(of: self.wake(13)).contains("reply") && m.search.pendingScroll == nil && m.search.lastMarks.firstMark != nil }
        m.controller.settle()
        m.search.close()
        m.controller.settle()
        #expect(inWindow(m, wake(2)), "\(place(m, wake(2)))")
    }

    @Test func closingTheSearchLeavesTheRowItOpenedInTheWindow() async throws {
        let m = try await openWakes { $0[32]["reply"] = words(200, "rep") + "\n\nThe armadillo is in this row."; $0[32]["reply_words"] = nil }
        try await search(m, "armadillo")
        try await until { m.openKeys(of: self.wake(32)).isSuperset(of: ["fold", "reply"]) && m.search.pendingScroll == nil && m.search.lastMarks.firstMark != nil }
        m.controller.settle()
        m.search.close()
        m.controller.settle()
        #expect(inWindow(m, wake(32)), "\(place(m, wake(32)))")
    }

    @Test func aMatchPickedInAConversationWithASearchOfItsOwnIsStillShownAndItsFoldsCloseWithThatSearch() async throws {
        let m = try await openWakes()
        try await search(m, "still running")
        try await until { m.openKeys(of: self.wake(32)).contains("fold") && m.search.pendingScroll == nil }
        try await show(m, "srcy")
        try await search(m, "pangolin", scope: .all)
        m.search.choose(try #require(m.search.hits.first { $0.key == wake(6) + ":reply" }))
        try await until { m.session == self.wakes && m.search.scope == .here && m.openKeys(of: self.wake(6)).isSuperset(of: ["fold", "reply"]) }
        m.controller.settle()
        #expect(inWindow(m, wake(6)), "\(place(m, wake(6)))")
        m.search.close()
        #expect([2, 6, 32].allSatisfy { m.openKeys(of: wake($0)).isEmpty } && m.controller.storage.string.contains(closedRun))
    }

    @Test func whatASearchOfAllConversationsOpenedIsFoldedBackAlsoWhenAnotherConversationsOwnSearchComesBack() async throws {
        let m = try await openWakes()
        try await show(m, "srcy")
        try await search(m, "reply")
        try await show(m, wakes)
        try await search(m, "pangolin", scope: .all)
        m.search.choose(try #require(m.search.hits.first { $0.key == wake(6) + ":reply" }))
        try await until { m.openKeys(of: self.wake(6)).contains("reply") && m.search.pendingScroll == nil }
        try await show(m, "srcy")
        #expect(m.search.scope == .here, "that conversation's own search is back")
        m.search.close()
        try await show(m, wakes)
        #expect(m.openKeys(of: wake(2)).isEmpty && m.openKeys(of: wake(6)).isEmpty && m.controller.storage.string.contains(closedRun))
    }

    @Test func afterAClearWhatYouOpenedStaysOpenAndWhatTheSearchOpenedFoldsBack() async throws {
        let name = "dev.local.conn.test.search-clear.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = DefaultsOpenStateStore(defaults: defaults)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-search-clear-\(UUID().uuidString)")
        var exchanges: [[String: Any]] = []
        let m = try await openWakes(store: store, folder: dir) { exchanges = $0 }
        let before = try #require(m.entry?.cacheKey)
        m.toggle("reply", atTurn: try #require(m.controller.uids.firstIndex(of: wake(34))))  // by hand
        try await search(m, "pangolin")
        try await until { m.openKeys(of: self.wake(6)).isSuperset(of: ["fold", "reply"]) && m.search.pendingScroll == nil }
        // A /clear: the conversation goes on under a new id, with the old one in its `ids`.
        let after = "srcz-after-a-clear"
        var next = exchanges[34]
        next["uid"] = FakeReaderData.uid(after, 0)
        exchanges.append(next)
        let c = FakeReaderData.wakesConversation()
        try FakeReaderData.write([.init(id: after, pane: c.pane, exchanges: exchanges, objectFields: c.objectFields, entryFields: ["ids": [wakes, after]])], to: dir)
        await m.pollOnce()
        try await until { m.entry?.id == after && m.controller.uids.last == FakeReaderData.uid(after, 0) }
        #expect(m.openKeys(of: wake(34)) == ["reply"], "what you opened stays open, as on the page: \(m.openKeys(of: wake(34)))")
        #expect(m.openKeys(of: wake(6)).isSuperset(of: ["fold", "reply"]))
        m.search.close()
        #expect([2, 6].allSatisfy { m.openKeys(of: wake($0)).isEmpty } && m.controller.storage.string.contains(closedRun) && !m.controller.storage.string.contains("pangolin"))
        m.flushOpenState()
        func kept(_ conversation: String) -> [String] { store.load(conversation: conversation).flatMap { t in t.keys.sorted().map { "\(t.turn):\($0)" } } }
        #expect(kept(try #require(m.entry?.cacheKey)) == [wake(34) + ":reply"] && kept(before).isEmpty, "\(kept(after)) \(kept(before))")
    }

    /// Holds the build of the whole conversation, so a test can act while only its newest turns are in.
    final class Latch { var open = false }

    @Test func aPickReplacedByALaterOneDoesNotPullTheWindowBack() async throws {
        let m = try await openWakes {
            $0[34]["reply"] = words(200, "rep") + "\n\nThe armadillo is past the cut."; $0[34]["reply_words"] = nil
            $0[38]["reply"] = "A pelican."; $0[38]["reply_words"] = nil
            $0[40]["reply"] = "Another pelican."; $0[40]["reply_words"] = nil
        }
        try await search(m, "pelican")  // a search of its own for this conversation
        try await until { m.search.pendingScroll == nil }
        try await show(m, "srcy")
        try await search(m, "armadillo", scope: .all)
        let latch = Latch()
        m.newestCount = 28
        m.afterBuild = { while !latch.open { try? await Task.sleep(nanoseconds: 10_000_000) } }
        m.search.choose(try #require(m.search.hits.first { $0.key == wake(34) + ":reply" }))
        // Its newest turns are in, with its own search back; the rest is still being built. The person steps to another match.
        try await until { m.session == self.wakes && m.phase == .ready && !m.whole && m.search.scope == .here && m.search.current == self.wake(40) + ":reply" }
        await m.search.settled()
        m.search.step(-1)
        try await until { m.search.current == self.wake(38) + ":reply" && m.search.pendingScroll == nil }
        latch.open = true
        try await until { m.whole }
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(m.openKeys(of: wake(34)).isEmpty, "the first pick was replaced: \(m.openKeys(of: wake(34)))")
    }

    @Test func aSearchParkedBeforeAClearComesBackAndFoldsItsMatchBackWhenItCloses() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-search-parked-\(UUID().uuidString)")
        var exchanges: [[String: Any]] = []
        let m = try await openWakes(folder: dir) { exchanges = $0 }
        try await search(m, "pangolin")
        try await until { m.openKeys(of: self.wake(6)).isSuperset(of: ["fold", "reply"]) && m.search.pendingScroll == nil }
        try await show(m, "srcy")
        // A /clear while this conversation is off screen.
        let after = "srcz-after-a-clear"
        let c = FakeReaderData.wakesConversation()
        let other = FakeReaderData.exchanges(id: "srcy", turns: 3, seed: 5)
        try FakeReaderData.write([.init(id: after, pane: c.pane, exchanges: exchanges, objectFields: c.objectFields, entryFields: ["ids": [wakes, after]]), .init(id: "srcy", pane: "Other", exchanges: other)], to: dir)
        try await show(m, after)
        #expect(m.search.isOpen && m.search.query == "pangolin", "its own search is back")
        m.search.close()
        #expect([2, 6].allSatisfy { m.openKeys(of: wake($0)).isEmpty } && m.controller.storage.string.contains(closedRun), "\([2, 6].map { m.openKeys(of: wake($0)) })")
    }

    /// Holds a source's conversation objects while shut, so a test can act while a conversation is on its way.
    actor Shut {
        private var shut = false
        func set(_ on: Bool) { shut = on }
        func pass() async { while shut { try? await Task.sleep(nanoseconds: 10_000_000) } }
    }
    struct ShutSource: ReaderSource {
        let inner: FolderReaderSource
        let gate: Shut
        func index() async throws -> LiveIndex { try await inner.index() }
        func object(_ path: String) async throws -> Data { await gate.pass(); return try await inner.object(path) }
    }

    @Test func aMatchInAConversationThatIsSlowToComeIsShownWhenItDoes() async throws {
        let shut = Shut()
        let m = try await openWakes(wrap: { ShutSource(inner: $0, gate: shut) })
        m.search.showPatience = 0.2
        try await show(m, "srcy")
        try await search(m, "pangolin", scope: .all)
        await shut.set(true)
        m.search.choose(try #require(m.search.hits.first { $0.key == wake(6) + ":reply" }))
        try await Task.sleep(nanoseconds: 700_000_000)  // past the watch, with nothing of the conversation in yet
        #expect(m.navigation.notice == nil, "nothing is said of a conversation that is not in: \(m.navigation.notice ?? "")")
        await shut.set(false)
        try await until { m.openKeys(of: self.wake(6)).isSuperset(of: ["fold", "reply"]) }
    }

    @Test func whatASearchOpenedIsNotKeptForTheNextLaunch() async throws {
        let name = "dev.local.conn.test.search-open.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = DefaultsOpenStateStore(defaults: defaults)
        let m = try await openWakes(store: store)
        let conversation = try #require(m.entry?.cacheKey)
        m.toggle("reply", atTurn: try #require(m.controller.uids.firstIndex(of: wake(34))))  // by hand
        try await search(m, "pangolin")
        try await until { m.openKeys(of: self.wake(6)).contains("fold") && m.search.pendingScroll == nil }
        func kept() -> [String] { store.load(conversation: conversation).flatMap { t in t.keys.sorted().map { "\(t.turn):\($0)" } } }
        m.flushOpenState()
        #expect(kept() == [wake(34) + ":reply"], "\(kept())")
        // A closed column lets the search go without folding anything back.
        m.release()
        m.flushOpenState()
        #expect(kept() == [wake(34) + ":reply"], "\(kept())")
    }

    @Test func aMatchPastTheCutOfYourOwnLongMessageOpensItAndClosingTheSearchCutsItAgain() async throws {
        let m = try await openWakes { $0[14]["input"] = words(130, "msg") + " The armadillo is at the end." }
        try await search(m, "armadillo")
        try await until { m.openKeys(of: self.wake(14)).contains("message") && m.search.lastMarks.drawn >= 1 }
        #expect(marked(m.controller) == ["armadillo"])
        m.search.close()
        #expect(!m.openKeys(of: wake(14)).contains("message"))
    }

    @Test func marksStayOnTheirWordsWhenARunIsOpenedByHandDuringASearch() async throws {
        let m = try await openWakes()
        try await search(m, "clean")  // in the reply of turn 14, after the first run
        try await until { self.marked(m.controller) == ["clean"] }
        m.controller.activate(link: ReaderAction.turn("wake", "run").link, atOffset: try #require(m.controller.turnStart(wake(2))))
        #expect(m.openKeys(of: wake(2)).contains("wakerun"))
        try await Task.sleep(nanoseconds: 400_000_000)
        m.controller.settle()
        #expect(marked(m.controller) == ["clean"], "\(marked(m.controller))")
    }

    @Test func aWakeUpRowWithNoReplyOpensAsAPressDoesAndDrawsNoCard() async throws {
        let m = try await openWakes { $0[32]["reply"] = ""; $0[32]["reply_words"] = 0; $0[32]["tools"] = 1; $0[32]["steps"] = [["k": "ran", "s": "grep armadillo Sources", "o": 0]] }
        try await search(m, "armadillo")
        // The page draws a card under a row only when there is a reply, so there is nowhere to mark the step.
        try await until { m.openKeys(of: self.wake(32)).contains("fold") && m.search.pendingScroll == nil }
        #expect(m.search.lastMarks.rows == 0 && !m.controller.turnText(wake(32)).contains("armadillo"))
        m.search.close()
        #expect(m.openKeys(of: wake(32)).isEmpty)
    }

    @Test func withTheWakeUpsShownThereIsNoRunOrRowToOpen() async throws {
        let m = try await openWakes()
        m.toggleWakes()
        try await search(m, "pangolin")
        try await until { m.openKeys(of: self.wake(6)).contains("reply") && m.search.pendingScroll == nil }
        #expect(!m.openKeys(of: wake(2)).contains("wakerun") && !m.openKeys(of: wake(6)).contains("fold"))
        m.search.close()
        #expect(!m.openKeys(of: wake(6)).contains("reply"))
    }

    @Test func closingTheSearchTakesTheMarksOff() async throws {
        let m = try await open()
        try await search(m, "quokka")
        try await until { m.search.lastMarks.drawn > 0 }
        m.search.close()
        #expect(m.search.lastMarks.drawn == 0 && m.search.lastMarks.rows == 0)
        #expect(m.search.terms.isEmpty)
    }

    @Test func theConversationOnScreenIsLoadedAndCounted() async throws {
        let m = try await open()
        #expect(m.search.loaded == 1 && m.search.latest["srch"] != nil)
        try await search(m, "quokka", scope: .here)
        #expect(m.search.note == "")
        m.search.close()
        m.search.open(.all)
        #expect(m.search.note.hasPrefix("Looks in "))
    }
}

#if os(macOS)
import AppKit

/// Slice Q5 part B: what the Cmd keys of the search do (the page's `keydown` handler, `template.html` near 4178).
@Suite("Native reader: the search's Cmd keys") struct SearchKeyRuleTests {
    func rule(_ key: String, shift: Bool = false, open: Bool = false, scope: SearchScope = .here, box: Bool = false) -> SearchKey {
        SearchKey.rule(key: key, shift: shift, isOpen: open, scope: scope, boxFocused: box)
    }

    @Test func cmdFOpensTheSearchOfThisConversationAndShiftCmdFTheOneOfAllOfThem() {
        #expect(rule("f") == .open(.here))
        #expect(rule("f", shift: true) == .open(.all))
    }

    @Test func cmdFAgainTakesTheBoxOrFallsThroughToTheMacsFindFromIt() {
        #expect(rule("f", open: true) == .focusBox)
        #expect(rule("f", open: true, box: true) == .macFind)
        // Shift from the box is the page's own: it still reaches for All conversations (which says why not, with this conversation's search on).
        #expect(rule("f", shift: true, open: true, box: true) == .open(.all))
        #expect(rule("f", shift: true, open: true, scope: .all) == .focusBox)
    }

    @Test func cmdGStepsOnlyWhileTheSearchIsOpen() {
        #expect(rule("g") == .none)
        #expect(rule("g", open: true) == .step(1))
        #expect(rule("g", shift: true, open: true) == .step(-1))
        #expect(rule("x", open: true) == .none)
    }

    @MainActor @Test func theReadersTallTextIsOwnedWhateverPartOfItIsOnScreen() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = root
        let key = SearchKeyView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        root.addSubview(key)
        // A tall document view stands for the reader's text view (an empty text view shrinks to its content, so it is not tall in a test).
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        let text = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 20_000))
        scroll.documentView = text
        root.addSubview(scroll)
        #expect(text.bounds.height > 10_000)
        #expect(key.owns(text))
        // Scrolled far down a document taller than two windows: its own middle is nowhere near the reader's frame, the part on screen is.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 15_000))
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(scroll.contentView.bounds.origin.y > 10_000 && text.visibleRect.height > 0 && text.visibleRect.height < 400)
        #expect(key.owns(text))
        // A view beside the reader, in the same window: not the reader's.
        let outside = NSView(frame: NSRect(x: 330, y: 0, width: 50, height: 50))
        root.addSubview(outside)
        #expect(!key.owns(outside))
        #expect(!key.owns(window))
    }

    /// A view that no scroll view clips has a `visibleRect` as wide as the window, seen from that view: its middle is the window's middle, which can fall inside the reader's
    /// frame (found by the unit run on the final head). The rule cuts it to the view's own bounds.
    @MainActor @Test func aPlainViewIsOwnedByWhereItIsAndNotByTheMiddleOfTheWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = root
        // A narrow reader at the left: the window's middle (200, 150) is beside it.
        let key = SearchKeyView(frame: NSRect(x: 0, y: 0, width: 100, height: 300))
        root.addSubview(key)
        let inside = NSView(frame: NSRect(x: 10, y: 10, width: 50, height: 50))
        root.addSubview(inside)
        let beside = NSView(frame: NSRect(x: 330, y: 0, width: 50, height: 50))
        root.addSubview(beside)
        let middle = NSView(frame: NSRect(x: 180, y: 130, width: 40, height: 40))
        root.addSubview(middle)
        #expect(key.owns(inside))
        #expect(!key.owns(beside))
        #expect(!key.owns(middle))
        // A hidden view is nobody's.
        inside.isHidden = true
        #expect(!key.owns(inside))
    }

    @Test func theSlashKeyIsTheSearchAndShiftIsLetThroughForIt() {
        #expect(JumpRules.action(forKey: "/") == .search)
        #expect(JumpRules.isBare(key: "/", command: false, option: false, control: false, shift: true))
        #expect(!JumpRules.isBare(key: "f", command: true, option: false, control: false, shift: false))
    }
}
#endif
