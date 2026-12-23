import Testing
import Foundation
#if os(macOS)
import AppKit
#endif
@testable import ConnReader

/// Links to other sessions and to keys in the reader's model, on made-up conversations in a temporary folder: a label that comes into the list after a
/// turn was drawn becomes a link without a rebuild, one that goes loses it, and the cached turn never holds one.
@Suite("Native reader: links to other sessions in the model", .serialized) @MainActor struct SessionLinkModelTests {
    let idA = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", idB = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", idC = "cccccccc-cccc-4ccc-8ccc-cccccccccccc", idD = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"

    func ex(_ conv: String, _ n: Int, _ reply: String, keys: [String: String] = [:]) -> [String: Any] {
        var e = FakeReaderData.exchange(conv, n, at: 1_796_000_000 + Double(n) * 600, reply: reply, input: "q\(n)", steps: 0)
        if !keys.isEmpty { e["key_links"] = keys }
        return e
    }
    func uid(_ conv: String, _ n: Int) -> String { FakeReaderData.uid(conv, n) }
    /// The conversation that names others: a label that is in the list, a label that is not (yet), its own, a code span and a code block.
    func source() -> FakeReaderData.Conversation {
        .init(id: idA, pane: "fm-source-tab", exchanges: [
            ex(idA, 0, "The worker is in leader-target and also ghost-late-tab. Code `leader-target` and `leader-target --force`. I am fm-source-tab.\n\n```\nleader-target\n```"),
            ex(idA, 1, "Nothing here to link."),
            ex(idA, 2, "Answer E1 please.", keys: ["E1": uid(idA, 0)]),
        ])
    }
    func target(last: Int = 1) -> FakeReaderData.Conversation { .init(id: idB, pane: "leader-target", exchanges: FakeReaderData.exchanges(id: idB, turns: last, seed: 2)) }
    func late() -> FakeReaderData.Conversation { .init(id: idC, pane: "ghost-late-tab", exchanges: FakeReaderData.exchanges(id: idC, turns: 1, seed: 3)) }
    func folder(_ convs: [FakeReaderData.Conversation]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-links-\(UUID().uuidString)")
        try FakeReaderData.write(convs, to: dir)
        return dir
    }
    func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain(done, sourceLocation: sourceLocation)
    }
    /// `door: false` is a model nobody gave a way to show another session (a Watch column's): it draws no session link.
    func open(_ dir: URL, cache: URL? = nil, door: Bool = true) async throws -> ReaderModel {
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: cache)
        if door { m.onOpenSession = { _ in } }
        m.show(session: idA)
        try await until { m.phase == .ready && m.whole }
        return m
    }
    func links(_ m: ReaderModel, to id: String, turn n: Int, in conv: String? = nil) -> Int {
        m.controller.linkCount(prefix: ReaderAction.turn("session", id).link, inTurn: uid(conv ?? idA, n))
    }
    #if os(macOS)
    func color(_ m: ReaderModel, of word: String, turn n: Int) -> NSColor? {
        let c = m.controller
        guard let start = c.turnStart(uid(idA, n)) else { return nil }
        let r = (c.storage.string as NSString).range(of: word, range: NSRange(location: start, length: c.storage.length - start))
        return r.location == NSNotFound ? nil : c.storage.attribute(.foregroundColor, at: r.location, effectiveRange: nil) as? NSColor
    }
    #endif

    @Test func aLabelInTheListIsALinkAndOneThatIsNotIsNotAndTheConversationOnScreenIsNotLinkedToItself() async throws {
        let m = try await open(try folder([source(), target()]))
        #expect(m.turnCount == 3)
        // Prose and a code span that is only the name; not the command, not the code block, not the label that is not listed, not its own label.
        #expect(links(m, to: idB, turn: 0) == 2)
        #expect(links(m, to: idC, turn: 0) == 0 && links(m, to: idA, turn: 0) == 0)
        #expect(m.controller.linkCount(prefix: ReaderAction.turn("session", idB).link, inTurn: uid(idA, 1)) == 0)
        #expect(m.controller.isTextKit2)
    }

    @Test func aLabelThatComesIntoTheListLaterBecomesALinkWithNoRebuildAndOneThatGoesLosesIt() async throws {
        let dir = try folder([source(), target()])
        let m = try await open(dir)
        let text = m.controller.storage.string, built = m.stats.built, edits = m.controller.sessionLinkEdits
        #expect(links(m, to: idC, turn: 0) == 0)
        try FakeReaderData.write([source(), target(), late()], to: dir)
        await m.pollOnce()
        #expect(links(m, to: idC, turn: 0) == 1, "ghost-late-tab is a link now")
        #expect(links(m, to: idB, turn: 0) == 2, "the others are as they were")
        #expect(m.controller.sessionLinkEdits == edits + 1, "only the turn that names it was edited")
        #expect(m.controller.storage.string == text && m.stats.built == built, "no character changed and nothing was built again")
        #expect(m.controller.isTextKit2)
        #if os(macOS)
        #expect(color(m, of: "ghost-late-tab", turn: 0) == Styles.color(.mate), "the page's purple (a.session-ref), slice Q2")
        #endif
        // The tab closes: the link goes and the words have the colour they were built with.
        try FakeReaderData.write([source(), target()], to: dir)
        await m.pollOnce()
        #expect(links(m, to: idC, turn: 0) == 0 && links(m, to: idB, turn: 0) == 2)
        #expect(m.controller.sessionLinkEdits == edits + 2)
        #if os(macOS)
        #expect(color(m, of: "ghost-late-tab", turn: 0) == Styles.color(.label))
        #endif
        #expect(m.controller.storage.string == text)
    }

    @Test func aListThatOnlyMovedACountOrANewestTimeTouchesNothingAndATabNoReplyNamesTouchesNothingEither() async throws {
        let dir = try folder([source(), target()])
        let m = try await open(dir)
        let edits = m.controller.sessionLinkEdits, signature = m.controller.sessionRefs.signature
        try FakeReaderData.write([source(), target(last: 5)], to: dir)
        await m.pollOnce()
        #expect(m.controller.sessionLinkEdits == edits && m.controller.sessionRefs.signature == signature, "the same labels and ids: nothing is looked at")
        try FakeReaderData.write([source(), target(last: 5), .init(id: idD, pane: "fm-nobody-names-this", exchanges: FakeReaderData.exchanges(id: idD, turns: 1, seed: 4))], to: dir)
        await m.pollOnce()
        #expect(m.controller.sessionRefs.signature != signature, "a tab came, so the signature moved")
        #expect(m.controller.sessionLinkEdits == edits, "but no turn names it")
    }

    @Test func aBuiltTurnAndTheCacheFileNeverHoldALinkToAnotherSession() async throws {
        let dir = try folder([source(), target()])
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("reader-links-cache-\(UUID().uuidString)")
        let m = try await open(dir, cache: cache)
        #expect(links(m, to: idB, turn: 0) == 2)
        try await until { m.cacheWrites > 0 }
        let cached = BuildCache.load(cache, id: idA)
        #expect(cached.count == 3 && cached.values.allSatisfy { !$0.links.contains { $0.contains("a=session") } }, "a link of the session kind is decided when text is put in the view")
        let conv = try LiveConversation.decode(Data(contentsOf: dir.appendingPathComponent("s/\(idA).json")))
        #expect(BuildCache.encode([TurnTextMaker.make(conv.turns[0])]) == BuildCache.encode([TurnTextMaker.make(conv.turns[0])]))
    }

    @Test func aLiveTurnAndAFoldedReplyGetTheirLinksToo() async throws {
        let dir = try folder([source(), target()])
        let m = try await open(dir)
        var ext = source().exchanges
        // A new turn at the end, and an older one that folds with the label behind the fold.
        let long = (1...600).map { "w\($0)" }.joined(separator: " ") + " then leader-target at the end"
        ext[1]["reply"] = long; ext[1]["reply_words"] = 606
        ext.append(ex(idA, 3, "Live: leader-target again."))
        let conv = try LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": idA, "exchanges": ext]))
        await m.apply(conv)
        #expect(m.controller.turnCount == 4 && links(m, to: idB, turn: 3) == 1, "a live turn is decorated as it is appended")
        #expect(links(m, to: idB, turn: 1) == 0 && !m.controller.turnText(uid(idA, 1)).contains("then leader-target"), "behind the fold there is nothing to link yet")
        m.toggle("reply", atTurn: 1)
        #expect(links(m, to: idB, turn: 1) == 1, "the label is a link when the fold opens")
        m.toggle("reply", atTurn: 1)
        #expect(links(m, to: idB, turn: 1) == 0)
    }

    @Test func aClickOnASessionLinkAsksTheAppToShowThatConversationAndAKeyLinkGoesToTheTurnThatAskedIt() async throws {
        let m = try await open(try folder([source(), target()]))
        var shown: [String] = []
        m.onOpenSession = { shown.append($0) }
        let c = m.controller
        let sessionLink = ReaderAction.turn("session", idB).link, keyLink = ReaderAction.turn("key", uid(idA, 0)).link
        let at = try #require(c.offset(ofLink: sessionLink, inTurn: uid(idA, 0)))
        #expect(c.activate(link: sessionLink, atOffset: at) && shown == [idB])
        // With nothing set the link does nothing and nothing fails.
        m.onOpenSession = nil
        #expect(c.activate(link: sessionLink, atOffset: at))
        // The key in turn 2 is a link to turn 0.
        let keyAt = try #require(c.offset(ofLink: keyLink, inTurn: uid(idA, 2)))
        c.scrollToTurn(uid: uid(idA, 2)); c.settle()
        #expect(c.activate(link: keyLink, atOffset: keyAt))
        #expect(!m.pinMissed)
        // A key that points at a turn that is not there says so, as a pin does.
        #expect(c.activate(link: ReaderAction.turn("key", "no-such-turn").link, atOffset: keyAt))
        #expect(m.pinMissed)
    }

    @Test func aModelWithNoDoorToAnotherSessionDrawsNoSessionLinkAndGainsThemWhenItGetsOne() async throws {
        let m = try await open(try folder([source(), target()]), door: false)
        #expect(m.turnCount == 3)
        #expect(links(m, to: idB, turn: 0) == 0, "a link that opens nothing is not drawn")
        #expect(m.controller.linkCount(prefix: ReaderAction.turn("key", uid(idA, 0)).link, inTurn: uid(idA, 2)) == 1, "a key link needs no door")
        m.onOpenSession = { _ in }
        #expect(links(m, to: idB, turn: 0) == 2, "the links come when the door is set, with no turn built again")
        m.onOpenSession = nil
        #expect(links(m, to: idB, turn: 0) == 0, "and go when it is taken away")
    }

    @Test func aCmdClickGoesToTheReaderDoorWhenOneIsSetAndAPlainClickOrNoReaderDoorGoesToThePlainDoor() async throws {
        let m = try await open(try folder([source(), target()]))
        var plain: [String] = [], reader: [String] = []
        var cmd = false
        m.onOpenSession = { plain.append($0) }
        m.commandHeld = { cmd }
        let c = m.controller
        let link = ReaderAction.turn("session", idB).link
        let at = try #require(c.offset(ofLink: link, inTurn: uid(idA, 0)))
        // No reader door: a Cmd-click is a plain click.
        cmd = true
        #expect(c.activate(link: link, atOffset: at) && plain == [idB] && reader.isEmpty)
        // With the door a Cmd-click goes to it alone, and a plain click still goes to the plain door.
        m.onOpenSessionInReader = { reader.append($0) }
        #expect(c.activate(link: link, atOffset: at) && plain == [idB] && reader == [idB])
        cmd = false
        #expect(c.activate(link: link, atOffset: at) && plain == [idB, idB] && reader == [idB])
        // The reader door alone draws no link: the plain door is what makes links.
        m.onOpenSession = nil
        #expect(links(m, to: idB, turn: 0) == 0)
    }

    @Test func theKeyLinkIsInTheBuiltTurnAndOnlyWhereTheReplyNamesIt() async throws {
        let m = try await open(try folder([source(), target()]))
        let keyLink = ReaderAction.turn("key", uid(idA, 0)).link
        #expect(m.controller.linkCount(prefix: keyLink, inTurn: uid(idA, 2)) == 1)
        #expect(m.controller.linkCount(prefix: "conn-reader:turn?a=key", inTurn: uid(idA, 0)) == 0)
    }
}
