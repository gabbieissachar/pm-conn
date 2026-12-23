// The control record: one receipt for every control Conn sends to an agent (README "Stopping an agent"), made before anything is sent.
//
// What it says about one control, by name (P1): an operation id, the target session and pane, the time it was submitted, a pending
// state, an authoritative result, a timeout and an unresolved state. Delivery is not the result. Herdr answering "ok" to `pane.send_keys` means the bytes were written,
// not that the agent did anything with them; the authoritative result is Herdr's own report of the agent's state moving away from the one it had when the control
// was submitted (the same `agent_status` the sidebar draws). A control with no such report by its deadline is **unresolved**, which is not a failure: the keys were
// delivered or may have been, and Conn does not know what they did. An unresolved receipt stays until the person dismisses it, the next control for that agent
// replaces it, or Herdr's state does move later (then it resolves, marked late).
//
// This file is the rule, with no view and no clock of its own: the app passes `now`, so every timing is tested on a hand-moved clock. A receipt that still says something (a control that was
// waiting, or ended unresolved, and was not dismissed) is kept across a relaunch (`saved`, `restored`, `ControlReceiptStore`); Herdr's state is still the truth.
import Foundation

/// What was asked of one agent.
public enum ControlOperation: Equatable, Sendable, Codable {
    /// Stop the agent's running turn with its harness's own key (`InterruptTable`).
    case interrupt
    /// One key from the answer strip, for an agent that needs the captain (`ControlKey.answerStrip`).
    case key(ControlKey)

    /// What the receipt calls it while it waits ("Stopping"), and what it says the agent did when the control worked ("stopped").
    public var progressive: String {
        switch self {
        case .interrupt: return "Stopping"
        case .key(let k): return k.isNavigation ? "Sending" : "Answering"
        }
    }

    public var resultWord: String {
        switch self {
        case .interrupt: return "stopped"
        case .key: return "answered"
        }
    }

    /// "Esc sent. Waiting for the agent to stop."
    public var waiting: String {
        switch self {
        case .interrupt: return "Waiting for the agent to stop."
        case .key: return "Waiting for the agent to move on."
        }
    }

    /// Seconds a control may wait for Herdr's state to move. A stop can take a while (Herdr's screen detection and the 150 ms event coalescing take a second or two, and a
    /// harness that cancels slowly, OpenCode's double Escape or a long shell command, takes longer); an answer that works moves the agent on at once, and a prompt that asks
    /// again leaves it blocked, so the strip must not stay locked for long. (A key that only moves the selection is final once Herdr has taken it; its 8 seconds only
    /// bound the wait for Herdr's answer to the send.)
    public var timeout: TimeInterval {
        switch self {
        case .interrupt: return 20
        case .key: return 8
        }
    }

    /// Whether Herdr's state is expected to move: a selection key leaves nothing to wait for, and is final once delivered.
    public var expectsStateChange: Bool {
        switch self {
        case .interrupt: return true
        case .key(let k): return !k.isNavigation
        }
    }
}

/// Why a control ended unresolved.
public enum UnresolvedReason: Equatable, Sendable, Codable {
    /// The keys were delivered and Herdr's state for the agent did not change before the deadline.
    case stateUnchanged(AgentState)
    /// Herdr did not confirm the send (no reply, a closed connection): the keys may or may not have arrived. `why` is Herdr's or the socket's own wording.
    case deliveryUnknown(String)
    /// The agent is no longer in the session.
    case agentGone
    /// Herdr was not reachable at the deadline, so the agent's state could not be read.
    case linkDown
    /// An armed plan (Devin): the first press was delivered, but the screen never showed a running turn within the wait, so no later press was sent. Nothing is known to have stopped.
    case noRunningTurn
    /// An armed plan (Devin) found its revert picker open on the screen after the presses and could not close it, or could not tell: Enter there reverts file changes.
    case pickerOpen
    /// Conn was closed while this control was waiting. `delivered` is whether Herdr had accepted the keys by then (otherwise they may or may not have arrived). Never resolved late:
    /// the agent's state may have moved for any reason in the time Conn was closed.
    case relaunched(delivered: Bool)
}

public struct ControlRecord: Identifiable, Equatable, Sendable, Codable {
    /// The state change Herdr reported: the authoritative result.
    public struct Observation: Equatable, Sendable, Codable {
        public var from: AgentState
        public var to: AgentState
        public var at: Date
        public init(from: AgentState, to: AgentState, at: Date) { self.from = from; self.to = to; self.at = at }
    }

