import Foundation
import ConnCore

/// Fixture launches keep the sleep check and toggle entirely in memory.
actor FixtureSleepDisabledRunner: SleepDisabledCommandRunning {
    private var disabled = false
    /// Every change asked for, in order, so a check can see that a click reached the (stand-in) privileged call and with which target.
    private var requests: [Bool] = []

    func recordedRequests() -> [Bool] { requests }

    func readPowerSettings() async -> SleepDisabledReadResult {
        .success("SleepDisabled \(disabled ? "1" : "0")")
    }

    func setSleepDisabled(_ disabled: Bool) async -> SleepDisabledSetResult {
        requests.append(disabled)
        self.disabled = disabled
        return .succeeded(via: .touchID)
    }

    /// The stand-in reports the Touch ID way so the checks can read it; it never reads the real `/etc/pam.d/sudo_local`.
    func changeRoute() async -> SleepChangeRoute { .touchID }
}

extension AppModel {
    /// A click on the bottom bar's Sleep item. It goes straight to the system approval (Touch ID through sudo, or the administrator
    /// password prompt) with no dialog of Conn's own first; the tooltip says what a click does. Nothing happens while the state is
    /// unknown or a change is already under way.
    func toggleSleep() {
        guard let target = sleep.clickTarget else { return }
        Task { [weak self] in
            guard let self else { return }
            await sleep.set(disabled: target)
            if sleep.feedback == "Sleep: unchanged (prompt cancelled)" {
                toast("Sleep setting unchanged", detail: "The administrator prompt was cancelled.")
            } else if sleep.feedback == "Sleep: change failed" {
                toast("Sleep setting did not change", detail: sleep.tooltip)
            }
        }
    }
}
