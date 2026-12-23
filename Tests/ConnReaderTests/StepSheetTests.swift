import Testing
import Foundation
@testable import ConnReader

/// What a step's sheet shows: the page's rules (`steps.test.js`: diff rows, output lines, the output plan) and its `paintSheet`, on invented steps.
@Suite("Native reader: a step's sheet") struct StepSheetTests {
    func turn(_ steps: [TurnStep], uid: String = "u1") -> Turn { Turn(uid: uid, reply: "r", steps: steps) }
    func lines(_ n: Int) -> String { (1...n).map { "line \($0)" }.joined(separator: "\n") }

    @Test func aDiffReadsAsRowsAddedRemovedKeptAndAGap() {
        let rows = StepSheetLogic.diffRows("~\n line 3\n-old\n+new\n+newer\n~")
        #expect(rows.map(\.kind) == [.gap, .ctx, .del, .add, .add, .gap])
        #expect(rows.map(\.text) == ["", "line 3", "old", "new", "newer", ""])
        let long = StepSheetLogic.clipRows((0..<30).map { _ in StepDiffRow(kind: .add, text: "x") })
        #expect(long.rows.count == 12 && long.hidden == 18)
        #expect(StepSheetLogic.clipRows(rows).hidden == 0)
    }

    @Test func anOutputShowsItsLastLinesAndSaysHowManyThereAre() {
        let t = StepSheetLogic.tail(lines(40) + "\n\n")
        #expect(t.total == 40 && t.hidden == 28)
        #expect(t.text.components(separatedBy: "\n").first == "line 29" && t.text.components(separatedBy: "\n").last == "line 40")
        #expect(StepSheetLogic.tail("one\ntwo") == (text: "one\ntwo", total: 2, hidden: 0))
        #expect(StepSheetLogic.tail("") == (text: "", total: 1, hidden: 0))
        // A JSON result reads from its start.
        let json = TurnStep(kind: "ran", outputFromStart: true)
        #expect(StepSheetLogic.outputLines(json, lines(40), lines: 12).text.components(separatedBy: "\n").first == "line 1")
        #expect(StepSheetLogic.outputLines(TurnStep(kind: "ran"), lines(40), lines: 12).text.components(separatedBy: "\n").first == "line 29")
    }

    @Test func whereAStepsOutputComesFrom() {
        #expect(StepOutputPlan.of(TurnStep(kind: "ran", outputLines: 5), loaded: false) == .fetch)
        #expect(StepOutputPlan.of(TurnStep(kind: "ran", outputLines: 5), loaded: true) == .show)
        #expect(StepOutputPlan.of(TurnStep(kind: "ran"), loaded: false) == .none, "a step with no output recorded has nothing to fetch")
        #expect(StepOutputPlan.of(TurnStep(kind: "read", outputLines: 120), loaded: false) == .kept("120 lines read. The text of a file the agent read is never kept."))
        #expect(StepOutputPlan.of(TurnStep(kind: "read"), loaded: false) == .kept("The text of a file the agent read is never kept."))
        #expect(StepOutputPlan.of(TurnStep(kind: "ran", outputLines: 3, unkept: true), loaded: true) == .kept("Not kept: this touched a dotfile or a credential path."))
    }

