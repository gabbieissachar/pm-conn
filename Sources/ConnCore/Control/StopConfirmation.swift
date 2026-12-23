// The words asked before a stop (README "Stopping an agent", ROADMAP L1): one sentence that says stopping can discard work in progress, what Conn will press, and who says
// whether it worked. A pure function so the sidebar's dialog, the menu bar's inline confirmation and a test all read the same text. The stop itself is still one click on the
// confirmation; nothing else changes (the gate, the keys and the receipt are the same).
import Foundation

public struct StopConfirmation: Equatable, Sendable {
    public var title: String
    public var message: String
    public var confirmLabel: String

    /// The sentence the row asked for.
    public static let discardSentence = "Stopping can discard work in progress."

    /// `privacy` hides the agent's name (Privacy mode hides every name on screen).
    public static func make(agentName: String, harness: String, privacy: Bool = false) -> StopConfirmation {
        let name = agentName.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = privacy || name.isEmpty ? "Stop this agent?" : "Stop \(name.prefix(60))\(name.count > 60 ? "\u{2026}" : "")?"
        let keys: String
        if let plan = InterruptTable.plan(forHarness: harness) {
            if plan.arm != nil, let first = plan.presses.first {
                keys = "Conn will press \(first.label) in this agent's pane, read its screen, and press it again only if the screen shows the agent is running."
            } else {
                keys = "Conn will press \(plan.label) in this agent's pane."
            }
        } else {
            keys = InterruptTable.refusal(for: harness)
        }
        return StopConfirmation(title: title, message: "\(discardSentence) \(keys) Herdr's own state will say whether it stopped.", confirmLabel: "Stop")
    }
}
