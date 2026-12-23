// The reply of a turn, with the asks box (slice C4, ROADMAP N135): an extension of `TurnTextMaker`, called from `make` with one line. A reply that
// asks you something still open folds like every other reply; while it is folded, the box over it lists what it asks (`AskBox.rows`), so the
// question is still the first thing seen. Opening the reply takes the box away, as the page does; a typed ask with cards keeps it.
import Foundation

extension TurnTextMaker {
    /// The reply's body, clipped when it passes 90 words, with the asks box above it when the turn has one and the reply is clipped (or a typed ask lists
    /// its cards, which the reply may not repeat).
    /// Returns whether the box stands over a folded reply: the page puts "Answer sheet" right under it then, and under the files otherwise.
    @discardableResult static func reply(_ t: Turn, parsed: [Block]?, open: Set<String>, into b: inout TurnTextBuilder, afterBox: (inout TurnTextBuilder) -> Void = { _ in }) -> Bool {
        let replyBlocks = parsed ?? Markdown.blocks(t.reply)
        var boxedOver = false
        if !t.reply.isEmpty, let rows = AskBox.rows(for: t) {
            // Clipped, as the page has it: a reply of more than 90 words, so the question could be behind its fold.
            let clipped = t.replyWords > Clip.limitWords && !open.contains("reply")
            let typedWithCards = t.typedAsk && !t.sheetCards.isEmpty
            if clipped || typedWithCards { askBox(rows, into: &b) }
            boxedOver = clipped
            if clipped { afterBox(&b) }
        }
        foldable(replyBlocks, words: t.replyWords, key: "reply", noun: "reply", open: open, foldable: true, look: .reply, into: &b)
        return boxedOver
    }

    /// The box: one paragraph, the rows joined by the line separator (U+2028), so TextKit lays it out as one piece, a triple click takes all of
    /// it, and `ReaderBoxFragment` draws the tint behind it. A row is drawn as the reply draws its own text (code spans, bold, links, paths); a
    /// card's recommended answer is secondary; a count note is small and secondary.
    static func askBox(_ rows: [AskBox.Row], into b: inout TurnTextBuilder) {
        let drawn = rows.filter { !$0.isEmpty }
        guard !drawn.isEmpty else { return }
        let para = p(indent: 12, after: 0, tail: 12)
        // Each row is built into a scratch builder by the reply's own `inline`, then copied into the turn with the box flags set, so the
        // reply's inline rules (links, paths, pictures) apply here without a change to them.
        var scratch = TurnTextBuilder(uid: "", hash: 0)
        scratch.paths = b.paths
        let note = FontKey(size: PageTokens.Size.who)
        let text = FontKey(size: PageTokens.Size.asks)   // the page's `.asks`: 15
        for (n, row) in drawn.enumerated() {
            if n > 0 { scratch.add("\u{2028}", StyleKey(font: text, para: para)) }
            if row.isNote { inline(AskBox.main(row), font: note, color: .secondary, para: para, into: &scratch); continue }
            inline(AskBox.main(row), font: text, color: .label, para: para, into: &scratch)
            inline(AskBox.recommended(row), font: text, color: .secondary, para: para, into: &scratch)
        }
        scratch.add("\n", StyleKey(font: text, para: para))
        let words = scratch.out.text as NSString
        var at = 0
        for r in scratch.out.runs {
            let piece = words.substring(with: NSRange(location: at, length: Int(r.length)))
            at += Int(r.length)
            var key = scratch.out.styles[Int(r.style)]
            key.box = true; key.boxTint = true
            b.add(piece, key, link: r.link >= 0 ? scratch.out.links[Int(r.link)] : nil, deco: r.deco)
        }
        b.add("\n", StyleKey(font: FontKey(size: 4), para: p(after: 4)))
    }
}