    @Test func theSheetShowsTheCommandWithFormatAndCopyKeepingTheOriginal() throws {
        let cmd = "cd /r && make build | tee log; echo done"
        let t = turn([TurnStep(kind: "ran", summary: "Build it", command: cmd, tool: "Bash")])
        let off = try #require(StepSheetLogic.make(turn: t, index: 0, formatted: false, allDiff: false, allOutput: false, outputs: .idle))
        #expect(off.position == "Step 1 of 1" && !off.canPrev && !off.canNext && off.kind == "Ran" && off.summary == "Build it" && off.meta == "Bash")
        #expect(off.command?.label == "Command" && off.command?.shown == cmd && off.command?.canFormat == true && off.command?.formatted == false)
        let on = try #require(StepSheetLogic.make(turn: t, index: 0, formatted: true, allDiff: false, allOutput: false, outputs: .idle))
        #expect(on.command?.shown == "cd /r &&\n  make build |\n  tee log\necho done" && on.command?.original == cmd && on.command?.formatted == true)
        // A command with nothing to lay out gets no Format button.
        let plain = try #require(StepSheetLogic.make(turn: turn([TurnStep(kind: "ran", command: "ls -la")]), index: 0, formatted: true, allDiff: false, allOutput: false, outputs: .idle))
        #expect(plain.command?.canFormat == false && plain.command?.shown == "ls -la")
        // A file step names its file; a step with nothing to show has no command block.
        let edit = try #require(StepSheetLogic.make(turn: turn([TurnStep(kind: "edited", summary: "a.swift", path: "/r/a.swift")]), index: 0, formatted: false, allDiff: false, allOutput: false, outputs: .idle))
        #expect(edit.command?.label == "File" && edit.command?.shown == "/r/a.swift")
        let none = try #require(StepSheetLogic.make(turn: turn([TurnStep(kind: "searched")]), index: 0, formatted: false, allDiff: false, allOutput: false, outputs: .idle))
        #expect(none.command == nil && none.diff == nil && none.output.isEmpty)
        #expect(StepSheetLogic.make(turn: t, index: 3, formatted: false, allDiff: false, allOutput: false, outputs: .idle) == nil)
    }

    @Test func aChangeShowsTwelveRowsThenAllOfThemWithItsCounts() throws {
        let diff = (0..<30).map { "+row \($0)" }.joined(separator: "\n")
        let t = turn([TurnStep(kind: "edited", summary: "x", path: "/r/x", added: 30, removed: 0, diff: diff, diffTruncated: true)])
        let c = try #require(StepSheetLogic.make(turn: t, index: 0, formatted: false, allDiff: false, allOutput: false, outputs: .idle))
        #expect(c.diff?.rows.count == 12 && c.diff?.hidden == 18 && c.diff?.counts == "+30 \u{2212}0" && c.diff?.note == "The copy keeps the first 1,500 characters of this change.")
        let all = try #require(StepSheetLogic.make(turn: t, index: 0, formatted: false, allDiff: true, allOutput: false, outputs: .idle))
        #expect(all.diff?.rows.count == 30 && all.diff?.hidden == 0)
    }

    @Test func theOutputIsLoadedThenShownAsItsLastLinesWithShowAll() throws {
        let t = turn([TurnStep(kind: "ran", summary: "Run", command: "make", outputChars: 5000, outputLines: 40)])
        let idle = try #require(StepSheetLogic.make(turn: t, index: 0, formatted: false, allDiff: false, allOutput: false, outputs: .idle))
        #expect(idle.output == [.note("Loading the output\u{2026}")] && idle.needsOutputs)
        let loading = try #require(StepSheetLogic.make(turn: t, index: 0, formatted: false, allDiff: false, allOutput: false, outputs: .loading))
        #expect(loading.output == [.note("Loading the output\u{2026}")] && !loading.needsOutputs)
        let ready = try #require(StepSheetLogic.make(turn: t, index: 0, formatted: false, allDiff: false, allOutput: false, outputs: .ready(["u1:0": lines(40)])))
        guard case .code(let text, let failed)? = ready.output.first else { Issue.record("no code"); return }
        #expect(!failed && text.hasPrefix("line 29") && text.hasSuffix("line 40") && ready.output.contains(.showAll(total: 40)))
        #expect(ready.output.contains(.note("The copy keeps the last \(StepSheetLogic.grouped(lines(40).count)) of 5,000 characters.")))
        let all = try #require(StepSheetLogic.make(turn: t, index: 0, formatted: false, allDiff: false, allOutput: true, outputs: .ready(["u1:0": lines(40)])))
        guard case .code(let allText, _)? = all.output.first else { Issue.record("no code"); return }
        #expect(allText.hasPrefix("line 1\n") && !all.output.contains(.showAll(total: 40)))
        // The output of another step, or none kept, is said so.
        let missing = try #require(StepSheetLogic.make(turn: t, index: 0, formatted: false, allDiff: false, allOutput: false, outputs: .ready(["u1:1": "x"])))
        #expect(missing.output == [.note("No output was kept for this step.")])
        // A failed ask is said and can be tried again.
        let failedLoad = try #require(StepSheetLogic.make(turn: t, index: 0, formatted: false, allDiff: false, allOutput: false, outputs: .failed("the reader refused it")))
        #expect(failedLoad.output == [.note("Could not load the output: the reader refused it"), .retry])
        // While it is asked again the words stay and the button says so, and nothing more is asked for.
        let again = try #require(StepSheetLogic.make(turn: t, index: 0, formatted: false, allDiff: false, allOutput: false, outputs: .retrying("the reader refused it")))
        #expect(again.output == [.note("Could not load the output: the reader refused it"), .downloading] && !again.needsOutputs)
    }

