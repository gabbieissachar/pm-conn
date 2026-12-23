// The model's part of the permission cards (slice Q11): which turn each card of the conversation on screen goes on, the turns drawn again when that or a
// card's words change, the clicks on a card's buttons, Esc, and what the message bar is told. The list and the answers are `PermissionsModel`
// (`let permissions` in `ReaderModel.swift`'s slice block), the card's words `PermissionRules`, its look `PermissionCardText`. Foundation and SwiftUI: macOS and iOS.
import SwiftUI

extension ReaderModel {
    /// Called from `setUpSlices()`, after `setUpNavigation()`, whose key handler it goes in front of.
    func setUpPermissions() {
        permissions.attach(self)
        permissions.onChange = { [weak self] in self?.permissionsChanged() }
        register(turnAction: "perm-allow") { [weak self] a in if let id = a.arg { self?.permissions.answer(id, "allow") } }
        register(turnAction: "perm-deny") { [weak self] a in if let id = a.arg { self?.permissions.answer(id, "deny") } }
        register(turnAction: "perm-undo") { [weak self] _ in self?.permissions.undo() }
        let keys = controller.onKey
        controller.onKey = { [weak self] key in
            if key == "\u{1b}", self?.permissions.undo() == true { return true }
            return keys?(key) ?? false
        }
    }

    /// The message bar says so while an ask of this conversation waits (Send is held back then), and an Esc in its box that it has no use for takes a
    /// held answer back, as on the page.
    func wirePermissions(_ bar: MessageBarModel) {
        bar.permissionOpen = { [weak self] in self.map { $0.permissions.openAsk(of: $0.permissionSessions) } ?? false }
        bar.permissionUndo = { [weak self] in self?.permissions.undo() ?? false }
    }

    /// Takes a held answer back before it is sent. A column that another conversation takes, or that closes, calls it: the web column's page is loaded again
    /// or gone then and its timer with it, so nothing is sent after the card and its Undo have left the screen.
    public func takeBackHeldAnswer() { permissions.undo() }

    func takeBackOnDocumentsEscape() -> Bool { documentsOpen && permissions.undo() }

    /// Every session id of the conversation on screen: a `/clear` starts a new one.
    var permissionSessions: [String] { entry.map { $0.ids + [$0.id] } ?? [] }

    /// The cards that belong on the turns in the text now, or on the turns `uids` that are about to be.
    func placedCards(uids: [String]? = nil) -> [String: PermissionPlacedCards] {
        let mine = permissions.asks(of: permissionSessions)
        guard !mine.isEmpty else { return [:] }
        let turns = (uids ?? controller.uids).map { (uid: $0, at: turn($0)?.at) }
        return PermissionRules.placements(mine, turns: turns, whole: whole).mapValues { placed in
            PermissionPlacedCards(before: placed.before.map { permissions.card($0) }, after: placed.after.map { permissions.card($0) })
        }
    }

    /// One turn's text as it goes into the view: built with what is open, its permission cards on it. The build cache holds no card.
    func builtText(_ turn: Turn, open keys: Set<String>, cards placed: [String: PermissionPlacedCards]? = nil) -> TurnText {
        var text = TurnTextMaker.make(turn, open: keys, buttons: buttons)
        putCards(placed ?? placedCards(), on: &text)
        return text
    }

    /// A built turn's cards go on it, and are noted as drawn.
    func putCards(_ placed: [String: PermissionPlacedCards], on text: inout TurnText) {
        let cards = placed[text.uid]
        if let cards { PermissionCardText.decorate(&text, cards) }
        drawnCards[text.uid] = cards
    }

    /// Puts the cards where they belong: each turn whose cards are not the ones drawn on it is built again in place. While the window follows the end it
    /// stays at the end, so a new ask is seen; otherwise the top line stays.
    func drawPermissions() {
        let wanted = placedCards()
        let changed = Set(wanted.keys).union(drawnCards.keys).filter { wanted[$0] != drawnCards[$0] }
        guard !changed.isEmpty else { return }
        marksChanged(Set(changed), keepEnd: controller.followsEnd, cards: wanted)
    }

    /// An ask came, went or says something new.
    func permissionsChanged() {
        drawPermissions()
        bar?.redraw()
    }
}
