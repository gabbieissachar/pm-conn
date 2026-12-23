import Testing
import Foundation
import ConnCore

/// Everything here runs stand-in scripts in a temporary folder. No test runs the real `sudo`, `pmset -a` or `osascript`,
/// and none adds or reads a sudo rule: the runner is always built with the stand-ins' paths.
private struct SleepRig {
    let dir: URL
    let log: URL
    var runner: SystemSleepDisabledRunner

    /// `sudoLocal` is the text of a stand-in `/etc/pam.d/sudo_local` (nil: no such file).
    /// `sudoBody` and `osascriptBody` are shell lines that run after the stand-in has logged how it was called.
    /// The limits are roomy: a stand-in that should finish returns the moment its process exits, and the whole suite runs at once on a machine that may be busy (a full run saw the
    /// exit of a one-line script reach the runner more than 5 s late), so a tight limit failed for a slow machine and not for a bug. The tests of the limits themselves pass short ones.
    init(sudoLocal: String?, sudoBody: String = "exit 0", osascriptBody: String = "exit 0",
         timeout: TimeInterval = 60, touchIDTimeout: TimeInterval = 60, promptTimeout: TimeInterval = 60) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("conn-sleep-rig-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = dir.appendingPathComponent("calls.log")

        func script(_ name: String, _ body: String) throws -> URL {
            let url = dir.appendingPathComponent(name)
            // Only sudo reports SUDO_ASKPASS: the other stand-in inherits this test process's own environment.
            let askpass = name == "sudo" ? "printf ' askpass=%s' \"${SUDO_ASKPASS-unset}\";" : ""
            let text = """
            #!/bin/sh
            { printf '%s' '\(name)'; for a in "$@"; do printf ' [%s]' "$a"; done; \(askpass) printf '\\n'; } >> '\(log.path)'
            \(body)

            """
            try text.write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }
        let sudo = try script("sudo", sudoBody)
        let osascript = try script("osascript", osascriptBody)
        let sudoLocalURL = dir.appendingPathComponent("sudo_local")
        if let sudoLocal { try sudoLocal.write(to: sudoLocalURL, atomically: true, encoding: .utf8) }

        let runner = SystemSleepDisabledRunner(
            pmset: URL(fileURLWithPath: "/nonexistent/conn-test/pmset"), osascript: osascript, sudo: sudo, sudoLocal: sudoLocalURL,
            timeout: timeout, touchIDTimeout: touchIDTimeout, promptTimeout: promptTimeout,
            // The person's shell may export SUDO_ASKPASS; it must not reach sudo.
            environment: ["PATH": "/usr/bin:/bin", "SUDO_ASKPASS": "/nonexistent/conn-test/askpass"])
        precondition(runner.sudo.path.hasPrefix(dir.path) && runner.osascript.path.hasPrefix(dir.path), "the rig must never point at the real sudo or osascript")
        self.dir = dir
        self.log = log
        self.runner = runner
    }

    /// One line per stand-in call, in order.
    var calls: [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    func remove() { try? FileManager.default.removeItem(at: dir) }
}

private let touchIDOn = "auth       sufficient     pam_tid.so\n"
private let touchIDOff = "# Managed by Nix Darwin\n"
private let promptCancelled = "echo 'execution error: User canceled. (-128)' >&2; exit 1"

@Suite("SleepTouchID") struct SleepTouchIDTests {
    // MARK: reading /etc/pam.d/sudo_local

    @Test func theLineNixDarwinWritesTurnsTouchIDOn() {
        let nix = """
        # Managed by Nix Darwin
        auth       optional       /nix/store/abc123-pam-reattach-1.0/lib/pam/pam_reattach.so ignore_ssh
        auth       sufficient     pam_tid.so
        """
        #expect(TouchIDForSudo.route(forSudoLocal: nix) == .touchID)
    }

    @Test func noFileAnEmptyFileACommentAndTheWrongControlOrModuleLeaveItOff() {
        #expect(TouchIDForSudo.route(forSudoLocal: nil) == .password)
        #expect(TouchIDForSudo.route(forSudoLocal: "") == .password)
        for text in ["#auth sufficient pam_tid.so",
                     "   # auth sufficient pam_tid.so",
                     "auth optional pam_tid.so",
                     "auth required pam_tid.so",
                     "auth requisite pam_tid.so",
                     "auth sufficient pam_smartcard.so",
                     "account sufficient pam_tid.so",
                     "auth sufficient pam_tid_not.so",
                     "sufficient pam_tid.so"] {
            #expect(TouchIDForSudo.route(forSudoLocal: text) == .password, "\(text)")
        }
    }