    @Test func aFailedStepShowsWhatItKeptAtOnceAndTheFullOutputReplacesIt() throws {
        let t = turn([TurnStep(kind: "ran", summary: "Test", failed: true, command: "make test", failTail: "boom at the end", outputChars: 5000, outputLines: 80)])
        let early = try #require(StepSheetLogic.make(turn: t, index: 0, formatted: false, allDiff: false, allOutput: false, outputs: .loading))
        #expect(early.failed && early.output == [.code("boom at the end", failed: true), .note("The last 400 characters of the output, kept with the step."), .note("Loading the output\u{2026}")])
        let full = try #require(StepSheetLogic.make(turn: t, index: 0, formatted: false, allDiff: false, allOutput: false, outputs: .ready(["u1:0": "the whole\nfailure\nboom at the end"])))
        guard case .code(let text, let failed)? = full.output.first else { Issue.record("no code"); return }
        #expect(failed && text.hasPrefix("the whole") && !full.output.contains(.note("The last 400 characters of the output, kept with the step.")))
        // With nothing fetched for it and a kept tail, the tail stands and no "none kept" is added.
        let none = try #require(StepSheetLogic.make(turn: t, index: 0, formatted: false, allDiff: false, allOutput: false, outputs: .ready([:])))
        #expect(none.output == [.code("boom at the end", failed: true), .note("The last 400 characters of the output, kept with the step.")])
    }

    @Test func prevAndNextWalkTheTurnsSteps() throws {
        let t = turn((0..<5).map { TurnStep(kind: "ran", summary: "s\($0)") })
        let mid = try #require(StepSheetLogic.make(turn: t, index: 2, formatted: false, allDiff: false, allOutput: false, outputs: .idle))
        #expect(mid.position == "Step 3 of 5" && mid.canPrev && mid.canNext)
        #expect(try #require(StepSheetLogic.make(turn: t, index: 4, formatted: false, allDiff: false, allOutput: false, outputs: .idle)).canNext == false)
    }

    @Test func theStepFieldsOfARealObjectAreDecoded() throws {
        let c = try LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": "x", "exchanges": [["uid": "a", "steps": [[
            "k": "ran", "s": "Run", "c": "make && make test", "d": "+a\n-b", "x": true, "t": "tail", "z": 1234, "l": 7, "h": 1, "of": "json", "at": 1_796_000_000.5, "n": "Bash", "f": true]]]]]))
        let s = c.turns[0].steps[0]
        #expect(s.command == "make && make test" && s.diff == "+a\n-b" && s.diffTruncated && s.failTail == "tail" && s.outputChars == 1234 && s.outputLines == 7)
        #expect(s.unkept && s.outputFromStart && s.at == 1_796_000_000.5 && s.tool == "Bash" && s.failed)
        // None of them changes what the turn's text is built from: the hash is the same.
        let bare = try LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": "x", "exchanges": [["uid": "a", "steps": [["k": "ran", "s": "Run", "f": true]]]]]))
        #expect(c.turns[0].hash == bare.turns[0].hash)
    }
}
