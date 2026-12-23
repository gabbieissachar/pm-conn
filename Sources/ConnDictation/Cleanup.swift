// Cleanup passes (Y5): a model reads the dictated words and proposes a corrected version. Two passes exist, Apple's on-device model and Claude Haiku, each off by
// default and each shown as a diff with one-step undo before anything is accepted. The scout measured the on-device pass: it fixes spoken symbols and misheard
// names, but it made 5 of 96 messages worse, cut a few down to telegraphic text and once ran away, so the rules below judge every answer before it is shown.
// Only the dictated words go to a pass, never the rest of the box.
import Foundation

public enum CleanupPassID: String, Sendable, Equatable {
    case apple, haiku
}

public enum CleanupAvailability: Equatable, Sendable {
    case available
    /// Why not, in a plain sentence the menu can show.
    case unavailable(String)

    public var isAvailable: Bool { self == .available }
    public var reason: String? { if case let .unavailable(r) = self { return r } else { return nil } }
}

public enum CleanupFailure: Error, Equatable, Sendable {
    case unavailable(String)
    /// A plain reason. It never holds the dictated text, the answer or a key.
    case failed(String)
}

public protocol CleanupPass: Sendable {
    var id: CleanupPassID { get }
    /// What the card says made the suggestion.
    var title: String { get }
    /// Cheap and prompt-free: it may look at the environment and at whether a Keychain item exists, never at its secret.
    func availability() async -> CleanupAvailability
    func clean(_ text: String, names: [String]) async throws -> String
}

public enum CleanupRules {
    /// The most words an answer may have, as a multiple of the input's words (and the token cap the model is given).
    public static let tokenFactor = 4
    public static let tokenSlack = 24

    /// About four tokens a word of the input, plus a little: enough for symbols and names, too little for a runaway.
    public static func tokenCap(for raw: String) -> Int { TextDiff.words(raw).count * tokenFactor + tokenSlack }

    /// What every pass is told. The glossary is the names list; the examples show the two jobs (a misheard name, spoken symbols).
    public static func instructions(names: [String]) -> String {
        let glossary = names.prefix(DictationNames.limit).joined(separator: ", ")
        return """
        You correct speech-to-text output before it is sent as a chat message to a software agent.
        Fix only words the recognizer misheard. Use the exact spelling from the glossary for any name, file, command or product that sounds like a glossary entry.
        Turn spoken symbols inside file names, paths and commands into symbols (dot -> ., slash -> /, dash -> -, underscore -> _) and join them to their neighbours with no spaces:
        "dot slash build dot sh" is "./build.sh" and "dash dash release" is "--release".
        Write numbers as digits. Keep every other word, the order and the meaning. Keep the language of the message: Vietnamese stays Vietnamese. Do not answer, explain or add anything.
        Reply with the corrected message only.
        Examples (glossary: leader-keynote, Archon, fm-ask, CHANGELOG.md):
        Input: ask leader key note to run arc on again
        Output: ask leader-keynote to run Archon again
        Input: send it with f m ask and update the change log dot md
        Output: send it with fm-ask and update the CHANGELOG.md
        Input: run dot slash build dot sh dash dash release then open slash tmp slash out dot txt
        Output: run ./build.sh --release then open /tmp/out.txt
        Glossary: \(glossary)
        """
    }

    /// The model's answer without what it echoes around it: a leading "Output:" or "Message:", a wrapping pair of quotes, and (for a one-line message) line breaks.
    public static func sanitize(_ answer: String, raw: String) -> String {
        var out = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        // A model that echoes the examples' format answers "Input: ... Output: ..."; the message is after the last "Output:". An answer that does not start that way is left whole.
        if out.hasPrefix("Input:") || out.hasPrefix("Output:"), let r = out.range(of: "Output:", options: .backwards) {
            out = String(out[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for prefix in ["Corrected message:", "Message:"] where out.hasPrefix(prefix) {
            out = String(out.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        if out.count >= 2, let f = out.first, let l = out.last, (f == "\"" && l == "\"") || (f == "“" && l == "”") { out = String(out.dropFirst().dropLast()) }
        if !raw.contains(where: { $0.isNewline }) { out = TextDiff.words(out).joined(separator: " ") }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public enum Verdict: Equatable, Sendable {
        /// Show this as a suggestion.
        case suggest(String)
        /// The pass changed nothing.
        case unchanged
        /// Not shown, with why (a plain sentence).
        case rejected(String)
    }

    /// Words people say for a symbol. A cleanup folds them into the word beside them ("dot slash run dot sh" is "./run.sh"), so they do not count when an answer is
    /// compared with the dictated words for being cut short.
    static let spokenSymbols: Set<String> = ["dot", "slash", "backslash", "dash", "hyphen", "underscore", "colon", "semicolon", "hash", "equals", "at"]

    /// Judges an answer against the dictated words.
    public static func verdict(raw: String, answer: String) -> Verdict {
        let cleaned = sanitize(answer, raw: raw)
        let rawWords = TextDiff.words(raw).filter { !spokenSymbols.contains($0.lowercased()) }.count, cleanedWords = TextDiff.words(cleaned).count
        if cleaned.isEmpty { return .rejected("The suggestion came back empty.") }
        if cleaned == raw.trimmingCharacters(in: .whitespacesAndNewlines) { return .unchanged }
        if rawWords >= 3, cleanedWords * 2 < rawWords { return .rejected("The suggestion dropped most of the words, so it was not shown.") }
        if cleanedWords > TextDiff.words(raw).count * tokenFactor + tokenSlack { return .rejected("The suggestion ran on far past the message, so it was not shown.") }
        return .suggest(cleaned)
    }
}
