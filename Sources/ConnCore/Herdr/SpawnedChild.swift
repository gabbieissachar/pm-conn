// A child process started with `posix_spawn` and `POSIX_SPAWN_CLOEXEC_DEFAULT`: it inherits exactly the three descriptors set up for it (standard input from /dev/null, standard output and
// standard error either /dev/null or a pipe back to us) and nothing else Conn has open.
//
// (The reads of its pipes run on threads of their own, never on dispatch workers.)
// Why not `Process`: Foundation starts a child with every descriptor of the app that is not marked close-on-exec, so a long-lived child (an `ssh -N`) started while another thread holds a pipe's
// write end keeps that pipe open, and whoever reads it waits for an end of file that only comes when the child exits. A tunnel must not hold Conn's sockets and files either, so its child gets
// none. The pid is ours: `isRunning` reaps with `waitpid`, so there is no zombie, and the child is signalled by pid only while it has not been reaped.
import Foundation
import Darwin

public final class SpawnedChild: @unchecked Sendable {
    public enum Output: Sendable {
        /// Standard output and standard error go to /dev/null.
        case discard
        /// Standard error comes back through `standardError`; standard output goes to /dev/null.
        case standardError
        /// Both come back, each through its own pipe.
        case both
    }

    public let pid: Int32
    /// The read end of the child's standard output, when it was asked for. Reading ends at the child's exit.
    public let standardOutput: FileHandle?
    public let standardError: FileHandle?
    private let lock = NSLock()
    private var reaped: Int32?

    private init(pid: Int32, out: FileHandle?, err: FileHandle?) { self.pid = pid; standardOutput = out; standardError = err }

    public struct SpawnError: Error, CustomStringConvertible { public var code: Int32; public var description: String { "could not start the program (error \(code))" } }

    /// `executable` is an absolute path (a script with a `#!` line works). `environment` is the child's whole environment.
    public static func launch(executable: String, arguments: [String], environment: [String: String], output: Output) throws -> SpawnedChild {
        var outPipe: [Int32] = [-1, -1], errPipe: [Int32] = [-1, -1]
        func closeAll(_ fds: [Int32]) { for fd in fds where fd >= 0 { Darwin.close(fd) } }
        if output == .both { guard pipe(&outPipe) == 0 else { throw SpawnError(code: errno) } ; for fd in outPipe { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) } }
        if output != .discard {
            guard pipe(&errPipe) == 0 else { closeAll(outPipe); throw SpawnError(code: errno) }
            for fd in errPipe { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        if outPipe[1] >= 0 { posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1) } else { posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0) }
        if errPipe[1] >= 0 { posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2) } else { posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0) }
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        var none = sigset_t(), all = sigset_t()
        sigemptyset(&none); sigfillset(&all)
        posix_spawnattr_setsigmask(&attr, &none)
        posix_spawnattr_setsigdefault(&attr, &all)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))

        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for p in argv { free(p) }; for p in envp { free(p) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &actions, &attr, argv, envp)
        // The child's ends are closed here whatever happened; ours are kept for the reader.
        if outPipe[1] >= 0 { Darwin.close(outPipe[1]) }
        if errPipe[1] >= 0 { Darwin.close(errPipe[1]) }
        guard rc == 0 else { closeAll([outPipe[0], errPipe[0]]); throw SpawnError(code: rc) }
        return SpawnedChild(pid: pid,
                            out: outPipe[0] >= 0 ? FileHandle(fileDescriptor: outPipe[0], closeOnDealloc: true) : nil,
                            err: errPipe[0] >= 0 ? FileHandle(fileDescriptor: errPipe[0], closeOnDealloc: true) : nil)
    }

    /// True until the child has exited (and been collected here).
    public var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        if reaped != nil { return false }
        var status: Int32 = 0
        let r = waitpid(pid, &status, WNOHANG)
        if r == 0 { return true }
        reaped = r == pid ? status : 0           // -1: nothing of ours to collect any more
        return false
    }

    /// The exit code once the child has ended (nil while it runs, or when it died by a signal).
    public var exitCode: Int32? {
        guard !isRunning else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard let s = reaped, (s & 0x7f) == 0 else { return nil }
        return (s >> 8) & 0xff
    }

    public func terminate() { if isRunning { kill(pid, SIGTERM) } }
    public func killNow() { if isRunning { kill(pid, SIGKILL) } }

    /// Waits for the child to end, up to `timeout` seconds (nil: as long as it takes). True when it has ended.
    @discardableResult
    public func wait(timeout: TimeInterval? = nil) -> Bool {
        let end = timeout.map { Date().addingTimeInterval($0) }
        while isRunning {
            if let end = end, Date() >= end { return false }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return true
    }
}
