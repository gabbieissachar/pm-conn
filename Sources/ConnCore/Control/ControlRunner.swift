// Sends the presses of one control, each as its own `pane.send_keys` request with the plan's gap between them, and says what that came to. It knows no socket and no
// clock: the caller hands in `send` (the client's `sendKey`), `screen` (a read of the pane's visible text) and `pause`, so a plan is tested without any of them.
//
// What it reports is about delivery only, and only what Conn can know:
//   - every press accepted: `.delivered` (Herdr wrote the bytes; whether the agent did anything is the ledger's question)
//   - the first press refused before anything was written: `.failed`
//   - Herdr gave no confirmed answer, or a later press failed after an earlier one arrived: `.unknown`, because some keys may be in the pane
//   - an armed plan (Devin: `InterruptPlan.Arm`) whose first press did not make the screen show the signal within the wait: `.notRunning`. The first press reached the agent, no
//     later press was sent (a second Escape on an idle Devin opens its revert picker), and nothing is known to have stopped.
// An armed plan also closes a revert picker it finds on the screen afterwards, with one Escape and never Enter, and says `.pickerOpen` if it could not.
// Pane text is untrusted input: the signal and the picker are looked for only in the last rows of the screen (`Arm.rows`), where the harness draws them, so an agent that merely
// quotes them higher up cannot make Conn press a key.
import Foundation

public enum ControlRunner {
    public static func deliver(_ presses: [ControlKey], gap: TimeInterval, arm: InterruptPlan.Arm? = nil, screen: (() throws -> String)? = nil,
                               send: (ControlKey) throws -> Void, pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                               clock: () -> TimeInterval = { Double(monotonicNanos()) / 1e9 }) -> ControlLedger.Delivery {
        var sent = 0
        func fail(_ error: Error) -> ControlLedger.Delivery {
            if let e = error as? HerdrError, case .deliveryUnknown(let why) = e { return .unknown(why) }
            // Refused before any byte of this press was written. If an earlier press arrived the agent has part of the plan.
            return sent == 0 ? .failed("\(error)") : .unknown("\(sent) of \(presses.count) keys arrived, then: \(error)")
        }
        var notArmed = false
        for (i, key) in presses.enumerated() {
            if i > 0 {
                if gap > 0 { pause(gap) }
                if let arm = arm {
                    // The proof, read from the screen, that the first press landed on a running turn. Without a way to read it nothing more is pressed.
                    guard let screen = screen, isArmed(arm, screen: screen, pause: pause, clock: clock) else { notArmed = true; break }
                }
            }
            do { try send(key); sent += 1 } catch { return fail(error) }
        }
        if let arm = arm, !arm.hazards.isEmpty, let screen = screen {
            if gap > 0 { pause(gap) }
            if closeHazard(arm, screen: screen, send: send, pause: pause) { return .pickerOpen }
        }
        return notArmed ? .notRunning : .delivered
    }

    /// The last `rows` non-blank rows of a screen: where Devin draws its signal and its picker. Text higher up is output, not the harness's own state.
    static func bottom(_ text: String, rows: Int) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: true).filter { !$0.allSatisfy(\.isWhitespace) }.suffix(rows).joined(separator: "\n")
    }

    /// Polls the visible screen for the arm's signal until `arm.wait` has passed, by the clock and by the pauses taken: a slow `pane.read` must not stretch the wait past the
    /// seconds the harness draws the signal for. A read that fails counts as not seen.
    private static func isArmed(_ arm: InterruptPlan.Arm, screen: () throws -> String, pause: (TimeInterval) -> Void, clock: () -> TimeInterval) -> Bool {
        let start = clock()
        var waited: TimeInterval = 0
        while true {
            if let text = try? screen(), bottom(text, rows: arm.rows).contains(arm.signal) { return true }
            if waited >= arm.wait || clock() - start >= arm.wait { return false }
            pause(arm.poll)
            waited += arm.poll
        }
    }

    private static func showsHazard(_ arm: InterruptPlan.Arm, _ screen: () throws -> String) -> Bool {
        guard let text = try? screen() else { return false }
        let tail = bottom(text, rows: arm.rows)
        return arm.hazards.contains { tail.contains($0) }
    }

    /// If a surface a mistimed press can open is on the screen, one Escape closes it (never Enter: it would act on the picker's row). True when one is still open, or its Escape
    /// could not be sent.
    private static func closeHazard(_ arm: InterruptPlan.Arm, screen: () throws -> String, send: (ControlKey) throws -> Void, pause: (TimeInterval) -> Void) -> Bool {
        guard showsHazard(arm, screen) else { return false }
        do { try send(.esc) } catch { return true }
        pause(0.3)
        return showsHazard(arm, screen)
    }
}
