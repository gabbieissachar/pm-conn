// The words of a receipt, as a pure function of the record and the time, so the sidebar row and the Agent view say the same thing and a test can read them.
// Plain language, and exact about what is known: "sent" is not "stopped", and "not confirmed" is not "failed".
import Foundation

public struct ControlReceiptLine: Equatable, Sendable {
    public enum Tone: Equatable, Sendable {
        /// Waiting for Herdr.
        case pending
        /// Herdr reported the change.
        case good
        /// Unresolved: Conn does not know what the keys did.
        case caution
        /// Nothing was sent.
        case bad
    }

    public var title: String
    public var detail: String?
    public var tone: Tone
    public var canDismiss: Bool

    public var isPending: Bool { tone == .pending }
}

public enum ControlReceiptText {
    /// `target` names the pane a result is about ("mbp/w1:p3") when there is more than one machine; nil leaves the words as they are with one.
    public static func line(for r: ControlRecord, now: Date, target: String? = nil) -> ControlReceiptLine {
        // "Esc", "Esc Esc", and for a single letter or digit "Key 1" (a bare "1 sent." reads like a count).
        let keys: String = {
            let l = r.presses.map(\.label)
            if l.count == 1, l[0].count == 1, !(r.presses[0].isNavigation) { return "Key \(l[0])" }
            return l.joined(separator: " ")
        }()
        switch r.status {
        case .submitted:
            return .init(title: "\(r.operation.progressive)\u{2026} sending \(keys)", detail: nil, tone: .pending, canDismiss: false)
        case .delivered:
            let left = max(0, Int(r.deadline.timeIntervalSince(now).rounded(.up)))
            return .init(title: "\(keys) sent. \(r.operation.waiting)", detail: "Herdr reports the change \u{00B7} \(left) s left", tone: .pending, canDismiss: false)
        case .sent:
            return .init(title: "\(keys) sent.", detail: "It only moves the selection, so Herdr reports no change for it.", tone: .good, canDismiss: false)
        case .resolved(let o):
            let after = Int(o.at.timeIntervalSince(r.submittedAt).rounded())
            let late = o.at > r.deadline
            let was = o.from == .blocked ? "waiting on you" : o.from.label
            let on = target.map { " \($0)" } ?? ""
            let head = "\(r.operation.resultWord.prefix(1).uppercased() + r.operation.resultWord.dropFirst())\(on)\(late ? " late, after \(after) s" : ""): was \(was), now \(o.to.label)."
            return .init(title: head, detail: nil, tone: .good, canDismiss: false)
        case .unresolved(let why, _):
            switch why {
            case .stateUnchanged(let s):
                let again = r.operation.expectsStateChange && s == r.stateAtSubmit && r.stateAtSubmit == .blocked ? " It may be asking again." : ""
                return .init(title: "Not confirmed: still \(s.label) after \(Int(r.deadline.timeIntervalSince(r.submittedAt).rounded())) s.",
                             detail: "\(keys) was delivered. Look at the agent.\(again)", tone: .caution, canDismiss: true)
            case .deliveryUnknown(let w):
                return .init(title: "Not confirmed: Herdr did not confirm the send.",
                             detail: "\(keys) may or may not have arrived. \(w)", tone: .caution, canDismiss: true)
            case .agentGone:
                return .init(title: "Not confirmed: the agent left the session.", detail: nil, tone: .caution, canDismiss: true)
            case .linkDown:
                return .init(title: "Not confirmed: Herdr was not reachable.",
                             detail: "Conn could not read the agent's state, so it does not know whether \(keys) worked.", tone: .caution, canDismiss: true)
            case .noRunningTurn:
                return .init(title: "Not confirmed: no running turn showed.",
                             detail: "\(r.presses.first?.label ?? "The key") reached the agent, but its screen did not show a running turn, so Conn pressed nothing more. Look at the agent.", tone: .caution, canDismiss: true)
            case .pickerOpen:
                return .init(title: "A revert picker may still be open on the agent. Close it with Esc, never Enter.",
                             detail: "Enter there reverts file changes. \(keys) was sent; look at the agent's screen.", tone: .caution, canDismiss: true)
            case .relaunched(let delivered):
                return .init(title: "Not confirmed: Conn was closed before Herdr answered.",
                             detail: delivered ? "\(keys) was delivered. Look at the agent." : "\(keys) may or may not have arrived. Look at the agent.", tone: .caution, canDismiss: true)
            }
        case .failed(let why, _):
            return .init(title: "Not sent: \(why)", detail: "Nothing reached the agent.", tone: .bad, canDismiss: true)
        case .refused(let why):
            return .init(title: "Not sent: \(why)", detail: nil, tone: .bad, canDismiss: true)
        }
    }
}
