// The page's wake-up rows and divider lines as built text (parity slice Q6, ROADMAP N141). A turn that is a wake-up, a repeated doorbell or a change of session is not a message
// in a bubble and a reply in a card: the page (`exchangeNode`, `inputBlock` in `prototype/template.html`) draws
//   - a wake-up that added nothing (`folded`) as a row: the time, `Wake-up · <label>` and, when it has a reply, the reply's word count at the right edge, with a dashed line above;
//     a press opens the reply card under it;
//   - any other wake-up, and every wake-up while "Wake-ups" is on, as one line `Wake-up · <date> · <label>` and the reply card;
//   - a doorbell rung again as the divider `Firstmate rang again · <time>`, and the reply card;
//   - a change of session as the divider `<label> · <date>`.
// The paragraph of a row or a line carries `StyleKey.row`, so the layout gives it a `ReaderRowFragment`, which cuts the line with an ellipsis, draws the dashed line above a row and
// the count at its right edge, and the hairlines either side of a divider. Foundation only: macOS and iOS.
import Foundation

/// Which of the page's shapes a turn is drawn as, in place of a message bubble.
enum RowForm: Equatable {
    case fold, line, doorbell, session

    /// nil for every other turn. `open` holds `wakes` while the wake-ups are shown (every folded one is then drawn as its line).
    static func of(_ t: Turn, open: Set<String>) -> RowForm? {
        switch t.source {
        case "wake": return t.folded && !open.contains("wakes") ? .fold : .line
        case "firstmate": return t.repeated ? .doorbell : nil
        case "session": return .session
        default: return nil
        }
    }

    /// Whether a reply card follows: for a line and a doorbell the page's rule (`ex.reply || ex.tools`, the count of tool calls), never for a session's divider, and for a row
    /// only while it is opened and has words (the page: `open && ex.reply`).
    func card(_ t: Turn, open: Set<String>) -> Bool {
        switch self {
        case .fold: return open.contains("fold") && !t.reply.isEmpty
        case .line, .doorbell: return !t.reply.isEmpty || t.tools > 0
        case .session: return false
        }
    }
}

extension TurnText {
    /// The prefix of a link entry that is no link but the words of a tooltip (the page's `title`): the assembler puts the rest on the run as its tooltip.
    static let tipPrefix = "tip:"

    /// This row with the spacing it has beside its neighbours: a row just below another has no gap between the dashed line and the one above, and one just above another
    /// no more than its padding (the page's rows are stacked buttons; only the first and the last of a group have the margin), and the slot's own hash.
    func fitted(prev: Bool, next: Bool, hash: UInt64) -> TurnText {
        var t = self
        t.hash = hash
        guard prev || next else { return t }
        t.styles = styles.map { s in
            guard s.row == RowKind.fold.rawValue else { return s }
            var k = s
            if prev { k.para.before = TurnTextMaker.rowJoinedBefore }
            if next { k.para.after = TurnTextMaker.rowJoinedAfter }
            return k
        }
        return t
    }
}

extension TurnText {
    /// A change of session with the room under it a row needs: the divider's margin (14) and the row group's (8) add to 22 over the row's padding, less what the row keeps itself.
    func dividerFitted(beforeRow: Bool, hash: UInt64) -> TurnText {
        var t = self
        t.hash = hash
        guard beforeRow else { return t }
        t.styles = styles.map { s in
            guard s.row == RowKind.divider.rawValue else { return s }
            var k = s
            k.para.after = TurnTextMaker.dividerBeforeRow
            return k
        }
        return t
    }
}

extension TurnTextMaker {
    /// The space under a divider that a row follows, measured against the page's picture.
    static let dividerBeforeRow: Float = 8

    /// The page's `.fold`: 13 px.
    static let rowSize = PageTokens.Size.more
    /// The space above a row that begins a group, measured against the page's picture: the margin of the run that holds it (8 px), the dashed line (1) and the padding (5) come to
    /// 11 here, since the card above already keeps some of it; above a row under another: the line and the padding (the page's rows are 30 px apart).
    static let rowBefore: Float = 11
    static let rowJoinedBefore: Float = 5
    /// The space under the last row of a group, which the margin of the group (8) and the padding (5) make; under a row that has another below it, the padding.
    static let rowAfter: Float = 7
    static let rowJoinedAfter: Float = 5
    /// The page's `gap: 6px` between the time and the words: an en space is half the size of the type (6.5 at 13), and a copy reads it as one ordinary space.
    static let rowGap = "\u{2002}"

