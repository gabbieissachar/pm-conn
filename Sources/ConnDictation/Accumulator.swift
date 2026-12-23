// What the recognizer has said so far in one press. DictationTranscriber sends results for ranges of audio: volatile ones that still change and final
// ones that do not. A final result covers audio the volatile results before it also covered, and with `shortDictation` the last batch result is never
// marked final (the scout's note), so the text is kept per audio range, the latest result for a range wins, and whatever is still volatile when the press
// ends is settled as final.
import Foundation

public struct ResultAccumulator: Sendable, Equatable {
    private struct Piece: Equatable, Sendable {
        var text: String
        var start: Double
        var end: Double
    }

    /// Final results by the start of their range.
    private var finals: [Double: Piece] = [:]
    /// The one volatile result: it covers whatever audio no final covers yet, and a newer one replaces it.
    private var volatile: Piece?
    private var finalEnd = -Double.infinity

    public init() {}

    /// A result for the audio from `start` to `end` seconds.
    public mutating func add(text: String, isFinal: Bool, start: Double, end: Double) {
        if isFinal {
            finals[start] = Piece(text: text, start: start, end: end)
            finalEnd = max(finalEnd, end)
            // The volatile result was written before this final and covered at least its range.
            if let v = volatile, v.start < end - 0.001 { volatile = nil }
        } else {
            // A late volatile result for audio a final already covers would write those words twice.
            if start < finalEnd - 0.05 { return }
            volatile = Piece(text: text, start: start, end: end)
        }
    }

    /// The settled text and the text that may still change, each as it should read after the other.
    public func snapshot() -> (final: String, volatile: String) {
        let settled = Self.join(finals.values.sorted { $0.start < $1.start }.map(\.text))
        guard let v = volatile else { return (settled, "") }
        let live = v.text
        if settled.isEmpty { return ("", live.trimmingLeadingSpace()) }
        // The space between the two parts belongs to the live part, so the settled part never ends in a space the box would show.
        return (settled, Self.spaceBetween(settled, live) + live.trimmingLeadingSpace())
    }

    /// The press is over: whatever is still volatile is the last words, so it is final now. Returns the whole text.
    public mutating func settle() -> String {
        if let v = volatile { finals[v.start] = v; volatile = nil }
        return Self.join(finals.values.sorted { $0.start < $1.start }.map(\.text)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Pieces as the recognizer writes them may or may not carry their own spaces; one space goes between two words, none before a mark.
    static func join(_ parts: [String]) -> String {
        var out = ""
        for p in parts where !p.isEmpty { out += spaceBetween(out, p) + p.trimmingLeadingSpace() }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func spaceBetween(_ left: String, _ right: String) -> String {
        guard let l = left.last, let first = right.trimmingLeadingSpace().first else { return "" }
        if l.isWhitespace || ",.;:!?)]}%".contains(first) || "([{".contains(l) { return "" }
        return " "
    }
}

extension String {
    fileprivate func trimmingLeadingSpace() -> String { String(drop(while: { $0.isWhitespace })) }
}
