// The request side of the Herdr JSON API, with the write gate.
//
// Conn talks to Herdr in three ways:
//   1. JSON requests over the session's Unix socket (this file): `session.snapshot`, `events.subscribe`, `ping`,
//      `pane.read`, `pane.process_info` (read-only: the pane's shell and foreground process ids, which the memory line sums the footprints under), and - only when the WritePolicy allows the session - the two writes: `pane.send_input` (the compose box) and
//      `pane.send_keys` (the key path: stop an agent, answer a blocked one; one key from the `ControlKey` allow list per request).
//   2. The pane stream, a child process running `herdr terminal session observe` (PaneStream.swift). The stream has no
//      JSON-API equivalent: it is the CLI's private binary protocol re-encoded as JSON lines.
//   3. `herdr status --json` for the compatibility check (Compatibility.swift).
// Nothing else exists: no split, close, rename, focus, resize or control-mode path.
import Foundation

public enum HerdrError: Error, Equatable, CustomStringConvertible {
    case unreachable(String)
    case writeRefused(session: String, method: String)
    case rejected(code: String, message: String)
    case malformed(String)
    case invalidArgument(String)
    /// A write whose request line was sent but whose answer never came back whole (no reply in time, the connection closed, an unreadable reply): the keys may or may not have
    /// reached the pane. Not the same as `unreachable` (nothing was sent) or `rejected` (Herdr answered that it wrote nothing).
    case deliveryUnknown(String)
    /// A key that is not on the `ControlKey` allow list, refused before any request exists.
    case keyRefused(String)

    public var description: String {
        switch self {
        case .unreachable(let s): return "Herdr is unreachable: \(s)"
        case .writeRefused(let session, let method): return "Writes to session \(session) are off (\(method) refused)"
        case .rejected(let code, let message): return "Herdr refused the request (\(code)): \(message)"
        case .malformed(let s): return "Unexpected reply from Herdr: \(s)"
        case .invalidArgument(let s): return "Invalid argument: \(s)"
        case .deliveryUnknown(let s): return "Herdr did not confirm the send (\(s)); it may have arrived"
        case .keyRefused(let s): return s
        }
    }
}

public enum ReadSource: String, Sendable { case visible, recent }

public enum HerdrRequest: Sendable {
    case ping
    case snapshot
    case readPane(pane: String, source: ReadSource, ansi: Bool, lines: Int?)
    /// The pane's shell process and the processes in its foreground group (`pane.process_info`, read-only).
    case paneProcessInfo(pane: String)
    /// Text typed into a pane, then keys (for example ["Enter"]). The compose box's write.
    case sendInput(pane: String, text: String, keys: [String])
    /// Key presses only, by Herdr's logical names (`esc`, `ctrl+c`, `1`): the key path's write. Exactly one name, and it must be a `ControlKey`.
    case sendKeys(pane: String, keys: [String])

    public var method: String {
        switch self {
        case .ping: return "ping"
        case .snapshot: return "session.snapshot"
        case .readPane: return "pane.read"
        case .paneProcessInfo: return "pane.process_info"
        case .sendInput: return "pane.send_input"
        case .sendKeys: return "pane.send_keys"
        }
    }

    public var isWrite: Bool {
        switch self {
        case .sendInput, .sendKeys: return true
        case .ping, .snapshot, .readPane, .paneProcessInfo: return false
        }
    }

    func params() throws -> [String: Any] {
        switch self {
        case .ping, .snapshot: return [:]
        case .readPane(let pane, let source, let ansi, let lines):
            guard HerdrEndpoint.validPaneID(pane) else { throw HerdrError.invalidArgument("pane id") }
            var p: [String: Any] = ["pane_id": pane, "source": source.rawValue, "format": ansi ? "ansi" : "text", "strip_ansi": !ansi]
            if let n = lines, (1...20_000).contains(n) { p["lines"] = n }
            return p
        case .paneProcessInfo(let pane):
            guard HerdrEndpoint.validPaneID(pane) else { throw HerdrError.invalidArgument("pane id") }
            return ["pane_id": pane]
        case .sendInput(let pane, let text, let keys):
            guard HerdrEndpoint.validPaneID(pane) else { throw HerdrError.invalidArgument("pane id") }
            var p: [String: Any] = ["pane_id": pane]
            if !text.isEmpty { p["text"] = text }
            if !keys.isEmpty { p["keys"] = keys }
            return p
        case .sendKeys(let pane, let keys):
            guard HerdrEndpoint.validPaneID(pane) else { throw HerdrError.invalidArgument("pane id") }
            if let why = ControlKey.refusal(for: keys) { throw HerdrError.keyRefused(why) }
            return ["pane_id": pane, "keys": keys]
        }
    }
}

