// The model's side of slice C5: what a click on a link to a key or to another session does, and the index of conversations the links are made
// from. A key link goes to the turn that asked the key (`go(to:)`); a session link asks the app to show that conversation (`onOpenSession`).
import Foundation
#if os(macOS)
import AppKit
#endif

extension ReaderModel {
    /// Called from `setUpSlices()`: registers the two turn actions the links carry, and gives copy on select the controller's selection and mouse hook.
    func setUpLinks() {
        copyOnSelect.attach(controller)
        register(turnAction: "key") { [weak self] action in if let uid = action.arg { self?.go(to: uid) } }
        register(turnAction: "session") { [weak self] action in if let id = action.arg { self?.openSession(id) } }
    }

    /// A click on a session link: Cmd held and a door to the Reader column (a Watch column's, slice E2) takes it there; any other click is the plain door.
    func openSession(_ id: String) {
        if commandHeld(), let toReader = onOpenSessionInReader { toReader(id) } else { onOpenSession?(id) }
    }

    /// Whether Cmd is down now: the event being handled. The iPhone has no such key.
    public nonisolated static func systemCommandHeld() -> Bool {
        #if os(macOS)
        return NSEvent.modifierFlags.contains(.command)
        #else
        return false
        #endif
    }

    /// What names a session now: the conversations the reader lists, by pane label and id, with the picker's rank, and the ids of the conversation
    /// on screen to skip (a reply naming its own conversation links nowhere). With no door set (`onOpenSession`) it names nothing: a link that
    /// opens nothing is not drawn, so a reader whose host sets no door shows its session names as plain text (a Watch column's door is set by the app, slice E2).
    func sessionIndex() -> SessionRefs.Index {
        guard onOpenSession != nil else { return .empty }
        return SessionRefs.index(conversations, skip: entry.map(SessionRefs.allIds) ?? [], rank: SessionRefs.pickerRank)
    }

    /// After each look at the reader's index: the conversation on screen gets the links the list now allows (nothing happens while the list's
    /// labels and ids are the ones the text was drawn with).
    func refreshSessionRefs() { controller.setSessionRefs(sessionIndex()) }
}
