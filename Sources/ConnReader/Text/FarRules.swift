// What the reader says about another machine's conversation (multi-machine slices X1 and X2): its machine's name, whether that machine answers, why
// what would act on it is off, and which turn buttons it has. The message bar sends to it (`MessageBarModel`); the star and the marks change what that
// machine keeps (`MarksModel`, `toggleStar`); the answer sheet does not act on it yet. The words for a machine, its state and why it cannot take a
// change or a Send follow the page's `prototype/machines.js` and `renderDock`, with "this page" said as "this reader". Pure functions of the index's `machines` block and the list's entry, so the unit tests run them without a view.
// Foundation only: macOS and iOS.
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

    /// The machine answers and its node can do this (the page's `can`). A machine the block does not name can do nothing.
    public static func can(_ cap: String, _ machine: String, in machines: [MachineStatus]) -> Bool {
        guard let m = status(of: machine, in: machines) else { return false }
        return m.status == .up && m.caps.contains(cap)
    }

    /// Why that machine cannot take a Send now (the page's `sendReason`), or nil. Nothing is queued for a machine that does not answer.
    public static func sendReason(_ machine: String, in machines: [MachineStatus], timeZone: TimeZone = .current) -> String? {
        guard let m = status(of: machine, in: machines) else { return "This session runs on \(machine), which this reader does not list. Copy still works." }
        if m.status == .needsUpdate { return "\(m.label) needs an update before it can take a Send from here. Copy still works." }
        if m.status != .up { return "\(m.label) is not reachable\(since(m, timeZone: timeZone)): Send is off, nothing is queued." }
        return can("send", machine, in: machines) ? nil : "\(m.label)'s copy of the node is older than this one and cannot take a Send yet: copy it again. Copy still works."
    }

    /// Why that machine cannot take a photo although it takes words, or nil.
    public static func uploadReason(_ machine: String, in machines: [MachineStatus]) -> String? {
        guard can("send", machine, in: machines), !can("upload", machine, in: machines) else { return nil }
        return "\(label(of: machine, in: machines))'s copy of the node is older than this one and cannot take photos yet: copy it again."
    }

    /// Why Send is off for that conversation's pane, as its machine last listed it (the page's `renderDock` for another machine's session), or nil.
    /// That node checks the pane again when it types. `askOpen`: its permission ask has a card on screen here.
    public static func paneReason(_ entry: LiveIndex.Entry, machine: String, in machines: [MachineStatus], askOpen: Bool) -> String? {
        guard let pane = entry.pane, entry.paneLive else { return "No live Herdr pane of \(label(of: machine, in: machines)) runs this session. Copy still works." }
        if entry.paneStatus == "blocked" { return SendNames.askBlockedReason(pane, open: askOpen) }
        return SendNames.refusal(state: entry.paneStatus ?? "unknown", name: pane)
    }

    /// The answer sheet's line for another machine's conversation, which it does not send to yet.
    public static func sheetLine(_ machine: String, in machines: [MachineStatus], timeZone: TimeZone = .current) -> String {
        if let why = trouble(machine, in: machines, timeZone: timeZone) { return "\(why). Nothing is queued for it." }
        return "The answer sheet of a conversation on \(label(of: machine, in: machines)) is sent from the web reader page."
    }

    /// Why a star, a pin or a hidden part kept on `machine` cannot change now (the page's `keptReason`), or nil: what this Mac keeps (`machine` nil)
    /// always can. `what` is "a star", "a pin" or "what is hidden"; `cap` is what that node must be able to keep. Nothing is queued for later.
    public static func keptReason(_ machine: String?, _ what: String, cap: String = "kept", in machines: [MachineStatus], timeZone: TimeZone = .current) -> String? {
        guard let machine else { return nil }
        let name = label(of: machine, in: machines)
        guard let m = status(of: machine, in: machines), m.status != .needsUpdate else { return "\(name) needs an update before \(what) can change there." }
        if m.status != .up { return "\(name) is not reachable\(since(m, timeZone: timeZone)), so \(what) cannot change now." }
        return can(cap, machine, in: machines) ? nil : "\(name)'s copy of the node is older than this one and cannot keep \(what) yet: copy it again."
    }

    /// The buttons a turn of another machine may carry: its Pin and Hide are kept on that machine, the queue on this Mac, and Reply only writes
    /// into the bar. Every other button acts on this Mac, so one added later stays off such a turn until it is named here.
    static let turnButtons = Set(MarkButtons.names + ["reply"])

    /// The header chip's tooltip.
    public static func chipHelp(_ machine: String, in machines: [MachineStatus], timeZone: TimeZone = .current) -> String {
        if let why = trouble(machine, in: machines, timeZone: timeZone) { return "This conversation is on \(label(of: machine, in: machines)). \(why)." }
        return "This conversation is on \(label(of: machine, in: machines))."
    }
}
