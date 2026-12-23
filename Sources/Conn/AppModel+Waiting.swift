// Cmd+J in the app model: what waits on the person, and the jump to the next one.
import ConnCore

/// Something that waits on the person: a Herdr agent, or an open question of an extension (by its id).
enum WaitingTarget: Equatable {
    case herdr(AgentRef)
    case extra(String)
}

extension AppModel {
    /// Everything waiting on the person: the Herdr agents with a prompt waiting or done, in the usual order, then an extension's questions.
    var waitingTargets: [WaitingTarget] { fleet.waiting.map { .herdr($0.id) } + ext.waiting.map { .extra($0) } }

    var currentTarget: WaitingTarget? { ext.currentWaiting.map { .extra($0) } ?? selectedRef.map { .herdr($0) } }

    func nextWaitingTarget() -> WaitingTarget? {
        let list = waitingTargets
        guard !list.isEmpty else { return nil }
        guard let cur = currentTarget, let i = list.firstIndex(of: cur) else { return list[0] }
        return list[(i + 1) % list.count]
    }

    func jumpToNextWaiting() {
        switch nextWaitingTarget() {
        case .herdr(let pane)?: select(pane)
        case .extra(let id)?: ext.openWaiting(id)
        case nil: toast("Nothing is waiting on you")
        }
    }
}
