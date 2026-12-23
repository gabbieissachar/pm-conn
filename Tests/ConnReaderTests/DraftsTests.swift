import Testing
import Foundation
@testable import ConnReader

@Suite("Message bar: drafts") struct DraftsTests {
    final class Clock { var now: Double = 1_800_000_000 }

    func store(_ storage: DraftStorage = MemoryDraftStorage(), _ clock: Clock = Clock()) -> DraftStore { DraftStore(storage: storage, now: { clock.now }) }

    @Test func aDraftIsKeptPerConversationWithItsPointer() {
        let s = store()
        s.put("a", Draft(text: "words", sid: "a", target: DraftTarget(title: "Reply to A", pointer: "Re your reply: ", passage: "p")))
        s.put("b", Draft(text: "other", sid: "b"))
        #expect(s.draft("a")?.text == "words" && s.draft("a")?.target?.title == "Reply to A" && s.draft("b")?.text == "other")
        s.drop("a")
        #expect(s.draft("a") == nil && s.draft("b") != nil)
        s.put("b", Draft(text: "", sid: "b"))
        #expect(s.draft("b") == nil, "an empty draft with no pointer is no draft")
    }

    @Test func aDraftNotWrittenForSevenDaysIsDropped() {
        let clock = Clock(), s = store(MemoryDraftStorage(), clock)
        s.put("a", Draft(text: "words", sid: "a"))
        clock.now += 6.9 * 86_400
        #expect(s.draft("a") != nil)
        clock.now += 0.2 * 86_400
        #expect(s.draft("a") == nil)
    }

    @Test func atMostFiftyEntriesAreKeptAndTheOldestGoFirst() {
        let clock = Clock(), storage = MemoryDraftStorage(), s = store(storage, clock)
        for i in 0..<53 { clock.now += 1; s.put("c\(i)", Draft(text: "t\(i)", sid: "c\(i)")) }
        #expect(storage.keys().count == 50)
        #expect(s.draft("c0") == nil && s.draft("c2") == nil && s.draft("c3")?.text == "t3" && s.draft("c52")?.text == "t52")
    }

    @Test func wordsOverTwentyThousandCharactersStayInMemoryOnly() {
        let storage = MemoryDraftStorage(), s = store(storage)
        s.put("a", Draft(text: String(repeating: "x", count: 20_000), sid: "a"))
        #expect(storage.keys().count == 1)
        s.put("b", Draft(text: String(repeating: "x", count: 20_001), sid: "b"))
        #expect(storage.keys().count == 1 && s.draft("b")?.text.count == 20_001, "held in the app, not stored")
    }

    @Test func aStorageThatRefusesKeepsTheDraftInMemory() {
        let storage = MemoryDraftStorage(); storage.refuses = true
        let s = store(storage)
        s.put("a", Draft(text: "words", sid: "a"))
        #expect(storage.keys().isEmpty && s.draft("a")?.text == "words")
    }

    @Test func anUnreadableEntryIsDroppedByPrune() {
        let storage = MemoryDraftStorage(), s = store(storage)
        storage.items[DraftStore.prefix + "bad"] = Data("not json".utf8)
        s.put("a", Draft(text: "w", sid: "a"))
        s.prune()
        #expect(storage.keys() == [DraftStore.prefix + "a"])
    }
}
