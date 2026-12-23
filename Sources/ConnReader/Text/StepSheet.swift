// What a step's sheet shows, worked out from the turn's data and what has been fetched: the page's `paintSheet` and the rules in
// `prototype/steps.js` (`outputPlan`, `outputLines`, `diffRows`, `clipRows`), ported. Pure: no view, no network. The sheet's SwiftUI view draws the
// content; the model asks for the output when the content says it is needed. Foundation only: macOS and iOS.
import Foundation

/// Where a step's output comes from, and what to say when it is not there (the page's `outputPlan`, for the laptop's own page: no sealed copy,
/// no window of days).
enum StepOutputPlan: Equatable {
    /// Nothing to show: no output was recorded.
    case none
    /// The text is never kept (a file that was read, a dotfile or a credential path); the words say so.
    case kept(String)
    /// The conversation's outputs are in hand: read this step's.
    case show
    /// Ask the reader for the conversation's outputs now.
    case fetch

    static func of(_ step: TurnStep, loaded: Bool) -> StepOutputPlan {
        if step.unkept { return .kept("Not kept: this touched a dotfile or a credential path.") }
        if step.kind == "read" {
            return .kept(step.outputLines > 0 ? "\(StepsView.plural(step.outputLines, "line")) read. The text of a file the agent read is never kept." : "The text of a file the agent read is never kept.")
        }
        if step.outputLines <= 0 { return .none }
        return loaded ? .show : .fetch
    }
}

/// The conversation's step outputs as the sheet sees them, keyed `<turn id>:<step number>`.
public enum StepOutputs: Equatable {
    case idle
    case loading
    case ready([String: String])
    case failed(String)
    /// "Try again" was pressed and the answer is not in: the last failure's words stay, and the button reads "Downloading…".
    case retrying(String)
}

public struct StepDiffRow: Equatable {
    public enum Kind { case add, del, ctx, gap }
    public let kind: Kind
    public let text: String
}

public struct StepSheetContent: Equatable {
    public struct Command: Equatable {
        public let label: String
        /// What is drawn: the command laid out, when Format is on and there was something to lay out.
        public let shown: String
        /// What Copy copies: the command as it was.
        public let original: String
        public let canFormat: Bool
        public let formatted: Bool
    }
    public struct Diff: Equatable {
        public let counts: String
        public let rows: [StepDiffRow]
        public let hidden: Int
        public let note: String?
    }
    public enum OutputPiece: Equatable {
        case code(String, failed: Bool)
        case note(String)
        case showAll(total: Int)
        case retry
        case downloading
    }

    public let position: String
    public let canPrev: Bool
    public let canNext: Bool
    public let kind: String
    public let summary: String
    public let failed: Bool
    public let meta: String
    public let command: Command?
    public let diff: Diff?
    public let output: [OutputPiece]
    /// The step's output has to be asked for (and is not asked for yet): the model starts the request.
    public let needsOutputs: Bool
}

enum StepSheetLogic {
    static let diffRowsShown = 12
    static let tailLines = 12

    /// A diff's text as rows: + added, - removed, a space kept, ~ a gap.
    static func diffRows(_ text: String) -> [StepDiffRow] {
        text.components(separatedBy: "\n").map { line in
            if line == "~" { return StepDiffRow(kind: .gap, text: "") }
            let kind: StepDiffRow.Kind = line.hasPrefix("+") ? .add : line.hasPrefix("-") ? .del : .ctx
            return StepDiffRow(kind: kind, text: String(line.dropFirst()))
        }
    }

    static func clipRows(_ rows: [StepDiffRow], limit: Int = diffRowsShown) -> (rows: [StepDiffRow], hidden: Int) {
        (Array(rows.prefix(limit)), max(0, rows.count - limit))
    }

    private static func lines(_ text: String) -> [String] {
        var t = text
        while let last = t.unicodeScalars.last, CharacterSet.whitespacesAndNewlines.contains(last) { t.unicodeScalars.removeLast() }
        return t.components(separatedBy: "\n")
    }

    /// The last `n` lines of an output: the error of a command is at the end. `total` is every line there is.
    static func tail(_ text: String, lines n: Int = tailLines) -> (text: String, total: Int, hidden: Int) {
        let all = lines(text)
        return (all.suffix(n).joined(separator: "\n"), all.count, max(0, all.count - n))
    }

