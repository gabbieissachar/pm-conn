// The box over a folded reply that asks you something (slice C4, ROADMAP N135): what it holds, as plain data. The web page folds an asking
// reply and puts a box above the clipped body with the questions, so the question is still the first thing seen (`replyCard` in
// `prototype/template.html`); these are its rules, with its cases. Pure and Foundation only: macOS and iOS. `TurnText+C4.swift` draws it.
import Foundation

enum AskBox {
    /// One line of the box: a sheet card's key, question and recommended answer, an asking line of the reply, or a count note.
    struct Row: Equatable {
        /// A card's key (`E1`), drawn bold before its question; nil for an asking line and a note.
        var key: String? = nil
        /// The card's question, the asking line with its list marker taken off, or the note's words.
        var text: String
        /// The card's recommended answer, drawn after " - recommended: "; nil when the card names none.
        var rec: String? = nil
        var isNote = false

        /// Whether the row draws anything (an asking line past the end of the reply, or an empty one, is a row that is counted and not drawn).
        var isEmpty: Bool { !isNote && key == nil && text.isEmpty }
    }

    /// The box shows at most this many cards, or asking lines.
    static let maxCards = 4
    static let maxLines = 3

    /// The rows of the turn's box, or nil when it has none: the turn asks something still open (`needsYou`) and has sheet cards or asking
    /// lines beyond the first two (those are in the clipped reply anyway).
    static func rows(for t: Turn) -> [Row]? {
        guard t.needsYou else { return nil }
        let cards = t.sheetCards
        let later = t.askLines.filter { $0 > 1 }
        guard !cards.isEmpty || !later.isEmpty else { return nil }
        var out: [Row] = []
        if !cards.isEmpty {
            for c in cards.prefix(maxCards) { out.append(Row(key: c.key, text: c.question, rec: c.recommended.isEmpty ? nil : c.recommended)) }
            // The sheet can hold more questions than the card list carries (the list stops at 8): its own count wins when it is given.
            let total = t.sheetCount > 0 ? t.sheetCount : cards.count
            if total > maxCards { out.append(Row(text: "and \(total - maxCards) more in the answer sheet", isNote: true)) }
        } else {
            // Lines as the page splits them (`reply.split("\n")`): a carriage return before the break stays out of the row.
            let lines = t.reply.components(separatedBy: "\n")
            for n in later.prefix(maxLines) {
                var line = n < lines.count ? lines[n] : ""
                if line.hasSuffix("\r") { line.removeLast() }
                out.append(Row(text: stripMarker(line)))
            }
            if later.count > maxLines { out.append(Row(text: "and \(later.count - maxLines) more below", isNote: true)) }
        }
        return out
    }

    /// A list marker (`-`, `*`, `1.`, `1)`) and the space after it, taken off the start of a line (the page's own pattern).
    static func stripMarker(_ line: String) -> String {
        line.replacingOccurrences(of: #"^\s*(?:[-*]|\d+[.)])\s+"#, with: "", options: .regularExpression)
    }

    // MARK: Inline markdown of a row

    static let inlineOptions = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                                       failurePolicy: .returnPartiallyParsedIfPossible)

    /// The inline markdown of a row (code spans, bold, italic, strike, links, pictures), as the reply's own `Inline` values and by the same rules
    /// as `Markdown.blocks` (only a web address links, a picture is its description). Block syntax is not read: the page's row is inline only, so a
    /// line that starts with `#` or `>` stays words. A row is one line: a break inside it is a space.
    static func inline(_ text: String) -> [Inline] {
        guard !text.isEmpty else { return [] }
        guard let parsed = try? NSAttributedString(markdown: text, options: inlineOptions, baseURL: nil) else { return [Inline(text: text)] }
        let ns = parsed.string as NSString
        var out: [Inline] = []
        parsed.enumerateAttributes(in: NSRange(location: 0, length: parsed.length)) { attrs, range, _ in
            let raw = (attrs[.inlinePresentationIntent] as? NSNumber)?.uintValue ?? 0
            let intent = InlinePresentationIntent(rawValue: raw)
            var piece = Inline(text: ns.substring(with: range))
            if intent.contains(.softBreak) || intent.contains(.lineBreak) { piece.text = " " }
            piece.bold = intent.contains(.stronglyEmphasized)
            piece.italic = intent.contains(.emphasized)
            piece.code = intent.contains(.code)
            piece.strike = intent.contains(.strikethrough)
            if let image = attrs[.imageURL] as? URL {
                piece.image = true
                if image.scheme == "http" || image.scheme == "https" { piece.link = image }
                if piece.text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FFFC}"))).isEmpty { piece.text = "image" }
            } else if let link = attrs[.link] as? URL, link.scheme == "http" || link.scheme == "https" {
                piece.link = link
            }
            out.append(piece)
        }
        return out.isEmpty ? [Inline(text: text)] : out
    }

    /// What a row says before its recommended answer: a card's key in bold and its question, or the asking line, or the note.
    static func main(_ row: Row) -> [Inline] {
        if row.isNote { return [Inline(text: row.text)] }
        var out: [Inline] = []
        if let key = row.key { out.append(Inline(text: key, bold: true)); if !row.text.isEmpty { out.append(Inline(text: " ")) } }
        return out + inline(row.text)
    }

    /// A card's recommended answer with the page's words before it, or nothing.
    static func recommended(_ row: Row) -> [Inline] {
        guard let rec = row.rec, !rec.isEmpty else { return [] }
        return [Inline(text: " - recommended: ")] + inline(rec)
    }
}
