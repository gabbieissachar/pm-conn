// What the bar says, in the page's places (`renderDock` and `pendingNodes`, `template.html`): the one status line, and the faded copies at the end of
// the conversation for what was sent and is not there yet. The model itself is `MessageBarModel.swift`.
import Foundation

extension MessageBarModel {
    /// How long the status line keeps "Sent to ..." and "Undone ..." (the page's timers).
    public static let sentSeconds: Double = 4
    public static let undoneSeconds: Double = 6

    // MARK: The status line

    /// In the page's order: the window's count, a command's question, a passing notice, what became of the last message, why Send is off, the
    /// request on its way. Nil when there is nothing to say: the bar then draws `toLine`, the page's idle "To <name> · state".
    public func dockStatus(now: Double? = nil) -> DockStatus? {
        let t = now ?? clock.now()
        if heldHere { return DockStatus(words: heldWords) }
        let question = commandQuestion
        if !question.isEmpty { return DockStatus(words: question) }
        if let n = notice { return DockStatus(words: n.words, bad: n.isError) }
        if let outcome = outcomeStatus(now: t) { return outcome }
        // Red when there is a pane it is about. Another machine's list keeps the label of a pane that closed, which is no fault.
        if let why = visibleReason { return DockStatus(words: why, bad: entry?.pane != nil && (farMachine == nil || entry?.paneLive == true) && sender != nil && !isHeld) }
        if let s = here, s.flying {
            guard let note = s.note, !note.isEmpty else { return dockSay().map { DockStatus(words: $0) } }
            let doing = String(note.prefix(1)).lowercased() + String(note.dropFirst())
            return DockStatus(words: BarLine.to(name: s.name, state: StateWords.line(paneState)) + " \u{00B7} \(doing)")
        }
        return nil
    }

    private func outcomeStatus(now: Double) -> DockStatus? {
        guard let result else { return nil }
        switch result {
        case .sent(let rec):
            guard now - resultAt < Self.sentSeconds else { return nil }
            if let note = rec.note { return DockStatus(words: note) }
            let answer = rec.delivered == "answered_dialog" ? ", as the answer to its question" : ""
            return DockStatus(words: "Sent to \(rec.label) at \(BarPointer.time(rec.at))\(answer).")
        case .undone:
            guard now - resultAt < Self.undoneSeconds else { return nil }
            return resultText.map { DockStatus(words: $0) }
        case .failed, .uncertain, .unconfirmed, .keptApart:
            return resultText.map { DockStatus(words: $0, bad: true) }
        }
    }

    // MARK: The faded copies

    /// There is something to lay at the end of a conversation.
    var hasSent: Bool { !hold.sentCopies.isEmpty || here != nil }

    /// The faded copies under the conversation on screen, whose turns are given: each sent message it does not hold yet (one it holds goes for
    /// good), then the one still in its window or on its way.
    public func pendingCopies(turns: [Turn], now: Double? = nil) -> [PendingCopy] {
        guard entry != nil, conversation != nil else { return [] }
        let t = now ?? clock.now()
        let ids = Set(idsHere)
        hold.sentCopies.removeAll { ids.contains($0.conversation) && SentMatch.landed(text: $0.text, at: $0.record.at, in: turns) }
        var out = hold.sentCopies.filter { ids.contains($0.conversation) }.map {
            PendingCopy(id: $0.id, line: SendStatus.describe($0.record, now: t, time: { BarPointer.time($0) }), text: $0.text, pointed: $0.pointed)
        }
        // The one still on its way, whichever bar it was typed in. The answer sheet's has no copy (its page lays none).
        if let s = here, s.hasCopy {
            let words = PendingCopy.words(of: s.meta.message)
            if s.flying {
                let line = SendStatus.describe(SentRecord(at: t, label: s.name), flight: true, now: t, time: { BarPointer.time($0) })
                out.append(PendingCopy(id: PendingCopy.flying, line: line, text: words, pointed: s.target != nil))
            } else if let line = statusLine(now: t) {
                out.append(PendingCopy(id: PendingCopy.held, line: line, text: words, pointed: s.target != nil))
            }
        }
        return out
    }

    /// Dismiss on a faded copy: it leaves every bar that shows it.
    public func dismissCopy(_ id: Int) {
        hold.dismissCopy(id)
        scheduleRedraw()
    }
}