    public enum Status: Equatable, Sendable, Codable {
        /// Made, nothing confirmed yet: the request is on its way (or about to be).
        case submitted
        /// Herdr accepted every key. Still pending: delivery is not a result.
        case delivered(at: Date)
        /// Herdr accepted a key that only moves the selection (up, down): there is no state change to wait for, so this is final. Not a result: Conn does not claim it did anything.
        case sent(at: Date)
        case resolved(Observation)
        case unresolved(UnresolvedReason, at: Date)
        /// Herdr or the socket refused before anything was written: nothing reached the agent.
        case failed(String, at: Date)
        /// Conn's own gate refused: no request was ever made.
        case refused(String)

        public var isPending: Bool {
            switch self {
            case .submitted, .delivered: return true
            default: return false
            }
        }
    }

    /// The operation id.
    public let id: String
    public let operation: ControlOperation
    /// The target: Herdr session and the agent (machine and pane), with the agent's name and harness as they were when the control was submitted.
    public let session: String
    public let agent: AgentRef
    public let agentName: String
    public let harness: String
    /// What else identifies the agent, for a receipt restored after a relaunch (`observe`): the harness's own session id and its working folder, when Herdr gave them. A pane id and
    /// a name are not enough: the name is often only a tab number.
    public let agentSessionID: String?
    public let agentCwd: String?
    /// The agent's state when the control was submitted: the baseline a state change is measured against.
    public let stateAtSubmit: AgentState
    /// The keys that go (or went) to the pane, in order.
    public let presses: [ControlKey]
    public let submittedAt: Date
    /// The timeout: with no authoritative result by then the control is unresolved (`ControlOperation.timeout`, or the ledger's override).
    public let deadline: Date
    public internal(set) var status: Status
    /// When the status became final (a result, unresolved, failed or refused); nil while pending.
    public internal(set) var finishedAt: Date?
    public internal(set) var dismissed = false

    public var isPending: Bool { status.isPending }
}

public struct ControlLedger: Equatable, Sendable {
    /// Seconds a control may wait for Herdr's state to move. Herdr's screen detection and the 150 ms event coalescing in `HerdrStore` take a second or two; a harness
    /// that cancels slowly (OpenCode's double Escape, a long shell command) can take longer.
    public static let defaultTimeout: TimeInterval = ControlOperation.interrupt.timeout
    /// How long a finished receipt (resolved, failed or refused) stays on its row. An unresolved one stays until dismissed.
    public static let showFinished: TimeInterval = 8
    /// How long after its deadline a state change still resolves an unresolved control, marked late.
    public static let lateWindow: TimeInterval = 300
    public static let capacity = 60

    /// A timeout every new control gets instead of its operation's own. A check shortens it; nothing else sets it.
    public var timeout: TimeInterval?
    public private(set) var records: [ControlRecord] = []
    /// The state of every agent in the last snapshot: what `delivered` compares against when the state moved before Herdr's answer to the send arrived.
    private var states: [AgentRef: AgentState] = [:]
    private var sawSnapshot = false
    /// Ids of receipts restored from an earlier run that no live snapshot has checked yet.
    private var unverified: Set<String> = []
    /// Ids of receipts that came back from an earlier run: they are never resolved late.
    private var restoredIDs: Set<String> = []

    public init(timeout: TimeInterval? = nil) { self.timeout = timeout }

    public static func newID() -> String { "ctl-" + String(UUID().uuidString.prefix(8)).lowercased() }

    // MARK: making and finishing a control

    /// The receipt, made before the request. `agent` is the agent as the sidebar shows it now.
    @discardableResult
    public mutating func begin(_ operation: ControlOperation, agent: Agent, session: String, presses: [ControlKey], now: Date, id: String = ControlLedger.newID()) -> ControlRecord {
        let r = ControlRecord(id: id, operation: operation, session: session, agent: agent.id, agentName: agent.name, harness: agent.harness, agentSessionID: agent.sessionID, agentCwd: agent.cwd.isEmpty ? nil : agent.cwd,
                              stateAtSubmit: agent.state, presses: presses, submittedAt: now, deadline: now.addingTimeInterval(timeout ?? operation.timeout), status: .submitted)
        records.append(r)
        trim()
        return r
    }

    /// A control Conn's own gate refused, kept so the row can say why. Final at once.
    @discardableResult
    public mutating func refuse(_ operation: ControlOperation, agent: Agent, session: String, reason: String, now: Date, id: String = ControlLedger.newID()) -> ControlRecord {
        var r = ControlRecord(id: id, operation: operation, session: session, agent: agent.id, agentName: agent.name, harness: agent.harness, agentSessionID: agent.sessionID, agentCwd: agent.cwd.isEmpty ? nil : agent.cwd,
                              stateAtSubmit: agent.state, presses: [], submittedAt: now, deadline: now, status: .refused(reason))
        r.finishedAt = now
        records.append(r)
        trim()
        return r
    }