/// The processes a pane runs, as `pane.process_info` names them: the pane's shell and the processes of its foreground group. The agent is under the shell (or is the foreground process), so the
/// memory line sums the footprints of the shell's whole tree.
public struct PaneProcess: Equatable, Sendable {
    public var shellPID: Int32?
    public var foregroundPIDs: [Int32]
    public init(shellPID: Int32?, foregroundPIDs: [Int32] = []) { self.shellPID = shellPID; self.foregroundPIDs = foregroundPIDs }
}

public final class HerdrClient: @unchecked Sendable {
    public let endpoint: HerdrEndpoint
    public let writePolicy: WritePolicy
    public var timeout: TimeInterval = 5

    public init(endpoint: HerdrEndpoint, writePolicy: WritePolicy = .observeOnly) {
        self.endpoint = endpoint
        self.writePolicy = writePolicy
    }

    /// One request, one response, on its own connection (the docs: snapshot on a connection other than the subscription).
    public func call(_ request: HerdrRequest) throws -> [String: Any] { try callCounting(request).0 }

    /// Like `call`, also returning the size of the reply line in bytes.
    public func callCounting(_ request: HerdrRequest) throws -> ([String: Any], Int) {
        if request.isWrite && !writePolicy.allowsWrites(to: endpoint.session) {
            throw HerdrError.writeRefused(session: endpoint.session, method: request.method)
        }
        guard HerdrEndpoint.validSession(endpoint.session) else { throw HerdrError.invalidArgument("session name") }
        let params = try request.params()
        guard let sock = UnixLineSocket(path: endpoint.socketPath) else {
            throw HerdrError.unreachable("no socket at \(endpoint.socketPath)")
        }
        defer { sock.close() }
        guard sock.writeLine(["id": "conn_\(request.method)", "method": request.method, "params": params]) else {
            throw HerdrError.unreachable("write failed")
        }
        guard let line = sock.readLine(timeout: timeout) else {
            let why = sock.timedOut ? "no reply within \(Int(timeout)) s" : "connection closed"
            // The request line is out: for a write, whether it arrived is unknown, which is not the same as Herdr being unreachable.
            throw request.isWrite ? HerdrError.deliveryUnknown(why) : HerdrError.unreachable(why)
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            throw request.isWrite ? HerdrError.deliveryUnknown("the reply was not a JSON object") : HerdrError.malformed("reply is not a JSON object")
        }
        if let err = obj["error"] as? [String: Any] {
            throw HerdrError.rejected(code: (err["code"] as? String) ?? "error", message: (err["message"] as? String) ?? "")
        }
        return (obj, line.count)
    }

    public func snapshot() throws -> Snapshot {
        let obj = try call(.snapshot)
        guard let snap = Snapshot(response: obj) else { throw HerdrError.malformed("no snapshot in reply") }
        return snap
    }

    /// Text of a pane as the server sees it (the text fallback when the stream is unavailable).
    public func readPane(_ pane: String, source: ReadSource = .visible, ansi: Bool = true, lines: Int? = nil) throws -> String {
        let obj = try call(.readPane(pane: pane, source: source, ansi: ansi, lines: lines))
        guard let result = obj["result"] as? [String: Any] else { throw HerdrError.malformed("no result") }
        if let read = result["read"] as? [String: Any], let text = read["text"] as? String { return text }
        if let text = result["text"] as? String { return text }
        throw HerdrError.malformed("no text in pane.read result")
    }

    /// The pane's process ids (`pane.process_info`). Read-only, so it goes through an observe-only session like `readPane`.
    public func paneProcess(_ pane: String) throws -> PaneProcess {
        let obj = try call(.paneProcessInfo(pane: pane))
        guard let result = obj["result"] as? [String: Any], let info = result["process_info"] as? [String: Any] else { throw HerdrError.malformed("no process_info in pane.process_info result") }
        func pid(_ v: Any?) -> Int32? { (v as? Int).flatMap { $0 > 0 ? Int32(exactly: $0) : nil } }
        let foreground = (info["foreground_processes"] as? [[String: Any]])?.compactMap { pid($0["pid"]) } ?? []
        return PaneProcess(shellPID: pid(info["shell_pid"]), foregroundPIDs: foreground)
    }

    public func sendInput(pane: String, text: String, keys: [String] = ["Enter"]) throws {
        _ = try call(.sendInput(pane: pane, text: text, keys: keys))
    }

    /// One key press into a pane (`pane.send_keys`). Behind the same write allow list as `sendInput`, and the key must be on the `ControlKey` list.
    /// Herdr's "ok" means the bytes were written, not that the agent did anything with them.
    public func sendKey(pane: String, key: ControlKey) throws {
        _ = try call(.sendKeys(pane: pane, keys: [key.herdrName]))
    }
}