    @Test func aPathAVersionSuffixATrailingCommentAndABracketControlThatEndsTheCheckAllCount() {
        for text in ["auth sufficient /usr/lib/pam/pam_tid.so.2",
                     "auth\tsufficient\tpam_tid.so # Touch ID",
                     "auth [success=done default=ignore] pam_tid.so",
                     "auth [default=ignore success=ok] /usr/lib/pam/pam_tid.so.2"] {
            #expect(TouchIDForSudo.route(forSudoLocal: text) == .touchID, "\(text)")
        }
        // A bracket control that only skips a module does not make Touch ID enough.
        #expect(TouchIDForSudo.route(forSudoLocal: "auth [success=1 default=ignore] pam_tid.so") == .password)
    }

    @Test func theRunnerReadsTheRouteFromTheFileItIsGivenAndOnlyReadsIt() async throws {
        let on = try SleepRig(sudoLocal: touchIDOn)
        let off = try SleepRig(sudoLocal: touchIDOff)
        let missing = try SleepRig(sudoLocal: nil)
        defer { on.remove(); off.remove(); missing.remove() }
        #expect(await on.runner.changeRoute() == .touchID)
        #expect(await off.runner.changeRoute() == .password)
        #expect(await missing.runner.changeRoute() == .password)
        #expect(on.calls.isEmpty && off.calls.isEmpty && missing.calls.isEmpty, "reading the route runs no command")
    }

    // MARK: the Touch ID route

    @Test func withTouchIDOnAChangeRunsSudoOnceForTheOneFixedCommandAndNothingElse() async throws {
        let rig = try SleepRig(sudoLocal: touchIDOn)
        defer { rig.remove() }

        let result = await rig.runner.setSleepDisabled(true)

        #expect(result == .succeeded(via: .touchID))
        // -k: ask again every time and leave no cached approval. No -A (it switches Touch ID off), no -S, no -n, no SUDO_ASKPASS.
        #expect(rig.calls == ["sudo [-k] [/nonexistent/conn-test/pmset] [-a] [disablesleep] [1] askpass=unset"])
    }

    @Test func allowingSleepAgainUsesTheSameRouteWithZero() async throws {
        let rig = try SleepRig(sudoLocal: touchIDOn)
        defer { rig.remove() }

        let result = await rig.runner.setSleepDisabled(false)

        #expect(result == .succeeded(via: .touchID))
        #expect(rig.calls == ["sudo [-k] [/nonexistent/conn-test/pmset] [-a] [disablesleep] [0] askpass=unset"])
    }

    @Test func theSudoArgumentsAreOneFixedCommandWithoutAskpassStdinOrSkippedPrompts() {
        let pmset = URL(fileURLWithPath: "/usr/bin/pmset")
        for disabled in [true, false] {
            let args = SystemSleepDisabledRunner.sudoArguments(pmset: pmset, disabled: disabled)
            #expect(args == ["-k", "/usr/bin/pmset", "-a", "disablesleep", disabled ? "1" : "0"])
            for forbidden in ["-A", "--askpass", "-S", "--stdin", "-n", "-E", "-i", "-s", "-u", "-l", "-v"] {
                #expect(!args.contains(forbidden), "\(forbidden)")
            }
        }
        let env = SystemSleepDisabledRunner.sudoEnvironment(from: ["HOME": "/h", "SUDO_ASKPASS": "/x/helper", "PATH": "/usr/bin"])
        #expect(env == ["HOME": "/h", "PATH": "/usr/bin"])
    }

    @Test func aFailedTouchIDFallsBackToThePasswordPromptForTheSameChange() async throws {
        let rig = try SleepRig(sudoLocal: touchIDOn,
                               sudoBody: "echo 'sudo: a terminal is required to read the password' >&2; exit 1")
        defer { rig.remove() }

        let result = await rig.runner.setSleepDisabled(false)

        #expect(result == .succeeded(via: .password))
        #expect(rig.calls.count == 2)
        #expect(rig.calls.first?.hasPrefix("sudo [-k] ") == true)
        #expect(rig.calls.last == "osascript [-e] [do shell script \"/nonexistent/conn-test/pmset -a disablesleep 0\" with administrator privileges]")
    }

