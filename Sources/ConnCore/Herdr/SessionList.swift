// This Mac's Herdr sessions, as Herdr itself lists them (`herdr session list --json`).
//
// The command is global and read-only: it lists every session on the Mac, running or stopped, plus the unnamed default session, and it needs no session of its own. The chooser shows
// the answer, running sessions first. Conn never starts a session, so a stopped one is listed with its state and cannot be picked.
import Foundation

public struct HerdrSessionInfo: Equatable, Sendable, Identifiable {
    public var name: String
    public var running: Bool
    public var id: String { name }

    public init(name: String, running: Bool) { self.name = name; self.running = running }

    /// Conn can connect to it: it is running and its name is one Conn may hand to Herdr as `--session NAME`.
    public var selectable: Bool { running && HerdrSessions.usableName(name) }

    public var stateLabel: String { running ? "running" : "stopped" }

    /// Why a row cannot be picked, in words for a tooltip; nil when it can be.
    public var whyNotSelectable: String? {
        if name.hasPrefix("-") { return "Conn cannot use this name: Herdr would read it as an option" }
        if !HerdrSessions.usableName(name) { return "Conn cannot use this name" }
        if !running { return "Not running. Start it in Herdr first; Conn never starts a session" }
        return nil
    }
}

/// What one reading of the list gave.
public enum SessionListing: Equatable, Sendable {
    case sessions([HerdrSessionInfo])
    case failed(String)
}

public enum HerdrSessions {
    /// A name Conn may pass to Herdr as `--session NAME`: the endpoint's own rule, and not starting with `-` (Herdr would read it as an option; a session can be
    /// called `-h`).
    public static func usableName(_ s: String) -> Bool { HerdrEndpoint.validSession(s) && !s.hasPrefix("-") }

    /// Running sessions first, then by name without regard to case.
    public static func ordered(_ sessions: [HerdrSessionInfo]) -> [HerdrSessionInfo] {
        sessions.sorted { l, r in
            if l.running != r.running { return l.running }
            let a = l.name.lowercased(), b = r.name.lowercased()
            return a == b ? l.name < r.name : a < b
        }
    }

    /// The rows of `herdr session list --json` (the list at the top, or under `result`), in the order the chooser shows them. nil when the text is not that shape.
    /// The unnamed default session is left out: it has no `<session>/herdr.sock` and Conn addresses a session by name. A row without a name, and a name seen twice, are left out too.
    public static func parse(_ data: Data) -> [HerdrSessionInfo]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let body = (root["result"] as? [String: Any]) ?? root
        guard let rows = body["sessions"] as? [Any] else { return nil }
        var seen = Set<String>()
        var out: [HerdrSessionInfo] = []
        for case let row as [String: Any] in rows {
            guard let name = row["name"] as? String, !name.isEmpty, name != "default", (row["default"] as? Bool) != true, seen.insert(name).inserted else { continue }
            out.append(HerdrSessionInfo(name: name, running: (row["running"] as? Bool) == true))
        }
        return ordered(out)
    }
}

/// Runs `herdr session list --json`.
public enum HerdrSessionLister {
    /// What a child process must not inherit: the markers of the Herdr pane Conn may have been started from, and the session selector (the list needs neither).
    static let removedKeys = ["HERDR_ENV", "HERDR_PANE_ID", "HERDR_TAB_ID", "HERDR_WORKSPACE_ID", "HERDR_SOCKET_PATH", "HERDR_SESSION"]

    final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes = Data()
        var data: Data { lock.lock(); defer { lock.unlock() }; return bytes }
        func set(_ d: Data) { lock.lock(); bytes = d; lock.unlock() }
    }

    /// The environment the list command runs in: the caller's, less the Herdr pane markers and the session selector, with the stand-in CLI's socket folder.
    public static func environment(base: [String: String], socketDirectory: String) -> [String: String] {
        var env = base
        for key in removedKeys { env.removeValue(forKey: key) }
        env["CONN_HERDR_SOCKET_DIR"] = socketDirectory
        return env
    }

    public static func list(endpoint: HerdrEndpoint, timeout: TimeInterval = 10) -> SessionListing {
        list(binaryPath: endpoint.binaryPath, socketDirectory: endpoint.socketDirectory, timeout: timeout)
    }

    /// Blocks until Herdr answers or `timeout` passes, so it runs off the main thread. `socketDirectory` reaches the stand-in CLI (`CONN_HERDR_SOCKET_DIR`); the real Herdr ignores it.
    public static func list(binaryPath: String?, socketDirectory: String, timeout: TimeInterval = 10) -> SessionListing {
        guard let bin = binaryPath, !bin.isEmpty else { return .failed("The herdr command was not found") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["session", "list", "--json"]
        p.environment = environment(base: ProcessInfo.processInfo.environment, socketDirectory: socketDirectory)
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return .failed("The herdr command could not start") }
        let collected = Collected()
        let reader = DispatchGroup()
        reader.enter()
        // A thread of its own, not a dispatch worker: the caller blocks here, and a queued read can get no thread while blocked callers hold Swift's concurrency pool.
        Thread.detachNewThread { collected.set(out.fileHandleForReading.readDataToEndOfFile()); reader.leave() }
        if reader.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            if reader.wait(timeout: .now() + 1) == .timedOut { kill(p.processIdentifier, SIGKILL) }
            return .failed("Herdr did not answer in time")
        }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return .failed("Herdr could not list its sessions") }
        guard let sessions = HerdrSessions.parse(collected.data) else { return .failed("Herdr's session list could not be read") }
        return .sessions(sessions)
    }
}
