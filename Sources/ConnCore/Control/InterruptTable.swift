// How each harness is interrupted: the key, how many presses, the gap between presses and a key that clears the composer afterwards.
//
// The facts are copied from Firstmate's verified per-harness table (the firstmate repository, read 2026-11-14), not discovered here:
//   - `bin/fm-control-lib.sh`: `fm_control_interrupt_key` (Escape for every adapter except grok, whose Escape only moves focus to the scrollback and which
//     cancels on Ctrl+C), `fm_control_interrupt_repeat` (OpenCode and Devin take a double Escape, every other adapter one press),
//     `fm_control_interrupt_press_gap` (0.2 s between presses, 0.5 s for Devin and Command Code), `fm_control_interrupt_clear_key` (muse restores the cancelled
//     prompt into its composer, so Ctrl+U follows), `fm_control_interrupt_arm_signal` (Devin only: a second press is sent only after the screen says
//     "esc again to interrupt") and `fm_control_interrupt_transport` (polytoken has no key at all: its interrupt is a REST call).
//   - `.agents/skills/harness-adapters/references/harness/<harness>.md`: the same rows, with the live verification behind each.
// Where Firstmate's table and this one differ, Firstmate's wins: change this file when that one changes.
//
// Devin has an armed plan (ROADMAP L1): its idle double Escape opens the /revert picker, where Enter reverts file changes, so the second press goes only after a screen read
// shows "esc again to interrupt" (a running turn renders it for about three seconds; an idle agent renders nothing), never sooner than 0.5 s after the first, and a revert picker
// that a mistimed press opened is closed with one Escape, never Enter (`fm_control_interrupt_arm_signal`, `_press_gap`, `_hazard_signal`, verified live by Firstmate on devin 3000.11.1).
//
// What Conn leaves out on purpose, and says so instead of guessing:
//   - polytoken: no key exists; its interrupt is a call to the session's own daemon, whose port and credential Conn does not hold; a key press would only be improvised.
//   - A harness that is not in Firstmate's verified list (copilot, droid, kilo, hermes, qodercli, qwen, mastracode and anything Herdr does not name): no verified key.
// One more rule comes from the same table: an Escape on an idle agent is not harmless everywhere (Command Code and Devin open a rewind or revert picker on a fast
// idle double press), so `ControlGate` only lets an interrupt go to an agent Herdr reports as working, and one control at a time per agent.
import Foundation

public struct InterruptPlan: Equatable, Sendable {
    /// What a harness shows before a later press is safe: a press after the first goes only once the visible screen holds `signal`, and a surface a mistimed press can open
    /// (`hazards`) is closed with one Escape afterwards.
    public struct Arm: Equatable, Sendable {
        /// Text the screen shows after the first press when it landed on a running turn.
        public var signal: String
        /// Seconds the signal is waited for, polling every `poll` seconds.
        public var wait: TimeInterval
        public var poll: TimeInterval
        /// Text of a surface a mistimed press opens (Devin's revert picker, where Enter reverts file changes). Seen after the presses, it is closed with Esc, never Enter.
        public var hazards: [String]
        /// How many of the screen's last non-blank rows are searched for the signal and the hazards (the harness draws both at the bottom; text above is output).
        public var rows: Int

        public init(signal: String, wait: TimeInterval = 3, poll: TimeInterval = 0.2, hazards: [String] = [], rows: Int = 12) {
            self.signal = signal; self.wait = wait; self.poll = poll; self.hazards = hazards; self.rows = rows
        }

        /// Devin: `fm_control_interrupt_arm_signal` and `fm_control_interrupt_hazard_signal`.
        public static let devin = Arm(signal: "esc again to interrupt", hazards: ["Revert to step:", "\u{21B5} revert"])
    }

    /// The presses in order. Each is its own `pane.send_keys` request.
    public var presses: [ControlKey]
    /// Seconds between two presses.
    public var gap: TimeInterval
    /// Set when a press after the first must wait for the screen (`Arm`); nil when the presses go blind.
    public var arm: Arm?

    public init(presses: [ControlKey], gap: TimeInterval = 0.2, arm: Arm? = nil) { self.presses = presses; self.gap = gap; self.arm = arm }

    /// What the receipt says was pressed, for example "Esc Esc".
    public var label: String { presses.map(\.label).joined(separator: " ") }

    /// What a tooltip or a question says it presses: the label, or for an armed plan the first key and the condition of the next ("Esc, then Esc again only if the screen shows a running turn").
    public var spoken: String {
        guard arm != nil, let first = presses.first else { return label }
        return "\(first.label), then \(first.label) again only if the screen shows a running turn"
    }
}

public enum InterruptTable {
    /// The plan for a harness label as Herdr reports it on the agent (`Agent.harness`), or nil when Conn has no verified key for it (`refusal(for:)` says why).
    public static func plan(forHarness harness: String) -> InterruptPlan? {
        switch normalized(harness) {
        // Single Escape (fm_control_interrupt_key / _repeat). `antigravity_cli` is Herdr's name for the agy adapter.
        case "claude", "codex", "pi", "pi-signed", "omp", "kimi", "cursor", "gemini", "rovo", "agy", "antigravity_cli", "commandcode", "cortex", "kiro":
            return InterruptPlan(presses: [.esc])
        // muse restores the cancelled prompt into its composer as real text: Ctrl+U clears it (fm_control_interrupt_clear_key).
        case "muse":
            return InterruptPlan(presses: [.esc, .ctrlU])
        // Double Escape, sent blind with the 0.2 s gap (fm_control_interrupt_repeat, _press_gap). Firstmate notes it is flaky while a long shell command runs.
        case "opencode":
            return InterruptPlan(presses: [.esc, .esc], gap: 0.2)
        // grok's Escape only moves focus to the scrollback; it cancels on Ctrl+C (fm_control_interrupt_key).
        case "grok":
            return InterruptPlan(presses: [.ctrlC])
        // Devin: a double Escape, the second only after the screen says "esc again to interrupt" (0.5 s apart at the soonest, `fm_control_interrupt_press_gap`).
        case "devin":
            return InterruptPlan(presses: [.esc, .esc], gap: 0.5, arm: .devin)
        default:
            return nil
        }
    }

    /// Why there is no plan for a harness, in words for the person.
    public static func refusal(for harness: String) -> String {
        switch normalized(harness) {
        case "polytoken":
            return "polytoken has no stop key; Firstmate stops it through its own API."
        default:
            let name = harness.trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? "Conn does not know which agent this is, so it has no verified stop key."
                                : "Conn has no verified stop key for \(name.prefix(32))."
        }
    }

    private static func normalized(_ harness: String) -> String { harness.trimmingCharacters(in: .whitespaces).lowercased() }
}
