// The shortcut runner: it starts only the stub script these tests write (never the real /usr/bin/shortcuts), runs only the two fixed names, and always comes back.
import Testing
import Foundation
import ConnCore

private func scratchDir() -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("conn-shortcut-test-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

/// A stand-in `shortcuts`: `body` is the shell code for it, `$LOG` is a file it may append to.
private func stub(_ body: String) -> (url: URL, log: URL) {
    let dir = scratchDir()
    let log = dir.appendingPathComponent("calls.log")
    let script = dir.appendingPathComponent("shortcuts")
    try? "#!/bin/sh\nLOG=\"\(log.path)\"\n\(body)\n".write(to: script, atomically: true, encoding: .utf8)
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return (script, log)
}

/// A runner with roomy time-outs: a call that should finish returns the moment its process exits, and the whole suite runs in parallel on a machine that may be busy, so a
/// tight bound would fail for a slow shell start and not for a bug. Only the time-out test uses short ones on purpose.
private func patient(_ url: URL) -> ShortcutRunner { ShortcutRunner(executable: url, runTimeout: 60, listTimeout: 60, quitTimeout: 60) }

private func lines(_ url: URL) -> [String] { ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }

/// Serialized: `outputIsNeverLostWhenTheProcessExitsAtOnce` starts 600 shells at once, and run beside it the timeout test's stub shell could take more than its 5 s to write its
/// first line (1 run in 6 of this suite alone, and once in a full run), which failed the test for a reason that has nothing to do with the runner.
@Suite("Shortcut runner", .serialized) @BlockingTests struct ShortcutRunnerTests {
    @Test func onAndOffRunExactlyTheTwoFixedNames() {
        let s = stub(#"echo "$@" >> "$LOG"; exit 0"#)
        let r = patient(s.url)
        #expect(r.setBlocking(on: true) == .done && r.setBlocking(on: false) == .done)
        #expect(lines(s.log) == ["run Conn Focus On", "run Conn Focus Off"])
        #expect(FocusShortcut.allCases.map(\.rawValue) == ["Conn Focus On", "Conn Focus Off"])
    }

    @Test func manyQuickRunsAreReadWholeAndNeverRaceTheFinalDrain() {
        // A child that writes and exits at once: its output is read by the pipe's handler and then by the final drain, and a handler call that was already on its way when the
        // handler was removed used to reach a pipe the drain had made non-blocking, where the read fails and Foundation raises an exception that ends the process.
        let s = stub(#"echo "line one"; echo "line two""#)
        let r = patient(s.url)
        for i in 0..<400 {
            let o = r.execute(["x"], timeout: 60)
            #expect(o.output == "line one\nline two\n" && o.status == 0, "run \(i): \(o.output.debugDescription)")
        }
    }

    @Test func theAsyncCallRunsTheSameThing() async {
        let s = stub(#"echo "$@" >> "$LOG"; exit 0"#)
        let r = patient(s.url)
        #expect(await r.set(on: true) == .done)
        #expect(lines(s.log) == ["run Conn Focus On"])
    }

    @Test func aFailureReportsTheFirstLineItSaid() {
        let s = stub(#"echo "Error: Couldn't find shortcut 'Conn Focus On'" >&2; echo "second line"; exit 1"#)
        let r = patient(s.url).setBlocking(on: true)
        #expect(r == .failed("Error: Couldn't find shortcut 'Conn Focus On'"))
        #expect(r.problem == "the shortcut said: Error: Couldn't find shortcut 'Conn Focus On'" && !r.isDone)
    }

    /// A process that prints one line and exits at once, run 600 times in parallel: the line must be in the outcome every time. It was lost now and then (1 or 2 runs in 600) when the
    /// reader had taken the bytes out of the pipe but had not yet kept them as the runner collected the output, which showed up as an unrelated test failing on a busy machine.
    @Test func outputIsNeverLostWhenTheProcessExitsAtOnce() {
        let s = stub(#"echo "Error: first line" >&2; exit 1"#)
        let r = patient(s.url)
        nonisolated(unsafe) var empty = 0
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 600) { _ in
            if case .failed(let why) = r.setBlocking(on: true), why.isEmpty { lock.lock(); empty += 1; lock.unlock() }
        }
        #expect(empty == 0, "empty outputs: \(empty) of 600")
    }

    @Test func aShortcutThatNeverFinishesIsEndedAtTheTimeOut() throws {
        let s = stub(#"echo $$ >> "$LOG"; sleep 3600"#)
        let start = Date()
        var runner = ShortcutRunner(executable: s.url)
        runner.runTimeout = 5; runner.quitTimeout = 5          // roomy for the shell to start, short enough to end the test
        #expect(runner.setBlocking(on: true) == .timedOut)
        #expect(Date().timeIntervalSince(start) < 300)         // ended at its own timeout, not after the script's hour (12 seconds failed on a loaded machine)
        // the child was ended, not left running
        let pid = try #require(lines(s.log).first.flatMap { Int32($0) })
        #expect(kill(pid, 0) != 0)
        #expect(ShortcutRunner(executable: s.url).execute(["x"], timeout: 0.3).timedOut)
    }

    @Test func aMissingProgramIsReportedNotThrown() {
        let r = ShortcutRunner(executable: URL(fileURLWithPath: "/nonexistent/conn-test/shortcuts"))
        if case .unavailable = r.setBlocking(on: true) {} else { Issue.record("expected .unavailable") }
        if case .unavailable = r.checkSetupBlocking() {} else { Issue.record("expected .unavailable") }
    }

    @Test func checkSetupListsAndRunsNothing() {
        let s = stub(#"echo "$@" >> "$LOG"; if [ "$1" = list ]; then printf 'Morning\nConn Focus On\nConn Focus Off\n'; fi"#)
        #expect(patient(s.url).checkSetupBlocking() == .ready)
        #expect(lines(s.log) == ["list"])          // only a listing: no `run`
    }

    @Test func checkSetupNamesWhatIsMissing() {
        let one = stub(#"printf 'Conn Focus On\nOther\n'"#)
        #expect(patient(one.url).checkSetupBlocking() == .missing([.off]))
        let none = stub(#"printf 'Other\n'"#)
        #expect(patient(none.url).checkSetupBlocking() == .missing([.on, .off]))
        // a near name is not the name
        #expect(ShortcutRunner.setupStatus(listing: "Conn Focus On (old)\nConn Focus Off \n") == .missing([.on]))
        #expect(ShortcutRunner.setupStatus(listing: "  Conn Focus On\r\nConn Focus Off\n") == .ready)
    }

    @Test func aListingThatFailsIsUnavailableNotMissing() {
        let s = stub("exit 3")
        if case .unavailable(let why) = patient(s.url).checkSetupBlocking() { #expect(why.contains("3")) } else { Issue.record("expected .unavailable") }
    }

    @Test func aHugeOutputDoesNotHangTheCall() {
        let s = stub(#"i=0; while [ $i -lt 4000 ]; do echo "line number $i with some padding to make it long enough to fill a pipe buffer quickly"; i=$((i+1)); done"#)
        let r = patient(s.url).execute(["list"], timeout: 60)
        #expect(!r.timedOut && r.status == 0 && r.output.count <= 64 * 1024 + 8192)
    }

    @Test func aGrandchildHoldingThePipeDoesNotHoldTheCallUp() {
        let s = stub("sleep 3600 &\necho $! >> \"$LOG\"\nexit 0")
        defer { if let pid = lines(s.log).first.flatMap({ Int32($0) }) { kill(pid, SIGTERM) } }      // the grandchild is ended when the test is, not left to sleep its hour
        let start = Date()
        #expect(patient(s.url).execute(["run", "Conn Focus On"], timeout: 1800).status == 0)
        #expect(Date().timeIntervalSince(start) < 900)         // it did not wait for the grandchild's hour (nor for its own timeout)
    }
}
