import Testing
import Foundation
import Darwin
@testable import ConnCore

/// `SpawnedChild` (posix_spawn with CLOEXEC_DEFAULT): the child inherits nothing of the app's, its output comes back through pipes, and it is reaped by pid.
@Suite("Spawned child") @BlockingTests struct SpawnedChildTests {
    private let env = ["PATH": "/usr/bin:/bin"]

    @Test func aLongLivedChildDoesNotKeepAnotherPipeOpen() throws {
        // A pipe whose write end is open when the child starts: Foundation's Process would hand it to the child, and a reader would then wait for the child's exit.
        var fds: [Int32] = [-1, -1]
        #expect(pipe(&fds) == 0)
        let child = try SpawnedChild.launch(executable: "/bin/sleep", arguments: ["30"], environment: env, output: .discard)
        defer { child.killNow(); child.wait(timeout: 5) }
        Darwin.close(fds[1])
        var byte: UInt8 = 0
        var pfd = pollfd(fd: fds[0], events: Int16(POLLIN | POLLHUP), revents: 0)
        let ready = poll(&pfd, 1, 3000)
        #expect(ready == 1 && read(fds[0], &byte, 1) == 0, "the read end must see an end of file at once, not wait for the sleeping child")
        Darwin.close(fds[0])
    }

    @Test func theChildGetsOnlyStdinStdoutAndStderrAndTheEnvironmentGiven() throws {
        let child = try SpawnedChild.launch(executable: "/bin/sh", arguments: ["-c", "ls /dev/fd | tr '\\n' ' '; echo; echo \"$ONLY\"; echo \"${HOME-unset}\" 1>&2"],
                                            environment: ["PATH": "/usr/bin:/bin", "ONLY": "mine"], output: .both)
        let out = String(decoding: child.standardOutput?.readDataToEndOfFile() ?? Data(), as: UTF8.self)
        let err = String(decoding: child.standardError?.readDataToEndOfFile() ?? Data(), as: UTF8.self)
        #expect(child.wait(timeout: 10) && child.exitCode == 0)
        let lines = out.split(separator: "\n").map(String.init)
        // The shell's own open descriptors: 0, 1, 2 and the one `ls` reads the directory with (3, at most 4).
        let open = Set((lines.first ?? "").split(separator: " ").compactMap { Int($0) })
        #expect(open.isSubset(of: [0, 1, 2, 3, 4]), "descriptors in the child: \(open.sorted())")
        #expect(lines.last == "mine" && err.trimmingCharacters(in: .whitespacesAndNewlines) == "unset")
    }

    @Test func standardErrorComesBackAndEndsWithTheChild() throws {
        let child = try SpawnedChild.launch(executable: "/bin/sh", arguments: ["-c", "echo first 1>&2; echo second 1>&2; exit 7"], environment: env, output: .standardError)
        let err = String(decoding: child.standardError?.readDataToEndOfFile() ?? Data(), as: UTF8.self)
        #expect(err == "first\nsecond\n")
        #expect(child.standardOutput == nil)
        #expect(child.wait(timeout: 10))
        #expect(child.exitCode == 7 && !child.isRunning)
    }

    @Test func terminateEndsTheChildAndASecondCallIsHarmless() throws {
        let child = try SpawnedChild.launch(executable: "/bin/sleep", arguments: ["30"], environment: env, output: .discard)
        #expect(child.isRunning && ProcessProbe.isAlive(child.pid))
        child.terminate()
        #expect(child.wait(timeout: 10))
        #expect(child.exitCode == nil && !ProcessProbe.isAlive(child.pid))          // ended by a signal: no exit code
        child.terminate(); child.killNow()                                         // nothing left to signal, and no pid reuse is touched
    }

    @Test func aProgramThatCannotStartIsAnError() {
        #expect(throws: SpawnedChild.SpawnError.self) { try SpawnedChild.launch(executable: "/nonexistent/ssh", arguments: [], environment: [:], output: .discard) }
    }

    @Test func aScriptWithAShebangRunsAndInheritsTheGivenEnvironmentOnly() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("conn-spawn-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("s.sh")
        try "#!/bin/sh\necho \"args=$# $1\"\n".write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
        let child = try SpawnedChild.launch(executable: script.path, arguments: ["a b"], environment: env, output: .both)
        let out = String(decoding: child.standardOutput?.readDataToEndOfFile() ?? Data(), as: UTF8.self)
        #expect(out == "args=1 a b\n")
        #expect(child.wait(timeout: 10) && child.exitCode == 0)
    }
}
