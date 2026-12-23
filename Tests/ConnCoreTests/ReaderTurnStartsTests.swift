import Testing
import Foundation
@testable import ConnCore

@Suite("Who began a run of work (the reader's glance feed)") struct ReaderTurnStartsTests {
    private let old = "2fc58244-40de-4a63-929f-d7ac852bbbdb", cur = "954fe0d3-8852-418c-b7bb-0e6555806aa4"
    private let other = "1b1c638b-ec05-4e5b-946a-a7d26f470efc"
    private let t = Date(timeIntervalSince1970: 1_800_000_000)

    private func feed(_ convs: [[String: Any]]) -> Data { try! JSONSerialization.data(withJSONObject: ["version": 1, "conversations": convs]) }

    @Test func aMessageSinceTheRunStartedMakesItAReply() {
        let s = ReaderTurnStarts.parse(feed([["id": cur, "ids": [old, cur], "wake_at": 1_799_999_990.0, "message_at": 1_800_000_001.0]]))
        #expect(s.start(of: cur, since: t) == .message)
    }

    @Test func onlyAlertsSinceTheRunStartedMakeItAnAlertTurn() {
        let s = ReaderTurnStarts.parse(feed([["id": cur, "ids": [cur], "wake_at": 1_800_000_000.5, "message_at": 1_700_000_000.0]]))
        #expect(s.start(of: cur, since: t) == .alert)
    }

    @Test func aMessageInTheSameRunAsAnAlertWins() {
        let s = ReaderTurnStarts.parse(feed([["id": cur, "ids": [cur], "wake_at": 1_800_000_000.0, "message_at": 1_800_000_004.0]]))
        #expect(s.start(of: cur, since: t) == .message)
    }

    @Test func nothingSinceTheRunStartedMeansTheFeedIsBehind() {
        let s = ReaderTurnStarts.parse(feed([["id": cur, "ids": [cur], "wake_at": 1_799_990_000.0, "message_at": 1_799_990_001.0]]))
        #expect(s.start(of: cur, since: t) == .behind)
    }

    @Test func anExchangeThatBeganJustBeforeTheRunWasSeenStillBelongsToIt() {
        // Herdr notices a session working a moment after its message is written: within the slack the exchange is this run's, outside it is an earlier one's.
        let inside = ReaderTurnStarts.parse(feed([["id": cur, "ids": [cur], "wake_at": 1_800_000_000.0 - ReaderTurnStarts.slack + 0.5]]))
        let outside = ReaderTurnStarts.parse(feed([["id": cur, "ids": [cur], "wake_at": 1_800_000_000.0 - ReaderTurnStarts.slack - 0.5]]))
        #expect(inside.start(of: cur, since: t) == .alert)
        #expect(outside.start(of: cur, since: t) == .behind)
    }

    @Test func aSessionTheFeedSaysNothingOfIsUnknown() {
        let s = ReaderTurnStarts.parse(feed([["id": cur, "ids": [cur], "wake_at": 1_800_000_000.0], ["id": other, "ids": [other]], ["id": "x", "ids": ["x"], "wake_at": NSNull(), "message_at": NSNull()]]))
        #expect(s.start(of: other, since: t) == .unknown)           // listed, but no start times: an older reader, or nothing begun
        #expect(s.start(of: "00000000-0000-4000-8000-0000000000ff", since: t) == .unknown)   // not listed
        #expect(ReaderTurnStarts().start(of: cur, since: t) == .unknown)
    }

    @Test func anOlderIdOfTheChainAndTheEightCharacterAddressFindTheConversation() {
        let s = ReaderTurnStarts.parse(feed([["id": cur, "ids": [old, cur], "wake_at": 1_800_000_001.0]]))
        #expect(s.start(of: old, since: t) == .alert)
        #expect(s.start(of: "2fc58244", since: t) == .alert)
        #expect(s.start(of: "954fe0d3", since: t) == .alert)
        #expect(s.start(of: "2fc5824", since: t) == .unknown)       // fewer than eight characters name nothing
    }

    @Test func twoConversationsAreNotMixedUp() {
        let s = ReaderTurnStarts.parse(feed([["id": cur, "ids": [old, cur], "wake_at": 1_800_000_001.0, "message_at": 1_700_000_000.0],
                                             ["id": other, "ids": [other], "message_at": 1_800_000_001.0]]))
        #expect(s.start(of: cur, since: t) == .alert)
        #expect(s.start(of: other, since: t) == .message)
    }

    @Test func whatIsNotAFeedGivesNothing() {
        #expect(ReaderTurnStarts.parse(Data("not json".utf8)).records.isEmpty)
        #expect(ReaderTurnStarts.parse(Data("[]".utf8)).records.isEmpty)
        #expect(ReaderTurnStarts.parse(Data("{\"conversations\": 3}".utf8)).records.isEmpty)
    }

    @Test func aTimeThatIsNotAPositiveNumberIsNoTime() {
        let s = ReaderTurnStarts.parse(feed([["id": cur, "ids": [cur], "wake_at": true, "message_at": "soon"], ["id": other, "ids": [other], "wake_at": -5, "message_at": 0]]))
        #expect(s.records.isEmpty)
    }
}
