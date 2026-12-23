// The permission card drawn as text in the turn it belongs to: paragraphs that share one box, with each input value indented past the card's own rows, and the
// buttons as the reader's own links, as Pin and Reply are. The turn keeps its id and hash, so a live update, a fold and the build cache see the same turn. The page's card
// shows a long value in a box that scrolls; here it is shown whole. Foundation only (the styles are plain values): macOS and iOS.
import Foundation

/// The cards on one turn: ahead of its own text, and behind it.
struct PermissionPlacedCards: Equatable {
    var before: [PermissionCard] = []
    var after: [PermissionCard] = []
}

enum PermissionCardText {
    /// The column a short value starts in, in characters of the key's monospace face (the page's 7.5 rem key column).
    static let keyColumn = 17
    /// The card's own indent past the line padding (`PageTokens.linePadding`, 12): the page's card is a 1 pt border and 12 pt of padding, as a reply's card is.
    static let inset: Float = 1
    /// Where a value's lines start, in points: past the field names, the sentence and the buttons, so no value reads as one of them.
    static let valueIndent: Float = 17

    /// The value's line breaks as line separators, so a value stays one paragraph and every line of it keeps its indent.
    static func lines(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\u{2028}").replacingOccurrences(of: "\r", with: "\u{2028}")
            .replacingOccurrences(of: "\n", with: "\u{2028}").replacingOccurrences(of: "\u{2029}", with: "\u{2028}")
    }

    /// What the page draws as running text (the title, the folder, the sentence, the note, the machine's chip): its line breaks as spaces, so nothing in
    /// it starts a row of its own.
    static func oneLine(_ s: String) -> String { lines(s).replacingOccurrences(of: "\u{2028}", with: " ") }

    /// The box the page gives a card: by its state, greyed for an ask of a machine that does not answer (`.ask-card.away` comes after the allowed and
    /// denied rules in the page's sheet and before the ended ones).
    static func box(_ card: PermissionCard) -> CardBox {
        switch card.tone {  // an open card keeps the tone `.open`
        case .open: return card.away ? .away : .open
        case .ok: return card.away ? .away : .allowed
        case .no: return card.away ? .away : .denied
        case .other: return .ended
        }
    }

    /// The colour of the word over the title ("Needs you"), by the same states.
    static func tagColor(_ card: PermissionCard) -> ColorKey {
        if card.state == "open" { return card.away ? .secondary : .ask }
        switch card.tone { case .ok: return .ok; case .no: return .open; default: return .secondary }
    }

    static func draw(_ card: PermissionCard) -> TurnText {
        var b = TurnTextBuilder(uid: "", hash: 0)
        func paragraph(indent: Float = PermissionCardText.inset, head: Float? = nil, before: Float = 0, tail: Float = PermissionCardText.inset) -> ParaKey {
            TurnTextMaker.p(indent: indent, head: head, before: before, after: 0, tail: tail, line: PageTokens.Size.askLine)
        }
        var para = paragraph(before: 14)
        let kind = box(card)
        func style(_ font: FontKey, _ color: ColorKey, tag: TagKind = .none, pre: Bool = false) -> StyleKey {
            StyleKey(font: font, color: color, para: para, tag: tag, box: pre, askCard: kind)
        }
        let smallFont = FontKey(size: PageTokens.Size.askTime)
        let next = "\u{2028}"

        // The head: another machine's chip, the word for the record's state, the title and the time.
        if let chip = card.chip {
            b.add("\u{00A0}\(oneLine(chip.label))\u{00A0}", style(FontKey(size: PageTokens.Size.chip, bold: true), .label, tag: .neutral))
            b.add("  ", style(smallFont, .secondary))
        }
        b.add(card.tag.uppercased(), style(FontKey(size: PageTokens.Size.askTag, bold: true), tagColor(card)))
        b.add("  ", style(smallFont, .secondary))
        b.add(oneLine(card.title), style(FontKey(size: PageTokens.Size.askTitle, bold: true), .label))
        b.add("  \(card.time)", style(smallFont, .secondary))
        if let folder = card.folder { b.add(next + oneLine(folder), style(FontKey(size: PageTokens.Size.askWhere), .secondary)) }
        b.add("\n", style(smallFont, .secondary))

        // The input: a short value beside its key, anything else under it in a box of its own, all of it.
        let keyFont = FontKey(size: PageTokens.Size.askKey, bold: true, mono: true)
        for field in card.fields {
            let size = field.block ? PageTokens.Size.askPre : field.code ? PageTokens.Size.askValue : PageTokens.Size.askField
            let valueFont = FontKey(size: size, mono: field.code)
            let key = lines(field.key)
            para = paragraph(head: valueIndent)
            b.add(key, style(keyFont, .secondary))
            if field.block {
                b.add("\n", style(keyFont, .secondary))
                para = paragraph(indent: valueIndent, tail: 10)
                b.add(lines(field.text) + "\n", style(valueFont, .label, pre: true))
            } else {
                b.add(String(repeating: " ", count: max(1, keyColumn - key.utf16.count)), style(keyFont, .secondary))
                b.add(lines(field.text) + "\n", style(valueFont, .label))
            }
        }

        // The foot: the buttons, then what they do or what happened.
        para = paragraph()
        for button in card.buttons {
            let color: ColorKey = !button.enabled ? .faint : button.kind == "allow" ? .ok : button.kind == "deny" ? .open : .accent
            b.add(button.label, style(FontKey(size: PageTokens.Size.askButton, bold: true), color), link: button.enabled ? ReaderAction.turn("perm-\(button.kind)", card.id).link : nil)
            b.add("    ", style(smallFont, .secondary))
        }
        b.add(oneLine(card.say), style(FontKey(size: PageTokens.Size.askSay, bold: card.problem), card.problem ? .open : .secondary))
        if let note = card.note { b.add(next + oneLine(note), style(FontKey(size: PageTokens.Size.askNote), .secondary)) }
        b.add("\n", style(smallFont, .secondary))
        b.add("\n", StyleKey(font: FontKey(size: 4), para: TurnTextMaker.p(after: 4)))
        return b.out
    }

    /// The turn's text with its cards: `before` ahead of the turn's own, `after` behind it. Its id and hash stay.
    static func decorate(_ turn: inout TurnText, _ placed: PermissionPlacedCards) {
        guard !placed.before.isEmpty || !placed.after.isEmpty else { return }
        var out = TurnText(uid: turn.uid, hash: turn.hash)
        out.opened = turn.opened
        for card in placed.before { append(draw(card), to: &out) }
        append(turn, to: &out)
        for card in placed.after { append(draw(card), to: &out) }
        turn = out
    }

    /// One built text behind another: the runs' style, link and table numbers move past those already there.
    private static func append(_ part: TurnText, to out: inout TurnText) {
        let styles = UInt16(out.styles.count), links = Int32(out.links.count), tables = Int32(out.tables.count)
        out.text += part.text
        out.length += part.length
        out.styles += part.styles
        out.links += part.links
        out.tables += part.tables
        out.runs += part.runs.map { run -> Run in
            var r = run
            r.style += styles
            if r.link >= 0 { r.link += links }
            if r.table >= 0 { r.table += tables }
            return r
        }
    }
}
