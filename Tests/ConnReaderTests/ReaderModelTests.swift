import Testing
import Foundation
#if os(macOS)
import AppKit
#endif
@testable import ConnReader

/// The reader's model on made-up conversations in a temporary folder: opening, pins, quick switches, live turns, retries.
@Suite("Native reader: the model", .serialized) @MainActor struct ReaderModelTests {
    func folder(_ convs: [FakeReaderData.Conversation]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-model-\(UUID().uuidString)")
        try FakeReaderData.write(convs, to: dir)
        return dir
    }
    func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain(done, sourceLocation: sourceLocation)
    }
    func conv(_ id: String, _ n: Int, seed: UInt64 = 3) -> FakeReaderData.Conversation { .init(id: id, pane: "pane \(id)", exchanges: FakeReaderData.exchanges(id: id, turns: n, seed: seed)) }

    @Test func liveTurnsAreAppendedReplacedAndRemovedInPlace() async throws {
        var ex = FakeReaderData.exchanges(id: "live", turns: 30, seed: 4)
        let dir = try folder([.init(id: "live", pane: "Live", exchanges: ex)])
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.show(session: "live")
        try await until { m.phase == .ready && m.whole }
        #expect(m.turnCount == 30 && m.title == "Live")
        let decode = { try LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": "live", "exchanges": ex])) }
        // A new turn at the end.
        ex += FakeReaderData.exchanges(id: "live", turns: 1, seed: 9, from: 30)
        await m.apply(try decode())
        #expect(m.controller.turnCount == 31 && m.controller.uids.last == FakeReaderData.uid("live", 30))
        // The last reply grew: only it is built again, in place.
        ex[30]["reply"] = "A reply that grew with grownword in it."
        await m.apply(try decode())
        #expect(m.controller.turnCount == 31 && m.controller.storage.string.contains("grownword"))
        // An older turn changed, and a turn went away: the text follows.
        ex[5]["reply"] = "changedword"
        ex.remove(at: 20)
        await m.apply(try decode())
        #expect(m.controller.turnCount == 30 && m.controller.storage.string.contains("changedword") && !m.controller.uids.contains(FakeReaderData.uid("live", 20)))
        // The same copy twice changes nothing.
        let before = m.controller.storage.length
        await m.apply(try decode())
        #expect(m.controller.storage.length == before)
    }

    #if os(macOS)
    /// ROADMAP N213: a Watch column's view is one view that moves to a new host when the columns are rebuilt, and the new host can take it before the old one
    /// goes. The reader follows while that view is in a window, in whatever order the hosts come and go, and not once the column is closed.
    @Test func theReaderFollowsWhileItsViewIsInAWindowWhicheverHostHoldsIt() async throws {
        let ex = FakeReaderData.exchanges(id: "live", turns: 12, seed: 4)
        let dir = try folder([.init(id: "live", pane: "Live", exchanges: ex)])
        func write(newTurns: Int) throws {
            try FakeReaderData.write([.init(id: "live", pane: "Live", exchanges: ex + FakeReaderData.exchanges(id: "live", turns: newTurns, seed: 9, from: 12))], to: dir)
        }
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.pollInterval = 0.05
        m.show(session: "live")
        try await until { m.phase == .ready && m.whole }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        defer { withExtendedLifetime(window) {} }
        let content = try #require(window.contentView)
        let oldHost = NSView(), newHost = NSView()
        content.addSubview(oldHost)
        oldHost.addSubview(m.controller.container)
        // The rebuild: the new host takes the view, and only then does the old host go.
        content.addSubview(newHost)
        newHost.addSubview(m.controller.container)
        oldHost.removeFromSuperview()
        try write(newTurns: 1)
        try await until { m.turnCount == 13 }
        // Off screen: the files are not looked at, so the next turn waits until the view is back.
        newHost.removeFromSuperview()
        try write(newTurns: 2)
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(m.turnCount == 13)
        content.addSubview(newHost)
        try await until { m.turnCount == 14 }
        // A closed column's reader: its view may still move, and nothing of it starts again.
        m.release()
        newHost.removeFromSuperview()
        try write(newTurns: 3)
        content.addSubview(newHost)
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(m.controller.turnCount == 0)
    }
    #endif

    @Test func aPinToATurnThatIsNotThereSaysSoAfterTheNewestTurnsFirst() async throws {
        let dir = try folder([conv("long", 400)])
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.show(session: "long", message: "no-such-turn")
        try await until { m.phase == .ready && m.whole }
        #expect(m.pinMissed)
        m.show(session: "long", message: FakeReaderData.uid("long", 3))
        #expect(!m.pinMissed)
    }

    @Test func aQuickSwitchBackShowsTheConversationAskedFor() async throws {
        let dir = try folder([conv("aaaa", 300), conv("bbbb", 300, seed: 5)])
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.show(session: "aaaa")
        try await until { m.entry != nil }
        m.show(session: "bbbb")
        m.show(session: "aaaa")
        try await until { m.phase == .ready && m.whole && m.entry?.id == "aaaa" }
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(m.session == "aaaa" && m.entry?.id == "aaaa" && m.title == "pane aaaa")
        #expect(m.controller.uids.first == FakeReaderData.uid("aaaa", 0))
    }

    @Test func aConversationTheReaderDoesNotListYetIsLookedForAgain() async throws {
        let dir = try folder([conv("first", 5)])
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.show(session: "later")
        try await until { m.phase == .missing }
        #expect(m.phase == .missing)
        try FakeReaderData.write([conv("first", 5), conv("later", 7)], to: dir)
        await m.pollOnce()
        try await until { m.phase == .ready && m.whole }
        #expect(m.turnCount == 7 && m.title == "pane later")
    }
}
