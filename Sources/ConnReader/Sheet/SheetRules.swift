// The answer sheet's rules (slice D4, ROADMAP N138): a port of what the page's script holds between `rules:start` and `rules:end` in
// `prototype/questionnaire.html` (`sheet.test.js` runs that block alone), plus the lines of that script around it that decide what a pick is
// (`clean`) and what the line starts with (`pointer`). Pure: they take the sheet and the picked answers and touch nothing else. The one thing that
// must not drift is the line the sheet types, because an agent parses it: the cases of `sheet.test.js` and the page's own rules run over the frozen
// fixtures are the tests (`SheetRulesTests`). Foundation only: macOS and iOS.
import Foundation

enum SheetRules {
    /// The picked answers, by card key.
    typealias Picks = [String: String]

    // MARK: What a pick is

    /// JavaScript's `\s` and `trim()` set (not ICU's: it leaves out the vertical tab and the byte order mark).
    static func isJSSpace(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: return true
        default: return false
        }
    }

    /// `v.replace(/[;\n\r]+/g, ", ").replace(/\s+/g, " ").trim()`: a `;` or a line break would end the answer inside the line the agent parses.
    static func clean(_ v: String) -> String {
        var commas = String.UnicodeScalarView()
        var inRun = false
        for s in v.unicodeScalars {
            if s == ";" || s == "\n" || s == "\r" {
                if !inRun { commas.append(contentsOf: ", ".unicodeScalars); inRun = true }
            } else { commas.append(s); inRun = false }
        }
        var out = String.UnicodeScalarView()
        var inSpace = false
        for s in commas {
            if isJSSpace(s) { if !inSpace { out.append(" "); inSpace = true } } else { out.append(s); inSpace = false }
        }
        var scalars = Array(out)
        while let last = scalars.last, isJSSpace(last) { scalars.removeLast() }
        var start = 0
        while start < scalars.count, isJSSpace(scalars[start]) { start += 1 }
        var result = String.UnicodeScalarView()
        result.append(contentsOf: scalars[start...])
        return String(result)
    }

    // MARK: What the session already holds

    /// The answers a sheet already sent in its session (keyed lines written after the reply). Until "Answer again" those cards show what was sent, not a draft,
    /// and they are left out of what Send types.
    static func sentOf(_ q: AnswerSheet, reopened: Bool) -> [String: String] { reopened ? [:] : q.sent }

    static func settledKeys(_ q: AnswerSheet, reopened: Bool) -> [String] {
        let sent = sentOf(q, reopened: reopened)
        return q.cards.map(\.key).filter { sent[$0] != nil }
    }

    static func isAnswered(_ q: AnswerSheet, reopened: Bool) -> Bool { !q.cards.isEmpty && settledKeys(q, reopened: reopened).count == q.cards.count }

    /// The open cards: not sent yet (`build_questionnaire.open_cards` counts the same way).
    static func openCards(_ q: AnswerSheet, reopened: Bool) -> [AnswerCard] {
        let sent = sentOf(q, reopened: reopened)
        return q.cards.filter { sent[$0.key] == nil }
    }

    // MARK: The line

    struct Field: Equatable {
        let key: String
        let isCorrection: Bool
    }

    /// The cards, then the corrections: the order of the line.
    static func fields(_ q: AnswerSheet) -> [Field] { q.cards.map { Field(key: $0.key, isCorrection: false) } + q.corrections.map { Field(key: $0, isCorrection: true) } }

    /// The picked answers Send types, in card order, with the corrections after them. A card the session already answered is left out.
    static func answerLine(_ q: AnswerSheet, _ a: Picks, reopened: Bool) -> String {
        let skip = Set(settledKeys(q, reopened: reopened))
        return fields(q).filter { !(a[$0.key] ?? "").isEmpty && !skip.contains($0.key) }.map { "\($0.key)=\(a[$0.key] ?? "")" }.joined(separator: ";")
    }

    /// The text Copy and Send use: the pointer to the reply that asked, then the answers; nothing when nothing is picked.
    static func messageOf(_ q: AnswerSheet, _ a: Picks, pointer: String, reopened: Bool) -> String {
        let line = answerLine(q, a, reopened: reopened)
        return line.isEmpty ? "" : pointer + line
    }

    /// "Fill recommended": the open cards with no answer yet whose choices name a recommended one, in card order.
    static func fillPlan(_ q: AnswerSheet, _ a: Picks, reopened: Bool) -> [(key: String, value: String)] {
        openCards(q, reopened: reopened).filter { (a[$0.key] ?? "").isEmpty }.compactMap { c in c.options.first(where: \.recommended).map { (c.key, $0.value) } }
    }

    /// What the line leaves out: the open cards with no answer yet.
    static func leftOut(_ q: AnswerSheet, _ a: Picks, reopened: Bool) -> [String] {
        openCards(q, reopened: reopened).filter { (a[$0.key] ?? "").isEmpty }.map(\.key)
    }

    /// `A`, `A and B`, `A, B and C`.
    static func listKeys(_ keys: [String]) -> String {
        keys.count < 3 ? keys.joined(separator: " and ") : keys.dropLast().joined(separator: ", ") + " and " + keys[keys.count - 1]
    }

    /// "2 of 3 answered. C is left out of what Send types."
    static func countText(_ q: AnswerSheet, _ a: Picks, reopened: Bool) -> String {
        let open = openCards(q, reopened: reopened), left = leftOut(q, a, reopened: reopened)
        let done = open.count - left.count
        return "\(done) of \(open.count) answered" + (done > 0 && !left.isEmpty ? ". \(listKeys(left)) \(left.count > 1 ? "are" : "is") left out of what Send types." : "")
    }

    // MARK: Around a card

    /// The keys a card says it depends on (`\b[A-Z]\d{1,2}\b`, ASCII as JavaScript's), in the order written.
    static func dependencies(_ card: AnswerCard) -> [String] {
        var out: [String] = []
        let s = Array(card.depends.unicodeScalars)
        func word(_ c: Unicode.Scalar) -> Bool { (c.value >= 0x30 && c.value <= 0x39) || (c.value >= 0x41 && c.value <= 0x5A) || (c.value >= 0x61 && c.value <= 0x7A) || c == "_" }
        var i = 0
        while i < s.count {
            if s[i].value >= 0x41 && s[i].value <= 0x5A, i == 0 || !word(s[i - 1]) {
                var j = i + 1
                while j < s.count, j - i <= 2, s[j].value >= 0x30 && s[j].value <= 0x39 { j += 1 }
                if j - i >= 2, j == s.count || !word(s[j]) {
                    out.append(String(String.UnicodeScalarView(s[i..<j])))
                    i = j
                    continue
                }
            }
            i += 1
        }
        return out
    }

    /// The keys a card depends on that have no answer, neither picked nor sent.
    static func missingDependencies(_ card: AnswerCard, picks a: Picks, sent: [String: String]) -> [String] {
        dependencies(card).filter { (a[$0] ?? "").isEmpty && sent[$0] == nil }
    }

    // MARK: The pointer

    /// The start of the line: a pointer to the reply that asked (its time and opening words), made by the bar's own port of `live.pointer`. A questionnaire
    /// from before a `/clear` goes to the pane's newest session, which never saw it, and one from before a compaction is held only as a summary: both name
    /// the log and give the questions the answers are keyed to.
    static func pointer(_ q: AnswerSheet, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let earlier = !q.fromSession.isEmpty ? "[From session \(q.fromSession.prefix(8)), before a /clear; its log: \(q.log)] "
            : q.compactedAway ? "[From before this session's last compaction; its log: \(q.log)] " : ""
        return earlier + BarPointer.reply(at: q.at, reply: q.reply, unheld: !earlier.isEmpty, asks: q.cards.map { "\($0.key): \($0.question)" }, now: now, timeZone: timeZone)
    }
}