    @Test func aCancelledPasswordPromptAfterTheFallbackLeavesTheSettingAlone() async throws {
        let rig = try SleepRig(sudoLocal: touchIDOn, sudoBody: "exit 1", osascriptBody: promptCancelled)
        defer { rig.remove() }

        #expect(await rig.runner.setSleepDisabled(true) == .cancelled)
        #expect(rig.calls.count == 2)
    }

    @Test func aTouchIDThatNeverFinishesFailsWithoutPuttingASecondPromptOnTopOfIt() async throws {
        // exec: the stand-in itself is the process that gets stopped, so no child keeps the run open.
        let rig = try SleepRig(sudoLocal: touchIDOn, sudoBody: "exec /bin/sleep 30", touchIDTimeout: 1)
        defer { rig.remove() }

        let result = await rig.runner.setSleepDisabled(true)

        #expect(result == .failed("Touch ID did not finish in time"))
        #expect(!rig.calls.contains { $0.hasPrefix("osascript") }, "the password prompt was not shown on top of the waiting sudo")
    }

    // MARK: the password route

    @Test func withTouchIDOffAChangeNeverRunsSudoAndAsksForThePassword() async throws {
        for local in [touchIDOff, nil] {
            let rig = try SleepRig(sudoLocal: local)
            defer { rig.remove() }

            let result = await rig.runner.setSleepDisabled(true)

            #expect(result == .succeeded(via: .password))
            #expect(rig.calls == ["osascript [-e] [do shell script \"/nonexistent/conn-test/pmset -a disablesleep 1\" with administrator privileges]"])
        }
    }

    @Test func cancellingThePasswordPromptIsReportedAsCancelledAndAFailureAsFailed() async throws {
        let cancelled = try SleepRig(sudoLocal: touchIDOff, osascriptBody: promptCancelled)
        let failed = try SleepRig(sudoLocal: touchIDOff, osascriptBody: "echo '1:2: execution error: not allowed' >&2; exit 1")
        defer { cancelled.remove(); failed.remove() }

        #expect(await cancelled.runner.setSleepDisabled(true) == .cancelled)
        #expect(await failed.runner.setSleepDisabled(true) == .failed("1:2: execution error: not allowed"))
    }

    @Test func thePasswordPromptGetsItsOwnLongerLimitNotTheFastReadLimit() async throws {
        // The prompt shared the 5 second `pmset -g` limit, so it was closed under a person still typing.
        // Here the read limit is 0.2 s and the stand-in prompt takes 0.8 s: it must still finish.
        let rig = try SleepRig(sudoLocal: touchIDOff, osascriptBody: "/bin/sleep 0.8; exit 0", timeout: 0.2, promptTimeout: 60)
        defer { rig.remove() }

        #expect(await rig.runner.setSleepDisabled(true) == .succeeded(via: .password))
    }

    @Test func aPasswordPromptLeftOpenPastItsLimitIsStoppedAndReported() async throws {
        let rig = try SleepRig(sudoLocal: touchIDOff, osascriptBody: "exec /bin/sleep 30", promptTimeout: 0.4)
        defer { rig.remove() }

        #expect(await rig.runner.setSleepDisabled(true) == .failed("the administrator prompt did not finish in time"))
    }

    @Test func aQuotedPathCannotBreakOutOfTheAppleScriptString() async throws {
        let rig = try SleepRig(sudoLocal: touchIDOff)
        defer { rig.remove() }
        var runner = rig.runner
        runner.pmset = URL(fileURLWithPath: "/tmp/a\"b\\c/pmset")

        _ = await runner.setSleepDisabled(true)

        #expect(rig.calls == ["osascript [-e] [do shell script \"/tmp/a\\\"b\\\\c/pmset -a disablesleep 1\" with administrator privileges]"])
    }

    @Test func theRealSystemToolsAreTheDefaultsAndNothingHereRunsThem() {
        let runner = SystemSleepDisabledRunner()
        #expect(runner.sudo.path == "/usr/bin/sudo")
        #expect(runner.pmset.path == "/usr/bin/pmset")
        #expect(runner.osascript.path == "/usr/bin/osascript")
        #expect(runner.sudoLocal.path == "/etc/pam.d/sudo_local")
        #expect(runner.timeout == 5)
        #expect(runner.promptTimeout > runner.timeout && runner.touchIDTimeout > runner.timeout)
    }
}
