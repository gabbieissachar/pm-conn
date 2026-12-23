import Testing
import Foundation
import ConnCore

private let now = Date(timeIntervalSince1970: 1_796_000_000)
private let sep = "\u{1F}"

private func feedJSON(source: String? = "store", heartbeat: Double?, generated: Date = now, marks: String = "[]", asks: String = #"[{"pane_id":"w1:p1","herdr":"demo","session":"0a1b2c3d-0000-4000-8000-000000000001","message":"turn-9f8e7d","lines":["Which rule?"],"at":"2026-11-06T08:40:00+00:00","tags":[],"older":false}]"#) -> Data {
    let iso = ISO8601DateFormatter().string(from: generated)
    let parts = [source.map { #""source":"\#($0)""# }, heartbeat.map { #""heartbeat_at":\#($0)"# }, #""generated_at":"\#(iso)""#, #""marks":\#(marks)"#, #""asks":\#(asks)"#].compactMap { $0 }
    return Data("{\(parts.joined(separator: ","))}".utf8)
}

@Suite("Store asks: the feed the daemon writes") struct StoreFeedTests {
    @Test func theStoresFeedIsTheReadersShapeWithItsOwnFields() throws {
        let feed = try #require(StoreAsksFeed.parse(feedJSON(heartbeat: now.timeIntervalSince1970 - 2, marks: #"[{"key":"demo\u001fw1:p1\u001fturn-9f8e7d","state":"read","at":1795999990.5,"device":"phone"}]"#)))   // as Python writes the unit separator: escaped
        #expect(feed.feed.asks.map(\.paneID) == ["w1:p1"] && feed.feed.asks.first?.message == "turn-9f8e7d")
        #expect(feed.heartbeatAt == now.addingTimeInterval(-2))
        #expect(feed.marks == [AskMark(key: "demo\(sep)w1:p1\(sep)turn-9f8e7d", isRead: true, at: Date(timeIntervalSince1970: 1_795_999_990.5), device: "phone")])
    }

    @Test func aFeedThatDoesNotSayItIsTheStoresIsNotTheStoresFeed() {
        #expect(StoreAsksFeed.parse(feedJSON(source: nil, heartbeat: now.timeIntervalSince1970)) == nil)
        #expect(StoreAsksFeed.parse(feedJSON(source: "reader", heartbeat: now.timeIntervalSince1970)) == nil)
        #expect(StoreAsksFeed.parse(Data("{}".utf8)) == nil)
        #expect(StoreAsksFeed.parse(Data("not json".utf8)) == nil)
    }

    @Test func aMarkThatCannotBeUsedIsDroppedAndTheNewestOfAKeyWins() throws {
        let marks = #"[{"key":"","state":"read","at":1.0},{"key":"k1","state":"maybe","at":2.0},{"key":"k2","state":"read"},{"key":"k3","state":"read","at":100},{"key":"k3","state":"unread","at":200},{"key":"k3","state":"read","at":150}]"#
        let feed = try #require(StoreAsksFeed.parse(feedJSON(heartbeat: now.timeIntervalSince1970, marks: marks)))
        #expect(feed.marks == [AskMark(key: "k3", isRead: false, at: Date(timeIntervalSince1970: 200), device: "")])
    }

    @Test func aFeedIsFreshWhileItsClockAndTheIngestHeartbeatAreRecent() throws {
        let beat = now.timeIntervalSince1970
        let fresh = try #require(StoreAsksFeed.parse(feedJSON(heartbeat: beat - 3, generated: now.addingTimeInterval(-2))))
        #expect(fresh.isFresh(now: now))
        #expect(fresh.isFresh(now: now.addingTimeInterval(25)))
        #expect(!fresh.isFresh(now: now.addingTimeInterval(40)), "the daemon stopped: nothing has rewritten the feed")
        let ingestStalled = try #require(StoreAsksFeed.parse(feedJSON(heartbeat: beat - 90, generated: now)))
        #expect(!ingestStalled.isFresh(now: now), "the daemon runs but its ingest does not beat")
        let noBeat = try #require(StoreAsksFeed.parse(feedJSON(heartbeat: nil)))
        #expect(!noBeat.isFresh(now: now), "a feed with no heartbeat says nothing about a live daemon")
    }

    @Test func theFeedAndTheSpoolAreWhereTheStoreKeepsThem() {
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(OpenAsksSource.storeFeedURL(environment: [:], home: home).path == "/Users/someone/.config/conn-transcript-reader/store/open-asks.json")
        #expect(OpenAsksSource.storeSpoolURL(environment: [:], home: home).path == "/Users/someone/.config/conn-transcript-reader/store/marks-spool")
        #expect(OpenAsksSource.storeFeedURL(environment: ["CONN_READER_STORE_DIR": "/tmp/lab-store"], home: home).path == "/tmp/lab-store/open-asks.json")
        #expect(OpenAsksSource.storeSpoolURL(environment: ["CONN_READER_STORE_DIR": ""], home: home).path.hasSuffix("/.config/conn-transcript-reader/store/marks-spool"))
    }

    @Test func theFeedFileIsReadAndAMissingOrTornOneIsNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("store-feed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("open-asks.json")
        #expect(OpenAsksSource.fetchStore(file) == nil)
        try Data(#"{"source":"store","asks":[{"pane_id":"w"#.utf8).write(to: file)
        #expect(OpenAsksSource.fetchStore(file) == nil, "half a file says nothing")
        try feedJSON(heartbeat: now.timeIntervalSince1970).write(to: file)
        #expect(OpenAsksSource.fetchStore(file)?.feed.asks.count == 1)
    }
}

@Suite("Store asks: the read state the store shares") struct StoreMarksTests {
    private func mark(_ key: String, read: Bool, at: Double, device: String = "mac") -> AskMark { AskMark(key: key, isRead: read, at: Date(timeIntervalSince1970: at), device: device) }
    private let base = 1_795_000_000.0

    @Test func theStoresMarksSetAndClearConnsReadState() {
        let mine = AskReadState(marked: ["a": base + 1, "b": base + 2])
        let merged = mine.merged(with: [mark("a", read: false, at: base + 10, device: "phone"), mark("c", read: true, at: base + 11, device: "phone")], now: Date(timeIntervalSince1970: base + 20))
        #expect(merged.marked == ["b": base + 2, "c": base + 11], "a was unmarked on the phone, c was read there, b is something the store has not heard of: it stays")
    }

    @Test func aClickTheFeedHasNotCarriedBackYetStandsOverWhatTheFeedSaysOfThatAsk() {
        let mine = AskReadState(marked: [:])
        let click = mark("a", read: true, at: base + 10)
        // The feed was written before the daemon applied the click: it still says the ask is unread, from an older mark.
        let merged = mine.merged(with: [mark("a", read: false, at: base + 5, device: "phone")], pending: ["a": click], now: Date(timeIntervalSince1970: base + 11))
        #expect(merged.marked == ["a": base + 10])
        // A mark made on the phone after the click wins.
        let later = mine.merged(with: [mark("a", read: false, at: base + 15, device: "phone")], pending: ["a": click], now: Date(timeIntervalSince1970: base + 16))
        #expect(later.marked.isEmpty)
    }

    @Test func theLedgerLetsGoOfAMarkOnceTheFeedHasItOrTheDaemonHasBeenDownTooLong() {
        var ledger = AskMarkLedger()
        ledger.record(mark("a", read: true, at: base))
        ledger.record(mark("b", read: true, at: base))
        ledger.settle(with: [mark("a", read: true, at: base)], now: Date(timeIntervalSince1970: base + 1))
        #expect(Set(ledger.pending.keys) == ["b"])
        ledger.settle(with: [], now: Date(timeIntervalSince1970: base + AskMarkLedger.patience + 1))
        #expect(ledger.pending.isEmpty)
    }

    @Test func readsTheStoreDoesNotKnowAreMarksToSend() {
        let mine = AskReadState(marked: ["old": base + 1, "known": base + 2])
        let missing = mine.marksMissing(from: [mark("known", read: true, at: base + 2)])
        #expect(missing.map(\.key) == ["old"] && missing.first?.isRead == true && missing.first?.at == Date(timeIntervalSince1970: base + 1))
    }

    @Test func aMarkIsADroppedFileTheDaemonCanRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("marks-spool-\(UUID().uuidString)")
        let key = "demo\(sep)w1:p1\(sep)turn-9f8e7d"
        let file = try StoreMarkSpool.write(mark(key, read: true, at: base + 0.25), to: folder)
        let body = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(body["v"] as? Int == 1 && body["kind"] as? String == "ask_read" && body["key"] as? String == key && body["state"] as? String == "read" && body["device"] as? String == "mac")
        #expect((body["at"] as? Double) == base + 0.25)
        #expect(file.pathExtension == "json" && !file.lastPathComponent.hasPrefix("."))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names == [file.lastPathComponent], "no temporary file is left beside it")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        try StoreMarkSpool.write(mark(key, read: false, at: base + 1), to: folder)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2, "an unread mark is its own file")
    }

    @Test func aKeyTheDaemonWouldRefuseIsNotWritten() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("marks-spool-\(UUID().uuidString)")
        #expect(throws: StoreMarkSpool.SpoolError.self) { try StoreMarkSpool.write(AskMark(key: "", isRead: true, at: now), to: folder) }
        #expect(throws: StoreMarkSpool.SpoolError.self) { try StoreMarkSpool.write(AskMark(key: String(repeating: "k", count: 513), isRead: true, at: now), to: folder) }
    }
}
