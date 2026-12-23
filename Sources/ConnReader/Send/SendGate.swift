// Whether a message may be sent to the agent that runs the conversation on screen, as far as the app can tell before it asks (the page's
// `renderDock` rules): the Mac builds a gate from Herdr's state for the conversation's session; the iPhone app and the fixtures pass a gate that
// says ready. The reader stays the authority: its own refusals are mapped too (`SendRefusal`). Foundation only: macOS and iOS.
import Foundation

public enum SendReadiness: Equatable, Sendable {
    /// Sending is possible; the agent's name, for "Message <name>".
    case ready(String)
    /// Sending is off, in the page's words.
    case refused(String)
}

public protocol SendGate {
    func readiness(for entry: LiveIndex.Entry) -> SendReadiness
    /// Herdr's raw state for the agent that runs the conversation (`working`, `blocked`, `done`, `idle`, `unknown`), for the bar's "To X · state" line; nil when
    /// the app cannot tell which agent it is. A gate that does not know it leaves the default.
    func stateWord(for entry: LiveIndex.Entry) -> String?
}

public extension SendGate {
    func stateWord(for entry: LiveIndex.Entry) -> String? { nil }
}

/// A gate that says ready for every conversation (a fixture launch, the iPhone app, a check).
public struct OpenSendGate: SendGate {
    public init() {}
    public func readiness(for entry: LiveIndex.Entry) -> SendReadiness { .ready(SendNames.name(of: entry)) }
}

public enum SendNames {
    /// The pane's label, or the first 8 characters of the id.
    public static func name(of entry: LiveIndex.Entry) -> String { entry.pane ?? String(entry.id.prefix(8)) }

    /// The words for an agent Herdr says is in this state (`renderDock`): `blocked` and `unknown` are refused; idle, working and done send.
    public static func refusal(state: String, name: String) -> String? {
        switch state {
        case "blocked": return "\(name) is waiting at a permission prompt or question. Answer it in Herdr first."
        case "idle", "working", "done": return nil
        default: return "Herdr cannot tell what \(name) is doing (it may be suspended to a shell). Check the pane first."
        }
    }

    /// The message bar's words for a blocked agent, which its page words apart from the answer sheet's (`askBlockedReason`): with that agent's permission ask
    /// on screen they point at its card.
    public static func askBlockedReason(_ name: String, open: Bool) -> String {
        open ? "\(name) is waiting for you at a permission prompt. Answer it above (Allow once or Deny); Send is back after that."
             : "\(name) is at a permission prompt or question. Answer it in Herdr first."
    }
}
