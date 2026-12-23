// The faded copies at the end of the conversation (ROADMAP N174): what the bar sent that the conversation does not hold yet, laid after the last turn
// and taken away as the turns arrive. The live update never sees them (`ReaderController.showSent`).
import Foundation
import Combine

extension ReaderModel {
    /// Called when the bar is set: every change of the bar (a press, the countdown, an answer, a Dismiss) lays the copies again.
    func watchBar() {
        // `objectWillChange` comes before the change: the copies are read once it is made.
        barWatch = bar?.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.showSent() }
        }
        controller.onSent = { [weak self] action, id in self?.sentAction(action, id) }
        showSent()
    }

    /// Lays the copies that belong under the conversation in the text, or takes them away. `follow` false where the caller places the window.
    func showSent(follow: Bool = true) {
        // Only under its own conversation: while another one opens, the text still shows the last. An id a `/clear` moved on is the same one.
        guard let bar, let entry, bar.conversation == entry.id, let shown = textConversation, shown == entry.id || entry.ids.contains(shown) else {
            controller.showSent([], follow: false); return
        }
        guard bar.hasSent || controller.showsSent else { return }
        controller.showSent(bar.pendingCopies(turns: controller.uids.compactMap { turn($0) }), follow: follow)
    }

    private func sentAction(_ action: SendStatusLine.Action, _ id: Int) {
        guard let bar else { return }
        switch action {
        case .undo: bar.undo()
        case .now: bar.sendNow()
        case .dismiss: bar.dismissCopy(id)
        }
    }
}