    /// The first `n` lines, for an output that reads from its start (a JSON result).
    static func head(_ text: String, lines n: Int = tailLines) -> (text: String, total: Int, hidden: Int) {
        let all = lines(text)
        return (all.prefix(n).joined(separator: "\n"), all.count, max(0, all.count - n))
    }

    static func outputLines(_ step: TurnStep, _ text: String, lines n: Int) -> (text: String, total: Int, hidden: Int) {
        step.outputFromStart ? head(text, lines: n) : tail(text, lines: n)
    }

    static func key(_ uid: String, _ index: Int) -> String { "\(uid):\(index)" }

    /// The content of the sheet for step `index` of a turn. `formatted` is the Format button's state, `allDiff` and `allOutput` the two
    /// "show all" buttons, `outputs` what has been fetched of the conversation's step outputs.
    static func make(turn: Turn, index: Int, formatted: Bool, allDiff: Bool, allOutput: Bool, outputs: StepOutputs) -> StepSheetContent? {
        guard index >= 0, index < turn.steps.count else { return nil }
        let step = turn.steps[index]
        let total = turn.steps.count
        // The command or the file the step worked on.
        let input = !step.command.isEmpty ? step.command : !step.path.isEmpty ? step.path : (["read", "edited", "wrote"].contains(step.kind) ? step.summary : "")
        var command: StepSheetContent.Command? = nil
        if !input.isEmpty {
            let label = step.kind == "ran" ? "Command" : !step.path.isEmpty ? "File" : "Input"
            // Only a command that has something to lay out gets the button.
            let laidOut = step.kind == "ran" ? CommandFormat.format(input) : input
            let canFormat = laidOut != input
            command = .init(label: label, shown: canFormat && formatted ? laidOut : input, original: input, canFormat: canFormat, formatted: canFormat && formatted)
        }
        var diff: StepSheetContent.Diff? = nil
        if !step.diff.isEmpty {
            let all = diffRows(step.diff)
            let shown = allDiff ? (all, 0) : clipRows(all)
            diff = .init(counts: StepsView.counts(step), rows: shown.0, hidden: shown.1, note: step.diffTruncated ? "The copy keeps the first 1,500 characters of this change." : nil)
        }
        // Output: what a failure kept comes at once; the rest as the output plan says.
        var out: [StepSheetContent.OutputPiece] = []
        var needs = false
        var loaded = false
        var map: [String: String] = [:]
        if case .ready(let m) = outputs { loaded = true; map = m }
        let plan = StepOutputPlan.of(step, loaded: loaded)
        let fullText = map[key(turn.uid, index)]
        let hasFull = !(fullText ?? "").isEmpty
        if step.failed && !step.failTail.isEmpty && !hasFull {
            out.append(.code(step.failTail, failed: true))
            out.append(.note("The last 400 characters of the output, kept with the step."))
        }
        switch plan {
        case .none: break
        case .kept(let note): out.append(.note(note))
        case .fetch, .show:
            switch outputs {
            case .ready:
                if let text = fullText, hasFull {
                    let t = outputLines(step, text, lines: allOutput ? Int.max : tailLines)
                    out.append(.code(t.text, failed: step.failed))
                    if t.hidden > 0 { out.append(.showAll(total: t.total)) }
                    if step.outputChars > text.count + 1 {
                        out.append(.note("The copy keeps \(step.kind == "ran" || step.failed ? "the last" : "the first") \(grouped(text.count)) of \(grouped(step.outputChars)) characters."))
                    }
                } else if !(step.failed && !step.failTail.isEmpty) {
                    out.append(.note("No output was kept for this step."))
                }
            case .failed(let why):
                out.append(.note("Could not load the output: \(why)"))
                out.append(.retry)
            case .retrying(let why):
                out.append(.note("Could not load the output: \(why)"))
                out.append(.downloading)
            case .idle:
                out.append(.note("Loading the output\u{2026}")); needs = true
            case .loading:
                out.append(.note("Loading the output\u{2026}"))
            }
        }
        var meta: [String] = []
        let when = TurnTextMaker.when(step.at)
        if !when.isEmpty { meta.append(when) }
        if !step.tool.isEmpty { meta.append(step.tool) }
        return StepSheetContent(position: "Step \(index + 1) of \(total)", canPrev: index > 0, canNext: index < total - 1, kind: StepsView.label(step.kind), summary: step.summary,
                                failed: step.failed, meta: meta.joined(separator: " · "), command: command, diff: diff, output: out, needsOutputs: needs)
    }

    /// 12,345 for 12345 (the page's `toLocaleString`, in one fixed form).
    static func grouped(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US")
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }
}
