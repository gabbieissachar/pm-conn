// The reply's Sheet button and its panel (slice Q9 task 1, ledger row 52), as the reader's page has them (`sheetFixControl`, `paintSheetFix`, `markSheet` and
// `rerenderSheet` in `template.html`): mark a reply's answer sheet wrong, mark a reply that should have one, or build the pages again. Here: which reply has
// the button, the page's words, the bodies of the two writes and the button itself. The state is `Sheet/SheetFixModel.swift`. Foundation only: macOS and iOS.
import Foundation

enum SheetFix {
    /// The button's action name. Not `sheet-...`: the checks count "Answer sheet" links by the prefix `a=sheet`.
    static let action = "flag-sheet"
    /// The open key that draws the button pressed: the reply is marked.
    static let flaggedKey = "flagged:reply"
    static let button = "Sheet"

    /// The page's `SHEET_HINT`: a reply that reads like one that wants keyed answers ("E1=a", "reply with").
    private static let hint = try! NSRegularExpression(pattern: "\\b[A-Z][0-9]{1,2}\\s*=|\\breply (?:with|like)\\b", options: [.caseInsensitive])

    static func readsKeyed(_ reply: String) -> Bool { hint.firstMatch(in: reply, range: NSRange(reply.startIndex..., in: reply)) != nil }

    /// The page's `sheetFixOffered`: a reply the store can name, that has a sheet, asks something of you, or reads like a keyed-answer reply. Another
    /// machine's conversation is the model's rule (`ReaderModel.buttons`).
    static func offered(_ t: Turn) -> Bool {
        !t.reply.isEmpty && MarksStore.validUID(t.uid) && (!t.sheet.isEmpty || t.verdict == "needs-you" || readsKeyed(t.reply))
    }

    /// The page's `flagKey`.
    static func key(_ uid: String) -> String { MarksStore.key(uid, .reply) }

    /// The button's tooltip, by whether the reply has a sheet.
    static func tip(hasSheet: Bool) -> String {
        hasSheet ? "This reply's answer sheet: mark it wrong, or draw it again"
                 : "This reply has no answer sheet: mark it as one that should have it, or draw it again"
    }

    /// After Reply on the reply's header line. The argument says whether there is a sheet, for the tooltip.
    static let buttons: [TurnButton] = [
        TurnButton(name: action, part: .reply, label: { _ in SheetFix.button }, shows: { SheetFix.offered($0) },
                   argFor: { $0.sheet.isEmpty ? "none" : "has" }, look: { $0.contains(SheetFix.flaggedKey) ? .pressed : .plain }),
    ]

    // MARK: The panel's words

    static let markWrong = "Mark: this sheet is wrong"
    static let markMissing = "Mark: this should be a sheet"
    static let markTip = "Keep this reply for the sheet finder's tests (reader.py sheet-flags)"
    static let clear = "Clear mark"
    static let clearTip = "Take the mark off this reply"
    static let rerender = "Re-render"
    static let rerenderTip = "Build the pages again now, with the sheet finder as it is on disk"
    static let drawing = "Drawing it again\u{2026}"
    static let hintLine = "A marked reply is kept for the finder's tests: reader.py sheet-flags lists them and prints a reply's shape with its words masked."

    /// The reply's questions: `sheet_count`, else the cards it lists.
    static func questions(_ t: Turn) -> String {
        let n = t.sheetCount > 0 ? t.sheetCount : t.sheetCards.count
        return "\(n) question\(n == 1 ? "" : "s")"
    }

    /// The panel's first line: whether the reply is marked, then what the finder made of it. `flag` is the mark's kind and when it was made.
    static func line(_ t: Turn, flag: (kind: String, at: Double)?) -> String {
        line(questions: t.sheet.isEmpty ? nil : questions(t), flag: flag.map { (kind: $0.kind, when: TurnTextMaker.when($0.at)) })
    }

    /// The same line from its parts: `questions` is nil for a reply with no sheet.
    static func line(questions: String?, flag: (kind: String, when: String)?) -> String {
        let now = questions.map { "It has an answer sheet with \($0)." } ?? "It has no answer sheet."
        guard let flag else { return "Not marked. \(now)" }
        let kind = flag.kind == "wrong" ? "as a wrong sheet" : "as a reply that should have a sheet"
        return "Marked \(kind), \(flag.when). \(now)"
    }

    /// What Re-render says once the pages are built. `now` is the reply as they hold it, nil when it is no longer there.
    static func drawn(_ now: Turn?) -> String {
        guard let now else { return "Drawn again, but this reply is no longer on the page." }
        return now.sheet.isEmpty ? "Drawn again: still no answer sheet." : "Drawn again: it is an answer sheet with \(questions(now))."
    }

    static func failed(_ why: String) -> String { "Could not draw it again: \(why)" }

    // MARK: The writes (`POST sheet-flags`)

    /// The mark of `t`'s reply in conversation `conversation`: a sheet is wrong, a reply without one should have one.
    static func flag(_ t: Turn, conversation: String) -> [String: Any] {
        ["op": "flag", "key": key(t.uid), "conv": conversation, "at": t.replyAt ?? t.at ?? 0, "kind": t.sheet.isEmpty ? "missing" : "wrong"]
    }

    static func unflag(_ uid: String) -> [String: Any] { ["op": "unflag", "key": key(uid)] }
}