    /// What the delivery of a control's keys came to.
    public enum Delivery: Equatable, Sendable {
        case delivered
        /// Nothing reached the agent (Herdr or the socket refused before writing).
        case failed(String)
        /// Herdr did not confirm: the keys may or may not have arrived.
        case unknown(String)
        /// An armed plan sent its first press and the screen never showed a running turn, so it sent no more (`ControlRunner`).
        case notRunning
        /// An armed plan left a surface open that can change files (Devin's revert picker) and its Escape did not close it, or could not be sent.
        case pickerOpen
    }

    public mutating func finishDelivery(_ id: String, _ delivery: Delivery, now: Date) {
        guard let i = index(id), records[i].status == .submitted else { return }
        switch delivery {
        case .delivered:
            if !records[i].operation.expectsStateChange {
                records[i].status = .sent(at: now); records[i].finishedAt = now
                break
            }
            records[i].status = .delivered(at: now)
            // Herdr's state may have moved before its answer to the send reached us.
            if let state = states[records[i].agent], state != records[i].stateAtSubmit { resolve(i, to: state, now: now) }
        case .failed(let why):
            records[i].status = .failed(why, at: now); records[i].finishedAt = now
        case .unknown(let why):
            records[i].status = .unresolved(.deliveryUnknown(why), at: now); records[i].finishedAt = now
        case .notRunning:
            records[i].status = .unresolved(.noRunningTurn, at: now); records[i].finishedAt = now
        case .pickerOpen:
            records[i].status = .unresolved(.pickerOpen, at: now); records[i].finishedAt = now
        }
    }

    // MARK: Herdr's state

    /// Tell the ledger what Herdr reports now (the snapshot the sidebar shows). A delivered control whose agent moved away from its state at submit is resolved: that
    /// is the authoritative result. An unresolved control that moves late is resolved too, within `lateWindow`.
    /// `isLive` is whether `snapshot` is Herdr's real answer (not the empty one before the first read): only then can a receipt restored from an earlier run be checked against the agents.
    public mutating func observe(_ snapshot: Snapshot, now: Date, isLive: Bool = true) { observe(snapshot.agents, now: now, isLive: isLive) }

    /// The same for the agents of every machine at once (an `Agent` carries its machine). `isLive` as for `observe(_:now:isLive:)`, for all machines together.
    public mutating func observe(_ agents: [Agent], now: Date, isLive: Bool = true) {
        states = Dictionary(agents.map { ($0.id, $0.state) }, uniquingKeysWith: { _, last in last })
        sawSnapshot = true
        if isLive && !unverified.isEmpty {
            // A restored receipt belongs to the agent that had that pane id. Herdr can hand a pane id to another agent after a restart: hide the receipt unless the agent is the same
            // one. Name and harness must match, and so must the harness's session id and the working folder wherever both sides have one; and a name that is only a tab number
            // ("1", Herdr's default label) says nothing, so then only a matching session id keeps the receipt.
            for i in records.indices where unverified.contains(records[i].id) {
                if let a = agents.first(where: { $0.id == records[i].agent }), Self.sameAgent(records[i], a) { continue }
                records[i].dismissed = true
            }
            unverified.removeAll()
        }
        for i in records.indices {
            let r = records[i]
            switch r.status {
            case .delivered:
                if let s = states[r.agent] { if s != r.stateAtSubmit { resolve(i, to: s, now: now) } }
                else { records[i].status = .unresolved(.agentGone, at: now); records[i].finishedAt = now }
            case .unresolved(let why, let at):
                switch why {
                case .stateUnchanged, .linkDown:
                    // Not for a receipt that came back from an earlier run: the agent's state may have moved for any reason while Conn was closed.
                    if !restoredIDs.contains(r.id), now.timeIntervalSince(at) <= Self.lateWindow, let s = states[r.agent], s != r.stateAtSubmit { resolve(i, to: s, now: now) }
                case .deliveryUnknown, .agentGone, .noRunningTurn, .relaunched, .pickerOpen: break
                }
            default: break
            }
        }
    }

    /// Time passes: a control still pending at its deadline is unresolved. `down` names the machines that were not being read then.
    public mutating func advance(now: Date, down: Set<MachineID> = []) {
        for i in records.indices where records[i].status.isPending && now >= records[i].deadline {
            let r = records[i]
            let reason: UnresolvedReason
            switch r.status {
            case .submitted: reason = .deliveryUnknown("Herdr did not answer the send within \(Int(r.deadline.timeIntervalSince(r.submittedAt).rounded())) seconds")
            default: reason = !down.contains(r.agent.machine) ? .stateUnchanged(states[r.agent] ?? r.stateAtSubmit) : .linkDown
            }
            records[i].status = .unresolved(reason, at: now)
            records[i].finishedAt = now
        }
    }

