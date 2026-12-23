import Testing
import Foundation
@testable import ConnReader

/// The answer sheet's send-once rules: the cases of the page's `sendonce.test.js`, in the order it has them (the hosted copy's queued line is not ported).
@Suite("Answer sheet: sending once") struct SendOnceTests {
    static let key = "tr-q:abcd1234:1700000000"
    static let line = "A1=accept;A2=inline"

    /// The click handler the sheet runs, with the request stubbed: begin first, then the send, then done or failed.
    struct Sheet {
        var once = SendOnce()
        var requests: [String] = []
        var fail = false
        mutating func click(_ key: String = SendOnceTests.key, _ text: String = SendOnceTests.line) {
            guard once.begin(key, text) else { return }
            requests.append(text)
            if fail { once.failed() } else { once.done(key, text, word: "Sent", at: "10:42") }
        }
    }

    @Test func aSecondClickAfterASendThatWentThroughSendsNothingAndSendStaysOffForThoseAnswers() {
        var s = Sheet()
        s.click(); s.click()
        #expect(s.requests == [Self.line] && !s.once.busy)
        #expect(s.once.sentFor(Self.key, Self.line) == SendOnce.Record(text: Self.line, word: "Sent", at: "10:42"))
    }

    @Test func editedAnswersTurnSendBackOnAndAnotherSheetIsUnaffected() {
        var s = Sheet()
        s.click()
        #expect(s.once.sentFor(Self.key, "A1=reject;A2=inline") == nil)
        #expect(s.once.sentFor("tr-q:other:1", Self.line) == nil)
        s.click(Self.key, "A1=reject;A2=inline")
        #expect(s.requests == [Self.line, "A1=reject;A2=inline"])
        // Going back to the first text is a different send from the last one, so it goes.
        s.click(Self.key, Self.line)
        #expect(s.requests.count == 3)
    }

    @Test func aFailedSendTurnsSendBackOnSoTheSameAnswersCanBeTriedAgain() {
        var s = Sheet(fail: true)
        s.click()
        #expect(!s.once.busy && s.once.sentFor(Self.key, Self.line) == nil)
        s.click()
        #expect(s.requests == [Self.line, Self.line])
    }

    @Test func aDoubleTapBeforeTheFirstAnswerSendsOnce() {
        var once = SendOnce()
        let first = once.begin(Self.key, Self.line), second = once.begin(Self.key, Self.line)
        #expect(first && !second, "the second tap comes before the first send is answered")
        once.done(Self.key, Self.line, word: "Sent", at: "10:42")
        #expect(once.sentFor(Self.key, Self.line)?.word == "Sent")
    }

    @Test func whileOneSendIsInFlightNoOtherSheetSendsEither() {
        var s = Sheet()
        let began = s.once.begin(Self.key, Self.line)
        #expect(began && s.once.busy)
        s.click("tr-q:other:1", "B1=yes")
        #expect(s.requests.isEmpty)
    }
}
