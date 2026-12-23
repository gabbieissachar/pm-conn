// What the marks do to one turn's text (slice C3). A pin or a queued reply only changes a button's label, which `TurnButtons` already reads from
// the turn's open keys (`Marks/MarkButtons.swift`). A hidden part changes the layout: the page leaves a hidden message or reply out (`partGone`) and,
// while the hidden are shown, draws it dimmed with its own "Show again". The keys are `hidden:<in|reply>` (left out) and `hiddenshown:<in|reply>`
// (drawn muted). `TurnTextMaker.make` sets the builder's gate before the message and before the reply, so everything a later slice adds to either
// part is left out or muted with it, and returns `hiddenTurn` when nothing of the turn is left to draw. Foundation only: macOS and iOS.
import Foundation

/// What the text builder does with what it is given next: nothing (a hidden part), or the same in a quieter colour (a hidden part on show).
struct PartGate {
    var skip = false
    var muted = false
}

struct MarkParts {
    let messageGone: Bool
    let replyGone: Bool
    let messageMuted: Bool
    let replyMuted: Bool

    init(_ open: Set<String>) {
        messageGone = open.contains("hidden:in"); replyGone = open.contains("hidden:reply")
        messageMuted = open.contains("hiddenshown:in"); replyMuted = open.contains("hiddenshown:reply")
    }

    func gate(_ part: MarkPart) -> PartGate {
        switch part {
        case .message: return PartGate(skip: messageGone, muted: messageMuted)
        case .reply: return PartGate(skip: replyGone, muted: replyMuted)
        }
    }

    /// The text colour of a part on show: the body's colour goes to the secondary one; links, tags and the notes' own look stay as they are.
    static func muted(_ k: StyleKey) -> StyleKey {
        guard k.color == .label else { return k }
        var m = k; m.color = .secondary; return m
    }
}

extension TurnTextMaker {
    /// The turn when every part it has is hidden and not on show: one thin line, so the turn keeps its place for a jump (the page keeps an empty,
    /// hidden block with the turn's id). nil when any part is still drawn. A part the turn does not have counts as hidden.
    static func hiddenTurn(_ t: Turn, open: Set<String>) -> TurnText? {
        let parts = MarkParts(open)
        guard parts.messageGone || parts.replyGone else { return nil }
        let hasFlow = !t.steps.isEmpty || !t.notes.isEmpty || t.tools > 0
        let messageLeft = !parts.messageGone && !t.message.isEmpty
        let replyLeft = !parts.replyGone && (!t.reply.isEmpty || hasFlow || t.stopped)
        guard !messageLeft && !replyLeft else { return nil }
        var b = TurnTextBuilder(uid: t.uid, hash: t.hash)
        b.out.opened = true
        b.add("\n", StyleKey(font: FontKey(size: 1), color: .secondary, para: p(before: 0, after: 0)))
        return b.out
    }
}