    /// The earliest deadline among the pending controls: the app needs a tick then (and a once-a-second tick while one waits is how the receipt counts down).
    public var nextDeadline: Date? { records.filter { $0.status.isPending }.map(\.deadline).min() }
    public var hasPending: Bool { records.contains { $0.status.isPending } }

    // MARK: what a row shows

    /// The control still waiting for this pane, if any. One control at a time per agent (`ControlGate`).
    public func pending(for ref: AgentRef) -> ControlRecord? { records.last { $0.agent == ref && $0.status.isPending } }

    /// The receipt a row or a header shows for this pane: the control still waiting if there is one (a refusal made meanwhile does not hide it), else the newest one that
    /// is unresolved (until dismissed) or finished within `showFinished`.
    public func latest(for ref: AgentRef, now: Date) -> ControlRecord? {
        if let p = pending(for: ref) { return p }
        return records.last { r in
            guard r.agent == ref, !r.dismissed else { return false }
            switch r.status {
            case .unresolved: return true
            case .resolved, .failed, .refused, .sent: return r.finishedAt.map { now.timeIntervalSince($0) <= Self.showFinished } ?? true
            case .submitted, .delivered: return true
            }
        }
    }

    public func record(_ id: String) -> ControlRecord? { records.first { $0.id == id } }

    /// Whether any receipt (shown or not) exists for this pane: a row only pays for a receipt view when there is something it might show.
    public func hasRecords(for ref: AgentRef) -> Bool { records.contains { $0.agent == ref && !$0.dismissed } }

    public mutating func dismiss(_ id: String) { if let i = index(id) { records[i].dismissed = true } }

    // MARK: across a relaunch

    /// What is kept between runs: one Herdr session's receipts that still say something, a control that was waiting or ended unresolved and was not dismissed. A finished one
    /// (resolved, sent, refused, failed) is gone from its row within seconds, so it is not kept.
    public struct Saved: Codable, Equatable, Sendable {
        public var version = 1
        public var records: [ControlRecord] = []
        public init(records: [ControlRecord] = []) { self.records = records }
    }

    /// How old a receipt may be, from the time it was made, and still come back.
    public static let restoreWindow: TimeInterval = 24 * 3600

    public func saved(session: String) -> Saved {
        Saved(records: records.filter { r in
            guard r.session == session, !r.dismissed else { return false }
            if case .unresolved = r.status { return true }
            return r.status.isPending
        })
    }

    /// The ledger of a new run from what the last one saved. A control that was waiting comes back unresolved ("Conn was closed before Herdr answered"), never as a result: Conn
    /// did not see what the agent did meanwhile. A receipt for a pane that, once Herdr is read, is gone or is another agent is hidden (`observe`).
    public static func restored(_ saved: Saved, session: String, now: Date, timeout: TimeInterval? = nil) -> ControlLedger {
        var l = ControlLedger(timeout: timeout)
        guard saved.version == 1 else { return l }
        for var r in saved.records where r.session == session && !r.dismissed && now.timeIntervalSince(r.submittedAt) <= restoreWindow {
            switch r.status {
            case .submitted: r.status = .unresolved(.relaunched(delivered: false), at: now); r.finishedAt = now
            case .delivered: r.status = .unresolved(.relaunched(delivered: true), at: now); r.finishedAt = now
            case .unresolved: break
            default: continue
            }
            l.records.append(r)
            l.unverified.insert(r.id)
            l.restoredIDs.insert(r.id)
        }
        return l
    }

    private static func sameAgent(_ r: ControlRecord, _ a: Agent) -> Bool {
        guard a.name == r.agentName, a.harness == r.harness else { return false }
        if let was = r.agentSessionID, let now = a.sessionID, was != now { return false }
        if let was = r.agentCwd, !a.cwd.isEmpty, was != a.cwd { return false }
        let bareNumber = r.agentName.isEmpty || r.agentName.allSatisfy(\.isNumber)
        if bareNumber { return r.agentSessionID != nil && r.agentSessionID == a.sessionID }
        return true
    }

    public mutating func forget(machine: MachineID) {
        records.removeAll { $0.agent.machine == machine }
        states = states.filter { $0.key.machine != machine }
    }

    // MARK: private

    private func index(_ id: String) -> Int? { records.firstIndex { $0.id == id } }

    private mutating func resolve(_ i: Int, to state: AgentState, now: Date) {
        records[i].status = .resolved(.init(from: records[i].stateAtSubmit, to: state, at: now))
        records[i].finishedAt = now
    }

    private mutating func trim() {
        guard records.count > Self.capacity else { return }
        var extra = records.count - Self.capacity
        records.removeAll { r in
            guard extra > 0, !r.status.isPending else { return false }
            extra -= 1
            return true
        }
    }
}
