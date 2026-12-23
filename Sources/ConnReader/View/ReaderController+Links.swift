// The controller's side of the links to other sessions (slice C5). The links are made when text is put in the view (`Assembler`); this changes
// them in place when the list of conversations changes while a conversation is open. Only attributes change, never the characters, and only
// through the storage inside `beginEditing`: never the layout manager, which would switch the Mac's text view back to TextKit 1 for good.
import Foundation

extension ReaderController {
    /// The reader's list of conversations changed: when what decides the links did (a label or an id came or went, or the conversation on screen
    /// is another), edits the turns whose words resolve differently now (the link made or taken out, and the run's own colour back), and
    /// nothing else. An index with the same signature does nothing. Returns how many turns were edited.
    @discardableResult
    func setSessionRefs(_ new: SessionRefs.Index) -> Int {
        guard new.signature != sessionRefs.signature else { return 0 }
        let old = sessionRefs
        sessionRefs = new
        guard !turnRefs.isEmpty, !uids.isEmpty else { return 0 }
        var edited = 0
        var memo: [String: Bool] = [:]
        storage.beginEditing()
        for (i, uid) in uids.enumerated() {
            guard var kept = turnRefs[uid], SessionLinks.affected(kept.names, old: old, new: new, memo: &memo) else { continue }
            SessionLinks.clear(storage, turnStart: turnStarts[i], runs: kept.runs)
            kept.names = SessionLinks.decorate(storage, turnStart: turnStarts[i], runs: kept.runs, index: new)
            turnRefs[uid] = kept
            edited += 1
        }
        storage.endEditing()
        sessionLinkEdits += edited
        return edited
    }
}
