import Testing
import Foundation
@testable import ConnReader

/// Multi-machine slice X1, task 1: the native reader accepts a far conversation's object, decodes the machine fields without ever failing,
/// and files a far conversation's cache and folds apart from a local one.
@Suite("Native reader: other machines' conversations (X1 task 1)") struct MachineFieldsTests {
    func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }
    func decode(_ o: Any) throws -> LiveIndex { try JSONDecoder().decode(LiveIndex.self, from: json(o)) }

    @Test func theObjectRuleTakesOneMoreShapeAndNothingElse() {
        for good in ["s/a.json", "n/a.json", "m/sigma/s/a.json", "m/sigma/a/a.json", "m/s1-x/s/ABC_def-9.json", "m/\(String(repeating: "a", count: 16))/s/\(String(repeating: "x", count: 64)).json"] {
            #expect(ObjectPath.valid(good), "\(good)")
        }
        let bad = ["m/sigma/n/a.json", "m/Sigma/s/a.json", "m/sigma/x/s/a.json", "m/sigma/s/../a.json", "m/sigma/s/s/a.json", "http://x/s/a.json", "m//s/a.json",
                   "m/1sigma/s/a.json", "m/-sigma/s/a.json", "m/sigma_1/s/a.json", "m/sigma.1/s/a.json", "m/\(String(repeating: "a", count: 17))/s/a.json",
                   "m/sigma/s/\(String(repeating: "x", count: 65)).json", "m/sigma/s/.json", "m/sigma/s/a.b.json", "m/sigma/s/a.json.enc", "m/sigma/s/a.html",
                   "m/sigma/s/a.json\n", "m/sigma/index.json", "m/sigma", "m/", "/m/sigma/s/a.json", "m/sigma/s/a%2f.json", "m/sigma/t/a.json", "m/sigma/sa/a.json", "m/sigma/s/a/b.json"]
        for b in bad { #expect(!ObjectPath.valid(b), "\(b.debugDescription)") }
    }

    /// A value that is no machine id reads as none, but for an object under `m/<machine>/`: the folder says whose it is, so a far text is never
    /// taken for this machine's, which would turn its actions on.
    @Test func aFarEntryCarriesItsMachineAndTheObjectFolderSaysItWhereTheFieldDoesNot() throws {
        let idx = try decode(["conversations": [
            ["id": "a", "object": "m/sigma/s/a.json", "machine": "sigma"],
            ["id": "b", "object": "s/b.json"],
            ["id": "c", "object": "s/c.json", "machine": "Sigma!"],
            ["id": "d", "object": "m/sigma/s/d.json", "machine": 7],
            ["id": "e", "object": "m/sigma/s/e.json", "machine": NSNull()],
        ]])
        #expect(idx.conversations.map(\.machine) == ["sigma", nil, nil, "sigma", "sigma"])
        #expect(idx.conversations.count == 5, "an entry with a bad machine is still listed")
    }

    @Test func theMachinesBlockDecodesAndToleratesWhatItDoesNotKnow() throws {
        let idx = try decode(["as_of": 9, "conversations": [], "machines": [
            ["id": "mac", "label": "The Mac", "tier": "private", "self": true, "status": "up"],
            ["id": "sigma", "label": "sigma-1", "tier": "shared", "status": "up", "as_of": 1_797_000_100, "listed_at": 1_797_000_090, "sessions": 2, "shadowed": 1, "skew": 0.4, "phone": true, "caps": ["send", "files"], "future": ["x": 1]],
            ["id": "other", "label": "Other", "status": "down", "since": 1_797_000_000, "reason": "connecting"],
            ["id": "old", "label": "Old", "status": "needs_update", "mine": ["api": 2, "commit": "abc"], "theirs": ["api": 1, "commit": "def"]],
            ["id": "odd", "status": "sleeping", "sessions": "3"],
            ["label": "no id"],
            ["id": "Bad Id", "status": "up"],
            "not an object",
        ]])
        #expect(idx.machines.map(\.id) == ["mac", "sigma", "other", "old", "odd"], "an element with no valid id is left out, the rest stay")
        #expect(idx.machines[0].isSelf && idx.machines[0].status == .up && idx.machines[1].isSelf == false)
        #expect(idx.machines[1].sessions == 2 && idx.machines[1].shadowed == 1 && idx.machines[1].skew == 0.4 && idx.machines[1].listedAt == 1_797_000_090)
        #expect(idx.machines[1].phone && idx.machines[1].caps == ["send", "files"])
        #expect(!idx.machines[2].phone && idx.machines[2].caps.isEmpty)
        #expect(idx.machines[2].status == .down && idx.machines[2].since == 1_797_000_000 && idx.machines[2].reason == "connecting")
        #expect(idx.machines[3].status == .needsUpdate && idx.machines[3].mine?.api == 2 && idx.machines[3].theirs?.commit == "def")
        #expect(idx.machines[4].status == .down, "an unknown status reads as down")
        #expect(idx.machines[4].label == "odd" && idx.machines[4].sessions == 3)
    }

    @Test func aMissingOrMisshapenBlockIsEmptyAndTheListIsUntouched() throws {
        let base: [String: Any] = ["conversations": [["id": "a", "object": "s/a.json"]]]
        #expect(try decode(base).machines.isEmpty)
        #expect(try decode(base.merging(["machines": "none"]) { $1 }).machines.isEmpty)
        #expect(try decode(base.merging(["machines": ["x": 1]]) { $1 }).machines.isEmpty)
        #expect(try decode(base.merging(["machines": "none"]) { $1 }).conversations.count == 1)
    }

    @Test func aFarEntryIsFiledApartFromALocalOneWithTheSameId() throws {
        let idx = try decode(["conversations": [
            ["id": "same", "object": "s/same.json"],
            ["id": "same", "object": "m/sigma/s/same.json", "machine": "sigma"],
            ["id": "same", "object": "m/other/s/same.json", "machine": "other"],
        ]])
        let keys = idx.conversations.map(\.cacheKey)
        #expect(keys[0] == "same", "a local entry keeps its id, so nothing cached before is lost")
        #expect(Set(keys).count == 3)
        // The cache file names differ too.
        let dir = URL(fileURLWithPath: "/tmp/x")
        #expect(Set(keys.map { BuildCache.file(dir, id: $0) }).count == 3)
    }

    @Test func theKeysOfTheIdsBeforeAClearAreFiledAsTheIdNowIs() throws {
        let idx = try decode(["conversations": [
            ["id": "new", "ids": ["old", "new"], "object": "s/new.json"],
            ["id": "new", "ids": ["old", "new"], "object": "m/sigma/s/new.json", "machine": "sigma"],
        ]])
        #expect(idx.conversations.map(\.cacheKeys) == [["new", "old"], ["sigma:new", "sigma:old"]])
    }

    @Test func aFarEntryOpensThroughTheFakeServerAndAFolder() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-far-\(UUID().uuidString)")
        try FakeReaderData.write([.init(id: "conv-1", pane: "One", exchanges: FakeReaderData.exchanges(id: "conv-1", turns: 12, seed: 5))], to: dir)
        // Make the same conversation a far one: its object under m/sigma/s/, its entry naming the machine.
        let far = dir.appendingPathComponent("m/sigma/s")
        try FileManager.default.createDirectory(at: far, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: dir.appendingPathComponent("s/conv-1.json"), to: far.appendingPathComponent("conv-1.json"))
        var index = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("index.json"))) as? [String: Any])
        var entry = try #require((index["conversations"] as? [[String: Any]])?.first)
        entry["id"] = "far-1"; entry["ids"] = ["far-1"]; entry["object"] = "m/sigma/s/conv-1.json"; entry["machine"] = "sigma"; entry.removeValue(forKey: "newest")
        index["conversations"] = [entry]
        index["machines"] = [["id": "mac", "label": "The Mac", "self": true, "status": "up"], ["id": "sigma", "label": "sigma-1", "status": "up", "sessions": 1]]
        try json(index).write(to: dir.appendingPathComponent("index.json"))

        let folderSource = FolderReaderSource(folder: dir)
        let fromFolder = try await folderSource.index()
        let e = try #require(fromFolder.entry(forSession: "far-1"))
        #expect(e.machine == "sigma" && fromFolder.machines.count == 2)
        #expect(try LiveConversation.decode(try await folderSource.object(e.object)).turns.count == 12)

        let server = try await FakeReaderServer.start(folder: dir)
        defer { server.stop() }
        let http = HTTPReaderSource(base: server.base)
        let viaHTTP = try await http.index()
        let he = try #require(viaHTTP.entry(forSession: "far-1"))
        #expect(try LiveConversation.decode(try await http.object(he.object)).turns.count == 12)
        #expect(server.seen.last?.path == FakeReaderServer.livePath + "m/sigma/s/conv-1.json" && server.seen.last?.status == 200)
        await #expect(throws: ReaderSourceError.badPath("m/sigma/n/conv-1.json")) { _ = try await http.object("m/sigma/n/conv-1.json") }
    }

    @Test @MainActor func aFarEntryWithNoMachineButAFarObjectStillOpensAsThatMachines() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-far2-\(UUID().uuidString)")
        try FakeReaderData.write([.init(id: "conv-1", pane: "One", exchanges: FakeReaderData.exchanges(id: "conv-1", turns: 6, seed: 2))], to: dir)
        let far = dir.appendingPathComponent("m/sigma/s")
        try FileManager.default.createDirectory(at: far, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: dir.appendingPathComponent("s/conv-1.json"), to: far.appendingPathComponent("conv-1.json"))
        var index = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("index.json"))) as? [String: Any])
        var entry = try #require((index["conversations"] as? [[String: Any]])?.first)
        entry["object"] = "m/sigma/s/conv-1.json"; entry.removeValue(forKey: "newest")
        index["conversations"] = [entry]
        try json(index).write(to: dir.appendingPathComponent("index.json"))
        let cache = dir.appendingPathComponent("cache")
        let model = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: cache)
        model.show(session: "conv-1")
        try await waitOnMain({ model.phase == .ready && model.whole }, sourceLocation: #_sourceLocation)
        #expect(model.phase == .ready && model.farMachine == "sigma" && model.turnCount == 6)
    }
}