    /// One line of words: any run of white space, line breaks too, is one space (the page's rows are `white-space: nowrap`).
    static func oneLine(_ s: String) -> String { s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ") }

    /// How much room a row's count takes at the right edge, so the label's cut stops short of it: a digit of 13 pt type is about 8 pt wide, a letter 10, and a gap of 6 more.
    static func countReserve(_ count: String) -> Float {
        count.isEmpty ? 0 : Float(count.unicodeScalars.reduce(0) { $0 + ($1.value >= 48 && $1.value <= 57 ? 8 : 10) }) + 6
    }

    /// A row: the time (dim), the words (muted) and, in the link, the count the row draws at its right edge. `arg` is what a press does (`fold`: open the reply; `run`: open the run).
    static func foldRow(time: String, words: String, count: String, arg: String, into b: inout TurnTextBuilder) {
        let para = p(before: rowBefore, after: rowAfter, tail: countReserve(count))
        let row = RowKind.fold.rawValue
        let link = ReaderAction.turn("wake", count.isEmpty ? arg : arg + ":" + count).link
        b.add(time, StyleKey(font: FontKey(size: rowSize), color: .dim, para: para, row: row), link: link)
        b.add(rowGap + oneLine(words), StyleKey(font: FontKey(size: rowSize), color: .secondary, para: para, row: row), link: link)
        b.add("\n", StyleKey(font: FontKey(size: rowSize), color: .secondary, para: para, row: row))
    }

    /// A wake-up that added something: `Wake-up · <date> · <label>`, 12 px muted, one line; the whole label is its tooltip.
    static func wakeLine(_ t: Turn, into b: inout TurnTextBuilder) {
        let para = p(before: 1, after: 2)
        let k = StyleKey(font: small, color: .secondary, para: para, row: RowKind.line.rawValue)
        let when = Self.when(t.at), who = oneLine(t.who)
        b.add(when.isEmpty ? "Wake-up \u{00B7} \(who)" : "Wake-up \u{00B7} \(when) \u{00B7} \(who)", k, link: TurnText.tipPrefix + t.who)
        b.add("\n", k)
    }

    /// A divider line: 12 px faint, centred, a hairline each side. `after` is what a reply card that follows needs to stand 14 px under it.
    static func divider(_ words: String, tip: String?, after: Float, into b: inout TurnTextBuilder) {
        let para = p(before: 11, after: after)
        let k = StyleKey(font: small, color: .faint, para: para, row: RowKind.divider.rawValue)
        b.add(words, k, link: tip.map { TurnText.tipPrefix + $0 })
        b.add("\n", k)
    }

    /// What a turn that is not a message and a reply draws first: its row, line or divider. The reply card, when there is one, is the maker's.
    static func drawForm(_ form: RowForm, _ t: Turn, open: Set<String>, into b: inout TurnTextBuilder) {
        switch form {
        case .fold:
            foldRow(time: RunRows.clock(t.at), words: "Wake-up \u{00B7} \(oneLine(t.who))", count: t.reply.isEmpty ? "" : "\(t.replyWords)w", arg: "fold", into: &b)
        case .line:
            wakeLine(t, into: &b)
        case .doorbell:
            divider("Firstmate rang again \u{00B7} \(RunRows.clock(t.at))", tip: "\(Self.when(t.at)): the doorbell for the Firstmate instruction above, again", after: form.card(t, open: open) ? 10 : 0, into: &b)
        case .session:
            let when = Self.when(t.at)
            divider(oneLine(t.who) + (when.isEmpty ? "" : " \u{00B7} " + when), tip: nil, after: 0, into: &b)
        }
    }

    /// A closed run: its row, in the first turn's slot. Never kept in the cache.
    static func runRow(uid: String, hash: UInt64, span: String, count: Int) -> TurnText {
        var b = TurnTextBuilder(uid: uid, hash: hash)
        b.out.opened = true
        foldRow(time: span, words: RunRows.words(count: count), count: "", arg: "run", into: &b)
        return b.out
    }
}
