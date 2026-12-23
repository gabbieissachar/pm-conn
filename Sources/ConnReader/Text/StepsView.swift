// The rules for a turn's tool steps and the messages the agent wrote between them, ported from the reader page's `prototype/steps.js`
// (`summary`, `plan`, `flow`, `runRows`) so the native reader and the web page group and count them the same way. Pure: no text, no view.
// The text maker draws what these answer. Foundation only: macOS and iOS.
import Foundation

enum StepsView {
    /// The words a step's kind is shown as.
    static let kinds = ["ran": "Ran", "read": "Read", "edited": "Edited", "wrote": "Wrote", "searched": "Searched", "asked": "Asked", "agent": "Agent", "skill": "Skill", "other": "Tool"]
    static func label(_ kind: String) -> String { kinds[kind] ?? "Tool" }

    /// A run of calls shows this many steps, then "N more".
    static let firstRows = 10
    /// A turn shows its newest this many messages, the rest behind "N earlier messages".
    static let messagesShown = 8

    static func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

    /// "7 steps · edited 2 files · 1 failed": what the row says before it is opened. `failed` is its own part, so the text maker can colour it.
    struct Summary: Equatable {
        var total = 0
        var failed = 0
        var edited = 0
        var parts: [String] = []
        var failedText: String { failed > 0 ? "\(failed) failed" : "" }
        var text: String { (parts + (failed > 0 ? [failedText] : [])).joined(separator: " · ") }
    }

    static func summary(_ steps: [TurnStep]) -> Summary {
        let failed = steps.filter(\.failed).count
        // A file edited or written twice counts once.
        let edited = Set(steps.filter { $0.kind == "edited" || $0.kind == "wrote" }.map { $0.path.isEmpty ? $0.summary : $0.path }).count
        var parts = [plural(steps.count, "step")]
        if edited > 0 { parts.append("edited \(plural(edited, "file"))") }
        return Summary(total: steps.count, failed: failed, edited: edited, parts: parts)
    }

    /// One piece of a turn's flow: a message the agent wrote (`at` is its number among the turn's notes), or a run of consecutive calls
    /// (the indexes of its steps).
    struct Block: Equatable {
        enum Kind { case note, run }
        var kind: Kind
        var text = ""
        var at = 0
        var steps: [Int] = []
        static func note(_ text: String, at: Int) -> Block { Block(kind: .note, text: text, at: at) }
        static func run(_ steps: [Int]) -> Block { Block(kind: .run, steps: steps) }
    }

    /// The turn's steps in runs of consecutive calls, with the messages the agent wrote between the runs, in reading order. A step's
    /// `notesBefore` says how many messages came before it; a message after the last step (an older object with no counts) still comes out,
    /// at the end.
    static func plan(steps: [TurnStep], notes: [String]) -> [Block] {
        var blocks: [Block] = []
        var seen = 0
        var group: Int? = nil
        for (i, step) in steps.enumerated() {
            let upTo = min(max(step.notesBefore, seen), notes.count)
            if upTo > seen {
                group = nil
                while seen < upTo { blocks.append(.note(notes[seen], at: seen)); seen += 1 }
            }
            if let g = group { blocks[g].steps.append(i) } else { blocks.append(.run([i])); group = blocks.count - 1 }
        }
        while seen < notes.count { blocks.append(.note(notes[seen], at: seen)); seen += 1 }
        return blocks
    }

    /// What a turn draws under its reply, in reading order. Only the newest `limit` messages are drawn; everything before the oldest of
    /// them (those messages and the runs between them) is `earlier`, behind one "N earlier messages" line.
    struct Flow: Equatable {
        var earlier: [Block]
        var earlierMessages: Int
        var blocks: [Block]
    }

    static func flow(steps: [TurnStep], notes: [String], limit: Int = messagesShown) -> Flow {
        let blocks = plan(steps: steps, notes: notes)
        let messages = blocks.filter { $0.kind == .note }.count
        if messages <= limit { return Flow(earlier: [], earlierMessages: 0, blocks: blocks) }
        let skip = messages - limit
        var seen = 0, cut = 0
        while cut < blocks.count {
            if blocks[cut].kind == .note {
                if seen == skip { break }
                seen += 1
            }
            cut += 1
        }
        return Flow(earlier: Array(blocks[..<cut]), earlierMessages: skip, blocks: Array(blocks[cut...]))
    }

    /// The steps of one run a row shows: the first `firstRows`, or all of them; `hidden` counts the rest.
    static func runRows(_ run: Block, all: Bool = false) -> (steps: [Int], hidden: Int) {
        let shown = all ? run.steps : Array(run.steps.prefix(firstRows))
        return (shown, run.steps.count - shown.count)
    }

    /// The lines added and removed, "+3 −1", or empty when the step changed no lines.
    static func counts(_ step: TurnStep) -> String { step.added > 0 || step.removed > 0 ? "+\(step.added) \u{2212}\(step.removed)" : "" }
}
