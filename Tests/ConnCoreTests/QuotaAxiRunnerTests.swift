import Foundation
import Testing
@testable import ConnCore

@Suite("Plan usage: quota-axi runner") struct QuotaAxiRunnerTests {
    /// What macOS gives an app started from the desktop (Finder or the Dock): no `~/.local/bin`, no Homebrew.
    static let desktopPath = "/usr/bin:/bin:/usr/sbin:/sbin"

    /// A stand-in `quota-axi`: the shape of the real answer (one `claude` lane, its windows and a fresh state) with invented numbers.
    /// It refuses a call without `--json`, so a run through it also shows the real arguments reach the program.
    /// It answers and exits at once, which the real tool never does: the hardest case for the runner's wait and its last read.
    static let standInScript = #"""
    #!/bin/sh
    case " $* " in *" --json "*) ;; *) echo "stand-in quota-axi: --json is missing" >&2; exit 2;; esac
    printf '%s\n' '{"providers":[{"provider":"claude","windows":[{"id":"five_hour","percentUsed":31,"resetsAt":"2026-12-21T16:46:00Z","pace":{"status":"on_pace"}},{"id":"seven_day","percentUsed":57,"resetsAt":"2026-12-24T09:00:00Z","pace":{"status":"ahead"}},{"id":"model:fable","percentUsed":12,"resetsAt":"2026-12-24T09:00:00Z","pace":{"status":"behind"}},{"id":"extra_usage","percentUsed":4,"resetsAt":"2027-01-01T00:00:00Z","pace":{"status":"on_pace"}}],"state":{"status":"fresh","refreshedAt":"2026-12-21T14:31:40Z"}}]}'
    """#

    /// A runner whose only executable files are `found`, in a made-up home, with nothing read from the real one.
    private func runner(_ path: String = QuotaAxiRunnerTests.desktopPath, extra: [String: String] = [:], user: String = "example", home: String = "/Users/example", executableAt found: Set<String>) -> QuotaAxiRunner {
        QuotaAxiRunner(environment: ["PATH": path].merging(extra) { $1 }, homeFolder: home, userName: user, isExecutable: { found.contains($0) }, folderHas: { _ in false }, listHome: { [] })
    }

    /// A made-up home with the stand-in in its `.local/bin`. The caller removes `home` when its test ends.
    private func makeStandInHome(_ body: String = QuotaAxiRunnerTests.standInScript) throws -> (home: URL, script: URL) {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("conn-quota-axi-\(UUID().uuidString)", isDirectory: true)
        let bin = home.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent("quota-axi")
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (home, script)
    }

    /// The real runner with the stand-in as its override.
    private func runner(running rig: (home: URL, script: URL), timeout: TimeInterval = 20) -> QuotaAxiRunner {
        QuotaAxiRunner(environment: ["PATH": Self.desktopPath, "CONN_QUOTA_AXI": rig.script.path], homeFolder: rig.home.path, folderHas: { _ in false }, listHome: { [] }, timeout: timeout)
    }

    /// `run()` on the kind of queue the source calls it from, off Swift's concurrency pool.
    private static func run(_ runner: QuotaAxiRunner) async -> QuotaAxiRunner.Outcome {
        await withCheckedContinuation { c in DispatchQueue.global(qos: .utility).async { c.resume(returning: runner.run()) } }
    }

    private func expectBothNumbers(_ outcome: PlanReadOutcome) {
        guard case .report(let report) = outcome else { Issue.record("expected a report, got \(outcome)"); return }
        #expect(report.accounts.count == 1)
        guard let work = report.accounts.first else { return }
        #expect(work.label == "work" && work.primary)
        #expect(work.five?.percentUsed == 31 && work.five?.pace == .onPace)
        #expect(work.week?.percentUsed == 57 && work.week?.pace == .ahead)
        #expect(work.noReading == nil)
        #expect(work.readAt == ISO8601DateFormatter().date(from: "2026-12-21T14:31:40Z"))
    }

    // MARK: finding the tool when Conn is started from the desktop

    @Test func findsQuotaAxiInDotLocalBinWhenConnIsStartedFromTheDesktop() {
        let wanted = "/Users/example/.local/bin/quota-axi"
        let r = QuotaAxiRunner(environment: ["PATH": Self.desktopPath], homeFolder: "/Users/example", isExecutable: { $0 == wanted }, folderHas: { _ in false }, listHome: { [] })
        #expect(r.executable()?.path == wanted)
    }

    /// The whole read the widget makes, with the short desktop PATH and `quota-axi` only in `<home>/.local/bin`: runner, source and decoder are the real ones.
    @Test func readsBothNumbersThroughTheRealRunnerSourceAndDecoderFromADesktopLaunch() async throws {
        let rig = try makeStandInHome()
        defer { try? FileManager.default.removeItem(at: rig.home) }
        let runner = QuotaAxiRunner(environment: ["PATH": Self.desktopPath], homeFolder: rig.home.path, folderHas: { _ in false }, listHome: { [] }, timeout: 20)
        let now = ISO8601DateFormatter().date(from: "2026-12-21T14:32:00Z")!
        expectBothNumbers(await QuotaAxiSource(runner: runner, homeFolder: rig.home.path, clock: { now }).read())
    }

    @Test func anOverrideStillRunsTheProgramItNamesWithTheDesktopPath() async throws {
        let rig = try makeStandInHome()
        defer { try? FileManager.default.removeItem(at: rig.home) }
        let elsewhere = FileManager.default.temporaryDirectory.appendingPathComponent("conn-quota-axi-home-\(UUID().uuidString)", isDirectory: true).path   // a home with no tool in it
        let runner = QuotaAxiRunner(environment: ["PATH": Self.desktopPath, "CONN_QUOTA_AXI": rig.script.path], homeFolder: elsewhere, folderHas: { _ in false }, listHome: { [] }, timeout: 20)
        let now = ISO8601DateFormatter().date(from: "2026-12-21T14:32:00Z")!
        expectBothNumbers(await QuotaAxiSource(runner: runner, homeFolder: rig.home.path, clock: { now }).read())
    }

    // MARK: the one list of folders

    @Test func looksInTheToolFoldersInOrderBeforeTheProcessPath() {
        let all = ["/Users/example/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/Users/example/.nix-profile/bin", "/etc/profiles/per-user/example/bin", "/run/current-system/sw/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        #expect(runner(executableAt: []).toolFolders() == all)
        for (i, folder) in all.enumerated() {   // a folder wins over every folder after it
            #expect(runner(executableAt: Set(all[i...].map { $0 + "/quota-axi" })).executable()?.path == folder + "/quota-axi")
        }
        #expect(Array(runner("/opt/tools/bin:/usr/bin", executableAt: []).toolFolders().suffix(4)) == ["/run/current-system/sw/bin", "/opt/tools/bin", "/usr/bin", "/bin"])
        #expect(Array(runner(extra: ["PATH": ""], executableAt: []).toolFolders().prefix(3)) == ["/Users/example/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"])
    }

    @Test func theNixPerUserFolderUsesTheUserNameAndNeverAnOddOne() {
        #expect(runner(user: "example", executableAt: []).toolFolders().contains("/etc/profiles/per-user/example/bin"))
        #expect(runner(user: "first.last-2", executableAt: []).toolFolders().contains("/etc/profiles/per-user/first.last-2/bin"))
        for odd in ["", "..", ".", "a/b", ".hidden", "-x", "a b"] {
            #expect(!runner(user: odd, executableAt: []).toolFolders().contains { $0.hasPrefix("/etc/profiles/per-user") }, "user name \"\(odd)\"")
        }
    }

    @Test func anAbsoluteOverrideWinsAndNeverFallsThroughToTheRealTool() {
        let stub = "/Users/example/stand-in/quota-axi", real = "/Users/example/.local/bin/quota-axi"
        #expect(runner(extra: ["CONN_QUOTA_AXI": stub], executableAt: [stub, real]).executable()?.path == stub)
        #expect(runner(extra: ["CONN_QUOTA_AXI": stub], executableAt: [real]).executable() == nil)
        #expect(runner(extra: ["CONN_QUOTA_AXI": "stand-in/quota-axi"], executableAt: ["stand-in/quota-axi", real]).executable() == nil)
    }

    @Test func nothingIsRunFromARelativeFolder() {
        let r = runner("bin:./tools::/usr/bin", executableAt: ["bin/quota-axi", "./tools/quota-axi"])
        #expect(r.executable() == nil)
        #expect(r.toolFolders().allSatisfy { $0.hasPrefix("/") })
        #expect(r.callEnvironment()["PATH"]?.split(separator: ":").allSatisfy { $0.hasPrefix("/") } == true)
    }

    @Test func aMissingFolderIsSkipped() {
        #expect(runner("/does/not/exist:/opt/tools/bin:/usr/bin", executableAt: ["/opt/tools/bin/quota-axi"]).executable()?.path == "/opt/tools/bin/quota-axi")
    }

    @Test func theChildsPathIsTheSameListSoTheLookupAndTheChildCannotDisagree() {
        let path = "/opt/tools/bin:/usr/bin"
        let r = runner(path, executableAt: [])
        #expect(r.callEnvironment()["PATH"] == r.toolFolders().joined(separator: ":"))
        #expect(r.callEnvironment()["PATH"]?.hasPrefix("/Users/example/.local/bin:/opt/homebrew/bin:/usr/local/bin:") == true)   // where node lives, from a desktop launch too
        for folder in r.toolFolders() {   // wherever the lookup can find the tool, the child's PATH holds that folder
            let found = runner(path, executableAt: [folder + "/quota-axi"]).executable()
            #expect(found?.path == folder + "/quota-axi")
            #expect(runner(path, executableAt: [folder + "/quota-axi"]).callEnvironment()["PATH"]?.split(separator: ":").map(String.init).contains(folder) == true)
        }
    }

    // MARK: the wait on the child and the last read

    /// Many reads, side by side so that the pipe's reader is sometimes late, as on a busy Mac. Every one must come back, with the whole answer.
    /// A wait that misses the exit shows as a timed out read; no read after the exit shows as a short or empty answer.
    @Test func everyReadOfAChildThatExitsAtOnceComesBackWhole() async throws {
        let rig = try makeStandInHome("#!/bin/sh\nprintf 'answer\\n'\n")
        defer { try? FileManager.default.removeItem(at: rig.home) }
        let runner = runner(running: rig), whole = QuotaAxiRunner.Outcome(status: 0, output: "answer\n", timedOut: false, launchError: nil)
        let reads = 1000, sideBySide = 16
        let wrong = await withTaskGroup(of: QuotaAxiRunner.Outcome.self, returning: [QuotaAxiRunner.Outcome].self) { group in
            for _ in 0..<sideBySide { group.addTask { await Self.run(runner) } }
            var wrong: [QuotaAxiRunner.Outcome] = [], started = sideBySide
            for await outcome in group {
                if outcome != whole { wrong.append(outcome) }
                if started < reads && wrong.isEmpty { started += 1; group.addTask { await Self.run(runner) } }   // the first wrong read is enough: a hung one costs the whole timeout
            }
            return wrong
        }
        #expect(wrong.isEmpty)
    }

    /// The process id a stand-in wrote to `file`, if it did. Never 0 or 1: a signal to those reaches far more than the stand-in.
    private static func processID(in file: String) -> pid_t? {
        (try? String(contentsOfFile: file, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }.flatMap { $0 > 1 ? $0 : nil }
    }

    /// Ends the program a stand-in started and left running, whatever the read returned.
    private static func end(processIn file: String) {
        if let id = processID(in: file), kill(id, 0) == 0 { kill(id, SIGKILL) }
    }

    /// A program the child left behind still holds the pipe open: the read takes what is there and does not wait for that program.
    @Test func doesNotWaitForAProgramTheChildLeftBehind() async throws {
        let rig = try makeStandInHome("#!/bin/sh\n/bin/sleep 600 &\necho \"$!\" > \"$0.pid\"\necho \"$!\"\n")
        let pidFile = rig.script.path + ".pid"
        defer { try? FileManager.default.removeItem(at: rig.home) }
        defer { Self.end(processIn: pidFile) }
        let began = Date()
        let outcome = await Self.run(runner(running: rig))
        let took = Date().timeIntervalSince(began)
        let left = try #require(Self.processID(in: pidFile))
        #expect(kill(left, 0) == 0)   // still running, so the read did not wait for it
        #expect(outcome == QuotaAxiRunner.Outcome(status: 0, output: "\(left)\n", timedOut: false, launchError: nil))
        #expect(took < 300)   // nor for the ten minutes that program sleeps
    }

    /// The second child ignores the polite signal, so it takes the forced one. Each writes its process id first (`exec` keeps it), so the test sees that it ended.
    /// The timeout leaves a busy Mac time to get that far.
    @Test(arguments: ["exec /bin/sleep 600", "trap '' TERM\nexec /bin/sleep 600"]) func aChildThatOutlivesTheTimeoutIsEnded(_ body: String) async throws {
        let rig = try makeStandInHome("#!/bin/sh\necho \"$$\" > \"$0.pid\"\n" + body + "\n")
        let pidFile = rig.script.path + ".pid"
        defer { try? FileManager.default.removeItem(at: rig.home) }
        defer { Self.end(processIn: pidFile) }
        let began = Date()
        let outcome = await Self.run(runner(running: rig, timeout: 5))
        #expect(outcome.timedOut && outcome.status == -1)
        #expect(Date().timeIntervalSince(began) < 300)   // ended at the timeout, not after the child's ten minutes (30 seconds failed on a small, busy Mac)
        let child = try #require(Self.processID(in: pidFile))
        var waits = 0   // the system takes a moment to clear an ended child
        while kill(child, 0) == 0 && waits < 100 { waits += 1; try await Task.sleep(for: .milliseconds(100)) }
        #expect(kill(child, 0) != 0)
    }

    @Test func anAnswerOverOneMebibyteSaysSo() async throws {
        let rig = try makeStandInHome("#!/bin/sh\n/usr/bin/head -c 2000000 /dev/zero | /usr/bin/tr '\\0' x\n")
        defer { try? FileManager.default.removeItem(at: rig.home) }
        let outcome = await Self.run(runner(running: rig))
        #expect(!outcome.timedOut && outcome.output == "quota-axi answer exceeded 1 MiB")
    }

    // MARK: the reason when it fails

    @Test func theNotFoundReasonNamesWhereItLookedWithoutThePersonsNameOrHomeFolder() async {
        guard case .failed(let failure) = await QuotaAxiSource(runner: runner(executableAt: []), homeFolder: "/Users/example").read() else { Issue.record("expected a failure"); return }
        #expect(failure.reason == "quota-axi was not found in ~/.local/bin, /opt/homebrew/bin, /usr/local/bin, the Nix profile folders or the PATH")
        #expect(!failure.reason.contains("example") && !failure.reason.contains("/Users") && !failure.reason.hasSuffix("."))
        #expect(!failure.rateLimited)
    }

    @Test func aWrongOverrideSaysSoInsteadOfNamingTheFolders() async {
        let source = QuotaAxiSource(runner: runner(extra: ["CONN_QUOTA_AXI": "/Users/example/stand-in/quota-axi"], executableAt: []), homeFolder: "/Users/example")
        guard case .failed(let failure) = await source.read() else { Issue.record("expected a failure"); return }
        #expect(failure.reason == "CONN_QUOTA_AXI does not name a program Conn can run")
    }

    @Test func aProgramThatCannotBeStartedSaysSo() async {
        // A home that is never created, so starting the program throws and nothing runs on any machine.
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("conn-quota-axi-never-made-\(UUID().uuidString)", isDirectory: true).path
        let reportedExecutable = home + "/.local/bin/quota-axi"
        guard case .failed(let failure) = await QuotaAxiSource(runner: runner(home: home, executableAt: [reportedExecutable]), homeFolder: home).read() else { Issue.record("expected a failure"); return }
        #expect(failure.reason == "quota-axi was found but could not be started")
    }

    @Test func argumentsDoNotRenewOrPrompt() {
        #expect(QuotaAxiRunner.arguments == ["--provider", "claude", "--full", "--json", "--no-credential-refresh", "--max-age", "1m"])
        #expect(!QuotaAxiRunner.arguments.contains("--allow-keychain-prompt"))
    }
    @Test func discoversOnlyAbsoluteUniqueAccountFoldersWithSessionsOrProjects() {
        let r = QuotaAxiRunner(environment: ["CLAUDE_CONFIG_DIR": "/Users/example/.claude-team", "CONN_READER_CLAUDE_HOMES": "relative:/Users/example/.claude-other:/Users/example/.claude-team"], homeFolder: "/Users/example", isExecutable: { _ in false }, folderHas: { $0.hasSuffix("/.claude-team/projects") || $0.hasSuffix("/.claude-other/sessions") }, listHome: { [".claude", ".claude-work"] })
        #expect(r.otherAccountFolders() == ["/Users/example/.claude-team", "/Users/example/.claude-other"])
    }
}
