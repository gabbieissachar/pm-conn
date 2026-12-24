// The message bar's handlers on the reader model (slice D1): what a click on a turn's Reply does, and "Ask about this" on the step sheet. And the live writes switch (slice Q1).
import SwiftUI

extension ReaderModel {
    /// Dictation's keys (the chord, Escape) work from the bar's box and from this conversation.
    func wireDictation(_ bar: MessageBarModel) {
        bar.dictation?.conversationHasKeyboard = { [weak self] in self?.controller.holdsKeyboard ?? false }
    }

    /// The writes switch, live: builds or drops the writer and the bar's sender together, and tells the marks (the star and the answer sheet read the writer and the sender, so they follow).
    /// Turning on needs a `writesMaker` (a column has none and follows the Reader column's bar); the maker may refuse (a scripted launch that is not a fixture launch), and then
    /// nothing changes and the answer is false. `saving` is false for the launch's own first state. A message already in its Undo window is not sent when writes go off before it
    /// leaves (the bar says so); a request already on its way is not touched. Returns whether the switch now stands as asked.
    @discardableResult
    public func setWrites(_ on: Bool, saving: Bool = true) -> Bool {
        let was = writer != nil
        guard let make = writesMaker else { return canWrite == on }
        if on {
            if writer == nil || bar?.sender == nil {
                guard let kit = make() else { bar?.noteWritesRefused(); return false }
                writer = kit.writer
                bar?.uploader = kit.uploader   // before the sender: a column's bar copies the uploader when the sender changes
                bar?.sender = kit.sender
            }
        } else {
            writer = nil
            bar?.uploader = nil
            bar?.sender = nil
        }
        marks.writesEnabled = on
        // Q11: a held permission answer is taken back as a held message is, and the cards are drawn with or without their buttons at once.
        if !on { permissions.undo() }
        permissionsChanged()
        bar?.refresh()
        if saving && was != on { onWritesChanged?(on) }
        return true
    }
}

extension ReaderModel {
    /// Called from `setUpSlices()`.
    func registerBarActions() {
        register(turnAction: "reply") { [weak self] action in self?.reply(to: action) }
        // Q9: "Comment on this" points the bar like Reply does, and holds or drops a copy on select that is waiting.
        controller.comment.available = { [weak self] index in self?.canComment(onTurn: index) ?? false }
        controller.comment.act = { [weak self] index, passage in self?.comment(onTurn: index, passage: passage) ?? false }
        controller.comment.hover = { [weak self] on in if on { self?.copyOnSelect.hold() } else { self?.copyOnSelect.release() } }
    }

    /// A turn with no reply yet draws a reply card for its steps: there is nothing to reply to in it, and the page offers nothing there.
    private func canComment(onTurn index: Int) -> Bool {
        guard bar != nil, index >= 0, index < controller.uids.count, let t = turn(controller.uids[index]) else { return false }
        return !t.reply.isEmpty
    }

    /// "Comment on this": a pointer to the reply with the selected passage. False when the bar refused it (a message is in its Undo window): a waiting
    /// copy on select then goes ahead.
    private func comment(onTurn index: Int, passage: String) -> Bool {
        guard let bar, index < controller.uids.count, let t = turn(controller.uids[index]), bar.pointAtReply(turn: t, passage: passage) else { return false }
        copyOnSelect.cancelWaiting()
        return true
    }

    /// Reply: a pointer to the turn's reply on the bar. A passage selected anywhere inside that turn goes into the pointer (the page takes one
    /// only inside the reply).
    private func reply(to action: TurnAction) {
        guard let bar, let t = turn(action.uid) else { return }
        let sel = controller.selectedRange
        let whole = controller.range(ofTurns: action.index, through: action.index)
        var passage = ""
        if sel.length > 0, NSIntersectionRange(sel, whole) == sel {
            passage = controller.copyText(sel).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        bar.pointAtReply(turn: t, passage: passage)
    }

    /// "Ask about this" on the open step's sheet: closes the sheet and points the bar at the step.
    public func askAboutStep() {
        guard farMachine == nil, let bar, !bar.isHeld, let s = sheet, let t = turn(s.uid) else { return }
        let index = s.index
        closeStep()
        bar.pointAtStep(turn: t, index: index)
    }
}
