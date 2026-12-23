import Testing
import Foundation
@testable import ConnReader

/// The page's tool-step rules (`setup/transcript-reader/steps.test.js`), case for case, on the Swift port.
@Suite("Native reader: tool steps and messages") struct StepsViewTests {
    func step(_ kind: String = "ran", path: String = "", failed: Bool = false, o: Int = 0) -> TurnStep { TurnStep(kind: kind, summary: "List the repo", path: path, failed: failed, notesBefore: o) }
    func shape(_ blocks: [StepsView.Block]) -> [String] { blocks.map { $0.kind == .note ? $0.text : "\($0.steps.count)" } }

    @Test func theSummaryCountsTheStepsTheFilesEditedOnceEachAndTheFailures() {
        let steps = [step(), step("read", path: "/r/a.md"), step("edited", path: "/r/a.py"), step("edited", path: "/r/a.py"), step("wrote", path: "/r/b.py"), step(failed: true)]
        let s = StepsView.summary(steps)
        #expect(s.text == "6 steps · edited 2 files · 1 failed")
        #expect(s.parts == ["6 steps", "edited 2 files"] && s.failedText == "1 failed")
        #expect(StepsView.summary([step()]).text == "1 step")
        #expect(StepsView.summary([step("edited", path: "/r/a")]).text == "1 step · edited 1 file")
        #expect(StepsView.summary([]).text == "0 steps", "a turn from an older copy has no steps to count")
        // A step with no path is named by its summary.
        #expect(StepsView.summary([TurnStep(kind: "edited", summary: "x"), TurnStep(kind: "edited", summary: "x"), TurnStep(kind: "wrote", summary: "y")]).edited == 2)
    }

    @Test func stepsGroupByRunsOfConsecutiveCallsWithTheMessagesBetween() {
        let steps = [step(o: 1), step(o: 1), step(o: 2), step(o: 2), step(o: 2), step(o: 3)]
        #expect(StepsView.plan(steps: steps, notes: ["first note", "second note", "third note"]) == [
            .note("first note", at: 0), .run([0, 1]), .note("second note", at: 1), .run([2, 3, 4]), .note("third note", at: 2), .run([5]),
        ])
        // Two notes in a row come before the same run; a step with no count (an older object) sits in the first run.
        #expect(StepsView.plan(steps: [step(o: 2), step(o: 0)], notes: ["a", "b"]) == [.note("a", at: 0), .note("b", at: 1), .run([0, 1])])
        // A note left over after the last step still comes out, at the end.
        #expect(StepsView.plan(steps: [step(o: 0)], notes: ["late"]).map(\.kind) == [.run, .note])
        #expect(StepsView.plan(steps: [], notes: []).isEmpty)
        // A count past the number of notes is held to the notes there are.
        #expect(StepsView.plan(steps: [step(o: 9)], notes: ["only"]) == [.note("only", at: 0), .run([0])])
    }

    // A made-up turn shaped like a long running one: no reply, six messages between 22 calls, in runs of 7, 3, 6, 3, 2 and 1.
    let messages = ["Starting on the import.", "Status: the loader reads every column.", "Status: counting the unmatched titles.", "Status: the summary is done.", "The checks are running.", "The alert came early."]
    var reported: [TurnStep] { [7, 3, 6, 3, 2, 1].enumerated().flatMap { n, count in (0..<count).map { _ in step(o: n + 1) } } }

    @Test func aTurnWithNoReplyDrawsEveryMessageWithEachRunBetween() {
        let f = StepsView.flow(steps: reported, notes: messages)
        #expect(shape(f.blocks) == [messages[0], "7", messages[1], "3", messages[2], "6", messages[3], "3", messages[4], "2", messages[5], "1"])
        #expect(f.earlierMessages == 0 && f.earlier.isEmpty, "six messages are under the cap of eight")
        #expect(StepsView.summary(reported).text == "22 steps")
        #expect(f.blocks.filter { $0.kind == .run }.flatMap(\.steps) == Array(0..<22), "every step is in exactly one run, in order")
    }

    @Test func aTurnWithNoMessageIsOneRunAndOneWithNoStepIsItsMessagesAlone() {
        #expect(shape(StepsView.flow(steps: [step(), step()], notes: []).blocks) == ["2"])
        #expect(shape(StepsView.flow(steps: [], notes: ["only a message"]).blocks) == ["only a message"])
        #expect(StepsView.flow(steps: [], notes: []).blocks.isEmpty)
    }

    @Test func onlyTheNewestEightMessagesAreDrawnAndTheEarlierOnesSitBehindOneCount() {
        func many(_ n: Int) -> (steps: [TurnStep], notes: [String]) { ((0..<n).map { step(o: $0 + 1) }, (0..<n).map { "message \($0 + 1)" }) }
        let nine = StepsView.flow(steps: many(9).steps, notes: many(9).notes)
        #expect(nine.earlierMessages == 1)
        #expect(shape(nine.earlier) == ["message 1", "1"], "the first message and the run after it")
        #expect(nine.blocks[0].text == "message 2" && nine.blocks.filter { $0.kind == .note }.count == 8)
        let eight = StepsView.flow(steps: many(8).steps, notes: many(8).notes)
        #expect(eight.earlierMessages == 0 && eight.blocks.filter { $0.kind == .note }.count == 8)
        // Nothing is lost: the earlier part and the drawn part together are the whole plan, in order.
        let ninety = StepsView.flow(steps: many(94).steps, notes: many(94).notes)
        #expect(ninety.earlierMessages == 86)
        #expect(ninety.earlier + ninety.blocks == StepsView.plan(steps: many(94).steps, notes: many(94).notes))
        // A run that comes before the first message is part of the earlier ones once the cap cuts anything.
        let lead = StepsView.flow(steps: [step(o: 0)] + (0..<9).map { step(o: $0 + 1) }, notes: (0..<9).map { "message \($0 + 1)" })
        #expect(lead.earlier.first?.kind == .run && lead.earlierMessages == 1)
        #expect(StepsView.flow(steps: [step(o: 0), step(o: 1)], notes: ["one"]).blocks[0].kind == .run, "with nothing cut, a run before the first message is drawn")
    }

    @Test func aRunShowsItsFirstTenStepsAndThenNMoreOrAllOfThem() {
        let run = StepsView.Block.run(Array(0..<66))
        let first = StepsView.runRows(run)
        #expect(first.steps == Array(0..<10) && first.hidden == 56)
        let all = StepsView.runRows(run, all: true)
        #expect(all.steps.count == 66 && all.hidden == 0)
        #expect(StepsView.runRows(.run([0, 1])).hidden == 0)
    }

    @Test func kindsAndCountsAreWorded() {
        #expect(StepsView.label("ran") == "Ran" && StepsView.label("wrote") == "Wrote" && StepsView.label("nothing-known") == "Tool")
        #expect(StepsView.counts(TurnStep(kind: "edited", added: 3, removed: 1)) == "+3 \u{2212}1")
        #expect(StepsView.counts(TurnStep(kind: "ran")) == "")
    }
}
