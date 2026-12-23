import Testing
import Foundation
@testable import ConnReader

/// Slice F1: what a reader has unfolded is remembered between launches, in bounds, keys only.
@Suite("Native reader: open parts are remembered", .serialized) @MainActor struct OpenStateTests {
    func scratch() -> (UserDefaults, String) {
        let name = "dev.local.conn.test.open-state.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }
    /// A clock that moves one second each time it is read.
    final class Clock { var t = 1_797_000_000.0; func read() -> Date { t += 1; return Date(timeIntervalSince1970: t) } }

    func store(_ d: UserDefaults, _ clock: Clock = Clock()) -> DefaultsOpenStateStore { DefaultsOpenStateStore(defaults: d, now: { clock.read() }) }

    @Test func aRoundTripKeepsTheTurnsInOrderWithTheirKeys() {
        let (d, name) = scratch(); defer { d.removePersistentDomain(forName: name) }
        let s = store(d)
        s.save(conversation: "c1", open: [("t2", ["reply"]), ("t1", ["run:0", "run:0:all", "note:3", "earlier"])])
        let back = s.load(conversation: "c1")
        #expect(back.map(\.turn) == ["t2", "t1"])
        #expect(back[0].keys == ["reply"] && back[1].keys == ["run:0", "run:0:all", "note:3", "earlier"])
        #expect(s.load(conversation: "nothing").isEmpty)
        // Nothing open removes the conversation.
        s.save(conversation: "c1", open: [])
        #expect(s.load(conversation: "c1").isEmpty)
    }

    @Test func twoConversationsDoNotMix() {
        let (d, name) = scratch(); defer { d.removePersistentDomain(forName: name) }
        let s = store(d)
        s.save(conversation: "a", open: [("t1", ["reply"])])
        s.save(conversation: "b", open: [("t1", ["earlier"]), ("t2", ["note:1"])])
        #expect(s.load(conversation: "a").map(\.keys) == [["reply"]])
        #expect(s.load(conversation: "b").map(\.turn) == ["t1", "t2"])
    }

    @Test func theSixtyFirstConversationEvictsTheLeastRecentlyUsed() {
        let (d, name) = scratch(); defer { d.removePersistentDomain(forName: name) }
        let s = store(d)
        for n in 0..<60 { s.save(conversation: "c\(n)", open: [("t", ["reply"])]) }
        // c0 is used again: it is now the newest, so the next one to leave is c1.
        s.save(conversation: "c0", open: [("t", ["reply"]), ("u", ["earlier"])])
        s.save(conversation: "c60", open: [("t", ["reply"])])
        #expect(s.load(conversation: "c1").isEmpty)
        #expect(!s.load(conversation: "c0").isEmpty && !s.load(conversation: "c2").isEmpty && !s.load(conversation: "c60").isEmpty)
        let kept = (0...60).filter { !s.load(conversation: "c\($0)").isEmpty }
        #expect(kept.count == 60)
    }

    @Test func twoHundredAndOneTurnsKeepTheNewestTwoHundred() {
        let (d, name) = scratch(); defer { d.removePersistentDomain(forName: name) }
        let s = store(d)
        s.save(conversation: "c", open: (0..<201).map { ("t\($0)", ["reply"]) })
        let back = s.load(conversation: "c")
        #expect(back.count == 200 && back.first?.turn == "t1" && back.last?.turn == "t200")
    }

    @Test func aHostileOrForeignKeyIsNotWrittenAndNotReadBack() throws {
        let (d, name) = scratch(); defer { d.removePersistentDomain(forName: name) }
        let s = store(d)
        let long = String(repeating: "a", count: 65)
        let bad = ["../x", "", long, "pinned:3", "hidden:t1", "task:7", "run:", "run:x", "run:1:all:all", "note:-1", "reply ", "REPLY", "run:1234567", "conn-reader:toggle?k=reply"]
        s.save(conversation: "c", open: [("t1", Set(bad + ["reply"])), ("t2", Set(bad))])
        // Only the good key of the first turn is kept; the second turn has nothing and is not kept at all.
        #expect(s.load(conversation: "c").map(\.keys) == [["reply"]])
        #expect(s.load(conversation: "c").map(\.turn) == ["t1"])
        // A value written by hand with such keys reads back as less.
        let raw = #"{"v":1,"c":{"c":{"at":1,"t":[{"id":"t1","k":["../x","","\#(long)","earlier","pinned:1"]},{"id":"","k":["reply"]},{"id":"t1","k":["reply"]}]}}}"#
        d.set(Data(raw.utf8), forKey: DefaultsOpenStateStore.key)
        #expect(s.load(conversation: "c").map(\.keys) == [["earlier"]])
        // A value that is not ours, or damaged, is nothing.
        d.set(Data("not json".utf8), forKey: DefaultsOpenStateStore.key)
        #expect(s.load(conversation: "c").isEmpty)
        d.set(Data(#"{"v":2,"c":{}}"#.utf8), forKey: DefaultsOpenStateStore.key)
        #expect(s.load(conversation: "c").isEmpty)
        // Bounds on a conversation id too.
        s.save(conversation: String(repeating: "x", count: 201), open: [("t", ["reply"])])
        #expect(s.load(conversation: String(repeating: "x", count: 201)).isEmpty)
        #expect(OpenKeys.isFold("run:0") && OpenKeys.isFold("run:12:all") && OpenKeys.isFold("note:5") && OpenKeys.isFold("earlier"))
        #expect(OpenKeys.isFold("fold") && OpenKeys.isFold("wakerun") && !OpenKeys.isFold("wakes"), "a wake-up row and a run are kept; the switch that shows them all is not")
    }

    // MARK: In the model

    func words(_ n: Int, _ prefix: String = "w") -> String { (1...n).map { "\(prefix)\($0)" }.joined(separator: " ") }
    func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain(done, sourceLocation: sourceLocation)
    }
    func exchanges() -> [[String: Any]] {
        var ex = FakeReaderData.exchanges(id: "mem", turns: 12, seed: 4)
        ex[4]["reply"] = words(120, "long") + "\n\nlast words"
        ex[4]["reply_words"] = nil; ex[4]["verdict"] = "none"
        ex[6]["steps"] = (0..<12).map { ["k": "ran", "s": "cmd \($0)", "o": 0] }
        ex[6]["narration"] = []
        return ex
    }
    func uid(_ n: Int) -> String { FakeReaderData.uid("mem", n) }
    func model(_ dir: URL, _ s: OpenStateStore?, cache: URL? = nil) async throws -> ReaderModel {
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: cache, openStore: s)
        m.openSaveDelay = 0.2
        m.show(session: "mem")
        try await until { m.phase == .ready && m.whole }
        return m
    }
    func folder(_ ex: [[String: Any]]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-open-\(UUID().uuidString)")
        try FakeReaderData.write([.init(id: "mem", pane: "Mem", exchanges: ex)], to: dir)
        return dir
    }

    @Test func aFoldLeftOpenIsOpenInANewModelOverTheSameStore() async throws {
        let (d, name) = scratch(); defer { d.removePersistentDomain(forName: name) }
        let dir = try folder(exchanges())
        let s = store(d)
        let a = try await model(dir, s)
        a.toggle("reply", atTurn: 4)
        a.toggle("run:0", atTurn: 6)
        #expect(a.controller.storage.string.contains("long120"))
        a.flushOpenState()
        // "Quit and reopen": a new model, a new controller, the same store.
        let b = try await model(dir, s)
        #expect(b.openKeys(of: uid(4)) == ["reply"] && b.openKeys(of: uid(6)) == ["run:0"])
        #expect(b.controller.storage.string.contains("long120") && b.controller.storage.string.contains("cmd 9"))
        #expect(b.controller.storage.string == a.controller.storage.string)
        // Closing it is remembered too.
        b.toggle("reply", atTurn: 4)
        b.flushOpenState()
        let c = try await model(dir, s)
        #expect(c.openKeys(of: uid(4)).isEmpty && c.openKeys(of: uid(6)) == ["run:0"])
    }

    @Test func aWriteWaitsForTheDelayAndABurstIsOneWrite() async throws {
        let (d, name) = scratch(); defer { d.removePersistentDomain(forName: name) }
        let s = store(d)
        let m = try await model(try folder(exchanges()), s)
        let before = s.writes
        m.toggle("reply", atTurn: 4); m.toggle("run:0", atTurn: 6); m.toggle("reply", atTurn: 4); m.toggle("reply", atTurn: 4)
        #expect(s.writes == before, "nothing is written inside the delay")
        try await until { s.writes > before }
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(s.writes == before + 1)
        #expect(s.load(conversation: "mem").map(\.turn).sorted() == [uid(4), uid(6)].sorted())
    }

    @Test func aTurnTheConversationNoLongerHasIsDroppedWhenItLoads() async throws {
        let (d, name) = scratch(); defer { d.removePersistentDomain(forName: name) }
        let s = store(d)
        s.save(conversation: "mem", open: [("gone-turn", ["reply"]), (uid(4), ["reply"])])
        let m = try await model(try folder(exchanges()), s)
        #expect(m.open["gone-turn"] == nil && m.openKeys(of: uid(4)) == ["reply"])
        m.flushOpenState()
        #expect(s.load(conversation: "mem").map(\.turn) == [uid(4)])
    }

    @Test func theBuildCacheHoldsNoOpenedTurn() async throws {
        let (d, name) = scratch(); defer { d.removePersistentDomain(forName: name) }
        let s = store(d)
        s.save(conversation: "mem", open: [(uid(4), ["reply"])])
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("reader-open-cache-\(UUID().uuidString)")
        let m = try await model(try folder(exchanges()), s, cache: cache)
        #expect(m.controller.storage.string.contains("long120"))
        try await until { m.cacheWrites > 0 }
        let cached = BuildCache.load(cache, id: "mem")
        #expect(cached[uid(4)] == nil || !(cached[uid(4)]?.text.contains("long120") ?? false))
        #expect(cached[uid(5)] != nil && !cached.values.contains { $0.opened })
    }

    @Test func aModelWithNoStoreRemembersNothingAndOnlyFoldKeysReachTheStore() async throws {
        let (d, name) = scratch(); defer { d.removePersistentDomain(forName: name) }
        let dir = try folder(exchanges())
        let plain = try await model(dir, nil)
        plain.toggle("reply", atTurn: 4)
        plain.flushOpenState()
        #expect(d.data(forKey: DefaultsOpenStateStore.key) == nil)
        // A key that is not a fold's (another slice's) is not written even if it is in a turn's open set: toggle takes any valid key.
        let s = store(d)
        let m = try await model(dir, s)
        m.toggle("pinned:1", atTurn: 4)
        m.toggle("reply", atTurn: 5)
        m.flushOpenState()
        #expect(s.load(conversation: "mem").map(\.keys) == [["reply"]])
    }
}
