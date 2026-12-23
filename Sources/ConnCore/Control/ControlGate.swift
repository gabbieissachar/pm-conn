// The gate in front of every control: the questions asked before a receipt becomes a request. It is a pure function, so each refusal is tested without a socket.
//
// Order matters and is part of the contract:
//   1. The session is on the write allow list (`WritePolicy`, `--write NAME`, `CONN_WRITE_SESSIONS`). The key path is a write, behind the same list as the compose box.
//   2. The agent still exists.
//   3. No other control for that agent is waiting. One at a time: a second Escape on top of a pending one is how a fast idle double press opens a picker, and a second Enter
//      on top of a pending answer lands on whatever the agent asks next. The one exception is a key that only moves the selection (up, down), which waits for nothing and
//      never changes what an answer does, so it may follow a pending answer: that is how a person walks through a prompt that asks again.
//   4. The agent is in the state the operation is for (an interrupt: working; an answer key: blocked, that is, it needs the person) and, for an interrupt, the harness has a
//      verified key (`InterruptTable`). An answer key goes only to an agent that is waiting for one: a key pressed into a working agent's composer is typed text.
// A refusal is a record too (`ControlLedger.refuse`), so the row says why nothing was sent.
import Foundation

public struct ControlRefusal: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

public enum ControlGate {
    /// What a control that passed the gate sends.
    public struct Approved: Equatable, Sendable {
        public let operation: ControlOperation
        public let presses: [ControlKey]
        public let gap: TimeInterval
        /// Set for a harness whose later presses wait for its screen (`InterruptPlan.Arm`).
        public let arm: InterruptPlan.Arm?
        public init(operation: ControlOperation, presses: [ControlKey], gap: TimeInterval, arm: InterruptPlan.Arm? = nil) {
            self.operation = operation; self.presses = presses; self.gap = gap; self.arm = arm
        }
    }

    /// `policy` is the policy of the agent's own machine; `name` is what the refusal calls it (nil: the session's name).
    public static func check(_ operation: ControlOperation, agent: Agent?, session: String, policy: WritePolicy, pending: ControlRecord?, name: String? = nil) -> Result<Approved, ControlRefusal> {
        // An agent of another machine than the policy's is never writable, whatever the session is called.
        let writable = agent.map { policy.allowsWrites(to: $0.id, session: session) } ?? policy.allowsWrites(to: session)
        guard writable else {
            return .failure(ControlRefusal("Sending to \(name ?? session) is off. Turn it on from the status bar to send keys."))
        }
        guard let agent = agent else { return .failure(ControlRefusal("That agent is no longer in the session.")) }
        let navigation: Bool = { if case .key(let k) = operation { return k.isNavigation }; return false }()
        if pending != nil && !navigation {
            return .failure(ControlRefusal("An earlier control for this agent is still waiting for Herdr to report a change."))
        }
        switch operation {
        case .key(let key):
            guard ControlKey.answerStrip.contains(key) else {
                return .failure(ControlRefusal("\(key.label) is not one of the answer keys."))
            }
            guard agent.state == .blocked else {
                return .failure(ControlRefusal("This agent is \(agent.state.label), not waiting on you: the answer keys are for an agent that needs you."))
            }
            return .success(Approved(operation: operation, presses: [key], gap: 0))
        case .interrupt:
            guard agent.state == .working else {
                return .failure(ControlRefusal("This agent is \(agent.state.label), not working: there is nothing to stop."))
            }
            guard let plan = InterruptTable.plan(forHarness: agent.harness) else {
                return .failure(ControlRefusal(InterruptTable.refusal(for: agent.harness)))
            }
            return .success(Approved(operation: operation, presses: plan.presses, gap: plan.gap, arm: plan.arm))
        }
    }
}
