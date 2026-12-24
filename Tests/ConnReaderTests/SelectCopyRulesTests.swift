import Testing
import Foundation
@testable import ConnReader

/// The decisions behind copy on select: the reader page's rules (`setup/transcript-reader/selectcopy.test.js`) that apply to a native view
/// (the browser's clipboard and DOM cases do not), driven by a clock of the test's own.
@Suite("Native reader: copy on select's rules", .serialized) @MainActor struct SelectCopyRulesTests {
    typealias Rules = SelectCopyRules

    // MARK: The decision

    @Test func emptyAndWhitespaceOnlySelectionsAreIgnored() {
        #expect(Rules.decide(text: "") == .skip(.empty))
        #expect(Rules.decide(text: " \n\t") == .skip(.empty))
        #expect(Rules.decide(text: "words", collapsed: true) == .skip(.empty))
        #expect(Rules.decide(text: "\u{00A0}\u{2028}") == .skip(.empty))
    }

    @Test func editableFieldsAndAreasOutsideTheReaderAreIgnored() {
        #expect(Rules.decide(text: "draft", editable: true) == .skip(.editable))
        #expect(Rules.decide(text: "header", eligible: false) == .skip(.outside))
    }

    @Test func theSameUnchangedSelectionIsCopiedOnce() {
        let first = Rules.decide(text: "same words", signature: "3:10")
        #expect(first == .copy(text: "same words", signature: "3:10"))
        #expect(Rules.decide(text: "same words", signature: "3:10", previous: "3:10") == .skip(.repeated))
        #expect(Rules.decide(text: "same words", signature: "40:10", previous: "3:10") == .copy(text: "same words", signature: "40:10"), "the same words somewhere else are another selection")
        #expect(Rules.decide(text: "words") == .copy(text: "words", signature: "words"), "with no signature the words stand for it")
    }

    // MARK: The wait (a clock of the test's own, in milliseconds)

    @MainActor final class Lab {
        var time = 0
        var next = 1
        var timers: [Int: (at: Int, fn: @MainActor () -> Void)] = [:]
        var ran: [String] = []
        var wait: Rules.Wait<String>!
        init(delay: Double = 0.8) {
            wait = Rules.Wait<String>(delay: delay,
                                      setTimer: { [unowned self] s, fn in let id = next; next += 1; timers[id] = (time + Int((s * 1000).rounded()), fn); return id },
                                      clearTimer: { [unowned self] id in timers[id] = nil },
                                      now: { [unowned self] in Double(time) / 1000 },
                                      run: { [unowned self] in ran.append($0) })
        }
        func advance(_ ms: Int) {
            let end = time + ms
            while let due = timers.filter({ $0.value.at <= end }).min(by: { $0.value.at < $1.value.at }) {
                time = due.value.at; timers[due.key] = nil; due.value.fn()
            }
            time = end
        }
    }

    @Test func theCopyRunsOnce800MsAfterTheSelectionAndNotBefore() {
        let lab = Lab()
        lab.wait.arm("a")
        lab.advance(799)
        #expect(lab.ran.isEmpty && lab.wait.pending)
        lab.advance(1)
        #expect(lab.ran == ["a"] && !lab.wait.pending)
        lab.advance(5000)
        #expect(lab.ran.count == 1)
    }

    @Test func aSelectionClearedInsideTheWaitDropsTheCopyAndNothingRunsLater() {
        let lab = Lab()
        lab.wait.arm("a")
        lab.advance(300)
        #expect(lab.wait.cancel())
        lab.advance(5000)
        #expect(lab.ran.isEmpty && lab.timers.isEmpty)
        #expect(!lab.wait.cancel())
    }

    @Test func aNewSelectionReplacesTheOneWaitingAndRestartsTheClock() {
        let lab = Lab()
        lab.wait.arm("first")
        lab.advance(500)
        lab.wait.arm("second")
        lab.advance(500)
        #expect(lab.ran.isEmpty)
        lab.advance(300)
        #expect(lab.ran == ["second"])
    }

    @Test func flushCopiesAtOnceAndLeavesNothingPending() {
        let lab = Lab()
        lab.wait.arm("a")
        #expect(lab.wait.flush())
        #expect(lab.ran == ["a"] && lab.timers.isEmpty)
        lab.advance(5000)
        #expect(lab.ran.count == 1)
        #expect(!lab.wait.flush())
    }

    @Test func withNoJobNothingHappens() {
        let lab = Lab()
        #expect(!lab.wait.flush() && !lab.wait.cancel() && !lab.wait.pending)
        #expect(lab.ran.isEmpty)
    }

    /// Slice Q9: the pointer on "Comment on this" holds the copy, leaving it starts the wait again (the page's `hold` and `release`).
    @Test func aHeldCopyWaitsAndAReleasedOneStartsItsWholeWaitAgain() {
        let lab = Lab()
        #expect(!lab.wait.hold() && !lab.wait.release(), "nothing is waiting")
        lab.wait.arm("a")
        lab.advance(500)
        #expect(lab.wait.hold())
        lab.advance(5000)
        #expect(lab.ran.isEmpty)
        #expect(lab.wait.release())
        lab.advance(799)
        #expect(lab.ran.isEmpty)
        lab.advance(1)
        #expect(lab.ran == ["a"])
        lab.wait.arm("b")
        lab.wait.hold()
        lab.wait.cancel()
        #expect(!lab.wait.release())
        lab.advance(5000)
        #expect(lab.ran == ["a"], "a cancelled copy is gone, held or not")
    }

    @Test func theDelayCanBeSet() {
        let quick = Lab(delay: 0.05)
        quick.wait.arm("x")
        quick.advance(49)
        #expect(quick.ran.isEmpty)
        quick.advance(1)
        #expect(quick.ran.count == 1)
    }

    @Test func remainingIsWhatIsLeftOfTheWaitAndZeroWhenIdle() {
        let lab = Lab()
        #expect(lab.wait.remaining == 0)
        lab.wait.arm("a")
        lab.advance(300)
        #expect(abs(lab.wait.remaining - 0.5) < 0.0001)
        lab.wait.flush()
        #expect(lab.wait.remaining == 0)
    }

    @Test func theRealTimerRunsTheJobOnceAndACancelledOneNeverRuns() async {
        var ran: [String] = []
        let real = Rules.Wait<String>(delay: 0.03, run: { ran.append($0) })
        real.arm("real")
        try? await Task.sleep(nanoseconds: 250_000_000)
        #expect(ran == ["real"])
        real.arm("dropped")
        real.cancel()
        try? await Task.sleep(nanoseconds: 150_000_000)
        #expect(ran == ["real"])
    }
}
