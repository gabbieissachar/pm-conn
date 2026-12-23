// What the reader says about another machine's conversation (multi-machine slice X1): its machine's name, whether that machine answers, and why
// what would act on it is off. The reader reads such a conversation and never acts on it (acting is slice X2; the reader page can). The words for
// a machine and its state follow the page's `prototype/machines.js`. Pure functions of the index's `machines` block, so the unit tests run them
// without a view. Foundation only: macOS and iOS.
import Foundation

public enum FarRules {
    /// The block's entry for a linked machine, or nil when it names none.
    static func status(of machine: String, in machines: [MachineStatus]) -> MachineStatus? { machines.first { $0.id == machine && !$0.isSelf } }

    /// The machine's name as its node gives it, else its id.
    public static func label(of machine: String, in machines: [MachineStatus]) -> String { status(of: machine, in: machines)?.label ?? machine }

    /// Whether the machine answers now. This machine does, and so does one the block does not name: nothing is greyed for what is not known.
    public static func isUp(_ machine: String?, in machines: [MachineStatus]) -> Bool {
        guard let machine, let m = status(of: machine, in: machines) else { return true }
        return m.status == .up
    }

    /// "lab-1 is not reachable since 14:02" or "lab-1 needs an update"; nil while it answers.
    public static func trouble(_ machine: String, in machines: [MachineStatus], timeZone: TimeZone = .current) -> String? {
        guard let m = status(of: machine, in: machines), m.status != .up else { return nil }
        if m.status == .needsUpdate { return "\(m.label) needs an update" }
        return "\(m.label) is not reachable" + since(m, timeZone: timeZone)
    }

    private static func since(_ m: MachineStatus, timeZone: TimeZone) -> String {
        m.since.flatMap { $0 == 0 ? nil : " since \(MachineLine.clock($0, timeZone: timeZone))" } ?? ""
    }

    /// What a picker row says in place of the agent's state for a conversation whose machine does not answer: what it was is not known now.
    public static func unknownWords(_ machine: String, in machines: [MachineStatus], timeZone: TimeZone = .current) -> String? {
        guard let m = status(of: machine, in: machines), m.status != .up else { return nil }
        return "unknown" + since(m, timeZone: timeZone)
    }

    /// The page's word for the agent state that machine last gave (`PANE_STATES` in the page); nil when it gave none.
    public static func stateWord(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        switch raw {
        case "working": return "Working"
        case "blocked": return "Waiting for you"
        case "done": return "Done"
        case "idle": return "Idle"
        default: return "Unknown"
        }
    }

    /// The one line in the message bar's place.
    public static func barLine(_ machine: String, in machines: [MachineStatus], timeZone: TimeZone = .current) -> String {
        if let why = trouble(machine, in: machines, timeZone: timeZone) { return "Read only: \(why). Nothing is queued for it." }
        return "Read only: this conversation is on \(label(of: machine, in: machines)). Send from the web reader page."
    }

    /// Why the star is off.
    public static func starReason(_ machine: String, in machines: [MachineStatus]) -> String {
        "\(label(of: machine, in: machines)) keeps the stars of its own conversations. Change them on the web reader page."
    }

    /// The header chip's tooltip.
    public static func chipHelp(_ machine: String, in machines: [MachineStatus], timeZone: TimeZone = .current) -> String {
        if let why = trouble(machine, in: machines, timeZone: timeZone) { return "This conversation is on \(label(of: machine, in: machines)). \(why)." }
        return "This conversation is on \(label(of: machine, in: machines))."
    }
}
