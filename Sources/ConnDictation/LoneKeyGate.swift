// When a lone Command key is meant for dictation, and when it is the first half of a shortcut (README "Dictation in the reader's text boxes", the key picker).
//
// The right Command key goes down before every Command shortcut (Cmd+C, Cmd+L, a Cmd-click). So its going down is not believed at once: the gate waits `waitSeconds`, and any other
// key, click or modifier in that time means the key was a shortcut's first half, and the gate says nothing at all. A key that goes up inside the wait with nothing else was a tap, and the
// gate says it went down and up together. One that is still down and alone when the wait ends is believed, and the gate says it went down (at the time it really did), so the press machine
// measures the hold from the real down time and the tap and hold rule stays one rule (`PushToTalk.tapSeconds`).
//
// Pure: no clock, no event, no timer. The controller feeds it the events it sees with their own times, schedules one tick at `deadline`, and passes what comes out to the machine.
import Foundation

public enum LoneKeyEvent: Equatable, Sendable {
    /// The key is believed: it went down at this time.
    case down(at: TimeInterval)
    case up(at: TimeInterval)
    /// A key, a click or a modifier came after the key was believed: the press is taken back.
    case interrupted
}

public struct LoneKeyGate: Sendable {
    /// How long the key must be down and alone before it is believed. Shorter than `PushToTalk.tapSeconds` (0.3 s), so a hold is never a tap because of the wait.
    public static let waitSeconds: TimeInterval = 0.25

    private enum State: Equatable {
        case idle
        /// Down at this time, not yet believed.
        case waiting(since: TimeInterval)
        /// Believed: the machine has been told it is down.
        case believed
        /// Something else came: nothing is said about this press, however long it lasts, until the key goes up.
        case shortcut
    }
    private var state = State.idle

    public init() {}

    /// When the controller's one tick matters: the end of the wait of a key that is down and not yet believed. nil: nothing is waiting.
    public var deadline: TimeInterval? {
        if case let .waiting(since) = state { return since + Self.waitSeconds }
        return nil
    }

    public var isWaiting: Bool { deadline != nil }

    /// The right Command key went down. A second down while one is already being judged (the system repeats nothing for a modifier, but a missed up could) is ignored.
    public mutating func keyDown(at: TimeInterval) -> [LoneKeyEvent] {
        guard state == .idle else { return [] }
        state = .waiting(since: at)
        return []
    }

    /// The key went up. Inside the wait with nothing else it was a tap: down and up together, for the machine to time.
    public mutating func keyUp(at: TimeInterval) -> [LoneKeyEvent] {
        defer { state = .idle }
        switch state {
        case let .waiting(since): return [.down(at: since), .up(at: at)]
        case .believed: return [.up(at: at)]
        case .shortcut, .idle: return []
        }
    }

    /// Another key, a click, or another modifier changing, while the key is down.
    public mutating func otherInput(at: TimeInterval) -> [LoneKeyEvent] {
        switch state {
        case .waiting:
            state = .shortcut
            return []
        case .believed:
            state = .shortcut
            return [.interrupted]
        case .shortcut, .idle:
            return []
        }
    }

    /// The tick at `deadline` (or any later look at the clock): a key that is still down and alone is believed.
    public mutating func tick(at now: TimeInterval) -> [LoneKeyEvent] {
        guard case let .waiting(since) = state, now - since >= Self.waitSeconds else { return [] }
        state = .believed
        return [.down(at: since)]
    }

    /// The app lost the keyboard: no up will come.
    public mutating func reset() { state = .idle }
}
