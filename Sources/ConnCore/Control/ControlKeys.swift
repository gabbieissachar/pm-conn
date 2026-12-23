// The keys Conn may press in an agent's pane. This is the allow list of the key path (`pane.send_keys`), and it sits in front of
// the request: a name that is not one of these never becomes a request, whatever the caller was told.
//
// The names are Herdr's own logical key names, the ones `herdr pane send-keys` takes (`esc` is the canonical Escape, `ctrl+c` the
// interrupt chord). Herdr validates every key before it writes any byte, so a wrong name fails as a whole and nothing arrives.
import Foundation

public enum ControlKey: String, CaseIterable, Sendable, Codable {
    case up, down, enter, esc
    case one = "1", two = "2", three = "3"
    case y, n
    case ctrlC = "ctrl+c"
    /// Only inside an interrupt plan (a harness that restores the cancelled prompt into its composer: see `InterruptTable`); never a key the person is offered.
    case ctrlU = "ctrl+u"

    /// Herdr's name for the key, as it goes into `pane.send_keys`.
    public var herdrName: String { rawValue }

    /// The names the request path accepts, for a refusal message.
    public static var allowedNames: [String] { allCases.map(\.herdrName) }

    public static func parse(_ name: String) -> ControlKey? { ControlKey(rawValue: name) }

    /// The reason a request for these key names is refused before it exists, or nil when every name is on the list and the request is one press.
    /// One press per request on purpose: a sequence (two Escapes, an Escape then a clear) is a plan the caller times with a gap between presses, and every press
    /// passes this check on its own.
    public static func refusal(for names: [String]) -> String? {
        if names.isEmpty { return "No key to send." }
        if names.count != 1 { return "One key at a time: \(names.count) were given." }
        guard parse(names[0]) != nil else {
            return "The key \"\(names[0].prefix(24))\" is not one Conn sends (\(allowedNames.joined(separator: ", ")))."
        }
        return nil
    }

    /// The keys the answer strip offers for an agent that is blocked (A9 of the pane-strategy report): move the selection, confirm, cancel, the numbered answers, yes and no,
    /// and the interrupt chord. `ctrl+u` is not among them.
    public static let answerStrip: [ControlKey] = [.up, .down, .enter, .esc, .ctrlC, .one, .two, .three, .y, .n]

    /// A key that only moves the selection on the agent's screen: Herdr reports no state change for it, so it has no result to wait for.
    public var isNavigation: Bool { self == .up || self == .down }

    /// What a button or a receipt calls the key.
    public var label: String {
        switch self {
        case .up: return "\u{2191}"
        case .down: return "\u{2193}"
        case .enter: return "Enter"
        case .esc: return "Esc"
        case .one, .two, .three: return rawValue
        case .y: return "Y"
        case .n: return "N"
        case .ctrlC: return "Ctrl+C"
        case .ctrlU: return "Ctrl+U"
        }
    }
}
