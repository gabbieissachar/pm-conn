// A remote Herdr session reached through a Conn-managed `ssh -N` (multi-machine slice H1; README "A remote Herdr session").
//
// This file is the pure part: what a machine is, which inputs are refused, the one list of ssh arguments, the closed table of tunnel states, how ssh's own words map onto that table,
// and the words the status bar shows. It starts no process, opens no socket and reads no clock, so every safety claim below is a unit test:
//
//   - The tunnel carries ONE thing: Herdr's JSON socket, forwarded with `-L <local socket>:<far socket>` into a folder only Conn writes. Never `-R`, never a shell string,
//     never an option outside the closed set `RemoteTunnelArguments.optionNames`. A forwarded Herdr socket lets whoever holds it type into any pane, because Conn's write policy
//     lives in Conn, so the only direction is: this Mac dials, the far machine answers.
//   - Every input that reaches an argument (the id, the ssh alias, the far session, the far paths, the local path) is checked first, and anything outside its pattern is refused with
//     a reason before any process exists. A leading `-` is never allowed, so an input cannot be read as an option.
//   - The states are a closed table. The stderr patterns are matched against OpenSSH's messages as its documentation shows them and are NOT proved against a real ssh: The owner's hand
//     checks settle them (slices.md, M8). An unrecognised line is "not reachable", never a guess.
import Foundation

/// Why a machine, an alias or a path is not accepted. Nothing starts when one of these is thrown.
public struct RemoteTunnelRefusal: Error, Equatable, CustomStringConvertible, Sendable {
    public var reason: String
    public init(_ reason: String) { self.reason = reason }
    public var description: String { reason }
}

/// One remote machine, as the launch names it (`--remote ID=ALIAS:SESSION[:FARSOCKET]`).
public struct RemoteMachineSpec: Equatable, Sendable {
    /// The machine id, under the node's rule (`MachineID.valid`). For example `mac` or `mbp`.
    public var id: String
    /// What a person reads for the machine (at most 40 characters); the id when none is given.
    public var label: String
    /// A plain alias from the person's own ssh config. Conn never takes a host name, a user or a port: the alias carries them.
    public var alias: String
    /// The Herdr session on the far machine.
    public var farSession: String
    /// The `herdr` executable on the far machine, absolute; nil runs `herdr` from the remote login's PATH. Only the discovery command uses it.
    public var farHerdrBin: String?
    /// The far session's socket, absolute. Given: the discovery command is skipped.
    public var farSocket: String?

    public init(id: String, label: String? = nil, alias: String, farSession: String, farHerdrBin: String? = nil, farSocket: String? = nil) {
        self.id = id
        self.label = label ?? id
        self.alias = alias
        self.farSession = farSession
        self.farHerdrBin = farHerdrBin
        self.farSocket = farSocket
    }

    /// nil when the spec is acceptable, else why not (the first problem).
    public var problem: String? {
        if !RemoteTunnel.validID(id) { return "The machine id \"\(RemoteTunnel.shown(id))\" is not allowed: a lower-case letter, then up to 15 lower-case letters, digits or dashes" }
        if label.isEmpty || label.count > 40 || RemoteTunnel.hasControl(label) { return "The machine label must be 1 to 40 characters with no control characters" }
        if !RemoteTunnel.validAlias(alias) { return "The ssh alias \"\(RemoteTunnel.shown(alias))\" is not allowed: 1 to 64 letters, digits, or . _ @ -, and not starting with a dash" }
        if !RemoteTunnel.validFarSession(farSession) { return "The far Herdr session name \"\(RemoteTunnel.shown(farSession))\" is not allowed: 1 to 64 letters, digits, or . _ -, and not starting with a dash" }
        if let bin = farHerdrBin, !RemoteTunnel.validFarPath(bin) { return "The far herdr command must be an absolute path made of letters, digits, or . _ / @ -" }
        if let sock = farSocket, !RemoteTunnel.validFarPath(sock) { return "The far socket must be an absolute path made of letters, digits, or . _ / @ -" }
        return nil
    }

    /// The spec, or the reason it is refused.
    public func validated() throws -> RemoteMachineSpec {
        if let p = problem { throw RemoteTunnelRefusal(p) }
        return self
    }

    /// `ID=ALIAS:SESSION` or `ID=ALIAS:SESSION:FARSOCKET`: the value of `--remote`. Splits on the two colons only (none of the parts may hold one), so a hostile value cannot add a field.
    public static func parse(flag value: String) -> Result<RemoteMachineSpec, RemoteTunnelRefusal> {
        let sides = value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard sides.count == 2, !sides[0].isEmpty else { return .failure(RemoteTunnelRefusal("--remote takes ID=ALIAS:SESSION, for example mbp=my-macbook:work")) }
        let parts = sides[1].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 || parts.count == 3 else { return .failure(RemoteTunnelRefusal("--remote takes ID=ALIAS:SESSION or ID=ALIAS:SESSION:FARSOCKET")) }
        let spec = RemoteMachineSpec(id: sides[0], alias: parts[0], farSession: parts[1], farSocket: parts.count == 3 ? parts[2] : nil)
        if let p = spec.problem { return .failure(RemoteTunnelRefusal(p)) }
        return .success(spec)
    }
}

public enum RemoteTunnel {
    /// The longest socket path Conn binds or connects to. macOS keeps 104 bytes in `sun_path`; this leaves room.
    public static let maxSocketPathBytes = 100

    // Every pattern below also refuses a control character: ICU's `$` matches before a final newline, so a regular expression alone lets "host\n" through.
    public static func validID(_ s: String) -> Bool { !hasControl(s) && MachineID.valid(s) }

    public static func validAlias(_ s: String) -> Bool {
        !hasControl(s) && !s.hasPrefix("-") && s.range(of: "^[A-Za-z0-9_.@-]{1,64}$", options: .regularExpression) != nil
    }

    public static func validFarSession(_ s: String) -> Bool { !hasControl(s) && !s.hasPrefix("-") && HerdrEndpoint.validSession(s) }

    /// A path on the far machine: absolute, plain characters only (it ends up in a remote command line and in `-L`, where a colon, a space or a quote would change its meaning).
    public static func validFarPath(_ s: String) -> Bool { !hasControl(s) && s.range(of: "^/[A-Za-z0-9_./@-]{1,200}$", options: .regularExpression) != nil }

    /// The local socket path: absolute, at most 100 bytes, no colon (the `-L` separator) and no control character. A space is allowed because `Application Support` holds one.
    public static func validLocalSocket(_ s: String) -> Bool {
        !hasControl(s) && s.utf8.count <= maxSocketPathBytes && s.range(of: "^/[A-Za-z0-9_./@ -]{1,200}$", options: .regularExpression) != nil
    }

    static func hasControl(_ s: String) -> Bool { s.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f } }

    /// A value as it may appear in a message: printable, short.
    static func shown(_ s: String) -> String { sanitize(s, limit: 40) }

    /// Text from outside (ssh's stderr, a name) for a message a person reads: control characters become spaces, runs of spaces collapse, the result is capped.
    public static func sanitize(_ s: String, limit: Int = 120) -> String {
        var out = ""
        for u in s.unicodeScalars { out.unicodeScalars.append(u.value < 0x20 || u.value == 0x7f ? " " : u) }
        let words = out.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return words.count > limit ? String(words.prefix(limit - 1)) + "\u{2026}" : words
    }
}

/// Which program plays `ssh`. The real `/usr/bin/ssh` only ever starts for a person's own launch; a scripted launch (a check, a fixture, a lab) takes the stand-in named by `CONN_REMOTE_SSH`, and
/// without one it starts nothing. A person's own launch ignores `CONN_REMOTE_SSH`, so a stray variable can never swap the program there.
public struct RemoteSSHChoice: Equatable, Sendable {
    public var executable: String
    /// The person's own ssh may use their agent (BatchMode, ForwardAgent off); a stand-in never gets it.
    public var keepAgent: Bool

    public static let real = "/usr/bin/ssh"

    public static func resolve(scripted: Bool, standIn: String?, isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> Result<RemoteSSHChoice, RemoteTunnelRefusal> {
        if !scripted { return .success(RemoteSSHChoice(executable: real, keepAgent: true)) }
        guard let path = standIn, !path.isEmpty else {
            return .failure(RemoteTunnelRefusal("A scripted launch starts no real ssh: set CONN_REMOTE_SSH to the stand-in (tools/fake-ssh-relay.py)"))
        }
        guard path.hasPrefix("/"), isExecutable(path) else { return .failure(RemoteTunnelRefusal("CONN_REMOTE_SSH is not an executable file with an absolute path")) }
        return .success(RemoteSSHChoice(executable: path, keepAgent: false))
    }
}

// MARK: - The ssh argument list

/// The one place that builds the ssh command lines. Pure functions of validated inputs; the supervisor never assembles an argument by hand.
public enum RemoteTunnelArguments {
    /// The option set every ssh this work starts shares (`slices.md`, "Contracts between slices"), in the order they are passed. The same names are kept by the reader's link supervisor and the
    /// bridge; each has a test that asserts its list.
    public static let sharedOptions: [(name: String, value: String)] = [
        ("BatchMode", "yes"),               // never prompt: a sign-in need is a state, not a question
        ("StrictHostKeyChecking", "yes"),   // never accept a host key
        ("ForwardAgent", "no"),
        ("ForwardX11", "no"),
        ("ExitOnForwardFailure", "yes"),
        ("ServerAliveInterval", "10"),
        ("ServerAliveCountMax", "3"),
        ("ConnectTimeout", "8"),
    ]

    /// What this tunnel adds. A stale socket after an unclean exit would block the next forward, and the folder is Conn's own, so unlinking it is safe. The alias is the person's own ssh config entry, which
    /// may turn on connection sharing (`ControlMaster auto`, `ControlPersist`): the child would then hand its forward to a background master it does not own, exit at once, and outlive `stop()`. These
    /// four options keep the child the only owner of its forward and its process. (A `RemoteForward` or `LocalForward` line inside the alias's own config cannot be cleared without also clearing our
    /// `-L`: that stays the person's own config, and the owner's hand check looks at it.)
    public static let tunnelOptions: [(name: String, value: String)] = [
        ("StreamLocalBindUnlink", "yes"),
        ("ControlMaster", "no"),
        ("ControlPath", "none"),
        ("ControlPersist", "no"),
        ("PermitLocalCommand", "no"),
    ]

    /// Every `-o` name this module ever passes: a closed set, asserted by a test.
    public static var optionNames: [String] { (sharedOptions + tunnelOptions).map(\.name) }

    private static var optionArguments: [String] { (sharedOptions + tunnelOptions).flatMap { ["-o", "\($0.name)=\($0.value)"] } }

    /// `ssh -N -T <options> -L <local>:<far> <alias>`. Throws a refusal (and builds nothing) for any input outside its pattern.
    public static func tunnel(spec: RemoteMachineSpec, localSocket: String, farSocket: String) throws -> [String] {
        try check(spec)
        guard RemoteTunnel.validLocalSocket(localSocket) else { throw RemoteTunnelRefusal("The local socket path is not allowed (absolute, at most \(RemoteTunnel.maxSocketPathBytes) bytes, no colon)") }
        guard RemoteTunnel.validFarPath(farSocket) else { throw RemoteTunnelRefusal("The far socket must be an absolute path made of letters, digits, or . _ / @ -") }
        return ["-N", "-T"] + optionArguments + ["-L", "\(localSocket):\(farSocket)", spec.alias]
    }

    /// The question that learns the far socket: `ssh -T <options> <alias> <herdr> session list --json`. Same options, no forward. The remote shell reads the command words, so every one is
    /// a validated plain token.
    public static func discovery(spec: RemoteMachineSpec) throws -> [String] {
        try check(spec)
        return ["-T"] + optionArguments + [spec.alias, spec.farHerdrBin ?? "herdr", "session", "list", "--json"]
    }

    /// Where the alias goes, as ssh reads its own config: `ssh -G <options> <alias>`. It connects to nothing and runs nothing on the far machine. The remembered sending choice is
    /// bound to its answer (`SendingIdentity`).
    public static func configDump(spec: RemoteMachineSpec) throws -> [String] {
        try check(spec)
        return ["-G"] + optionArguments + [spec.alias]
    }

    private static func check(_ spec: RemoteMachineSpec) throws { if let p = spec.problem { throw RemoteTunnelRefusal(p) } }

    /// The far socket named in the answer to `herdr session list --json` for `session`: its `socket_path`, if that session is running and the path passes the far path rule. nil otherwise.
    public static func farSocket(fromSessionList data: Data, session: String) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let body = (root["result"] as? [String: Any]) ?? root
        for case let row as [String: Any] in (body["sessions"] as? [Any]) ?? [] {
            guard (row["name"] as? String) == session, (row["running"] as? Bool) == true, let path = row["socket_path"] as? String, RemoteTunnel.validFarPath(path) else { continue }
            return path
        }
        return nil
    }
}

// MARK: - Where the local socket lives

/// The private folder of the tunnels, and the socket path inside it. One subfolder per machine and per Conn copy (a short random instance id per launch), so a second copy never takes the
/// first one's socket path; `StreamLocalBindUnlink=yes` would otherwise let it.
public struct RemoteTunnelPlace: Equatable, Sendable {
    /// Plays the part of Herdr's session folder: it holds `<session>/herdr.sock`. Not Herdr's own folder: Herdr never looks here, so unlinking a stale socket is safe, and a plain Herdr client
    /// can never start an empty server for the tunnel's name.
    public var directory: String
    /// `<machine>-<instance>`.
    public var session: String
    public var socketPath: String { "\(directory)/\(session)/herdr.sock" }

    /// Six lower-case hex digits.
    public static func newInstanceID() -> String { String(format: "%06x", UInt32.random(in: 0..<0x1000000)) }

    /// `support` is the Application Support folder (`~/Library/Application Support`). When the socket path would pass 100 bytes the place moves to `/tmp/conn-<uid>`. Throws when even that is
    /// too long (cannot happen for a valid machine id).
    public static func make(machine: String, instance: String, support: String, uid: UInt32) throws -> RemoteTunnelPlace {
        guard RemoteTunnel.validID(machine), instance.range(of: "^[0-9a-f]{6}$", options: .regularExpression) != nil else { throw RemoteTunnelRefusal("The machine id or the instance id is not allowed") }
        let session = "\(machine)-\(instance)"
        let preferred = RemoteTunnelPlace(directory: support + "/Conn/tunnels", session: session)
        if RemoteTunnel.validLocalSocket(preferred.socketPath) { return preferred }
        let fallback = RemoteTunnelPlace(directory: "/tmp/conn-\(uid)", session: session)
        guard RemoteTunnel.validLocalSocket(fallback.socketPath) else { throw RemoteTunnelRefusal("No private folder gives a socket path under \(RemoteTunnel.maxSocketPathBytes) bytes") }
        return fallback
    }

    /// The place whose socket is `socketPath`, or nil unless the path has a shape `make` builds: `.../Conn/tunnels/<machine>-<instance>/herdr.sock` or `/tmp/conn-<uid>/<machine>-<instance>/herdr.sock`.
    /// A receipt is a file on disk, so its path is checked here before anything is removed there: Herdr's own `herdr.sock`, in a folder whose name looks alike, is not one of these.
    public static func of(socketPath: String, uid: UInt32) -> RemoteTunnelPlace? {
        guard RemoteTunnel.validLocalSocket(socketPath) else { return nil }
        var parts = socketPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, !parts.contains(where: { $0 == "." || $0 == ".." }), parts.removeLast() == "herdr.sock" else { return nil }
        let session = parts.removeLast()
        guard session.range(of: "-[0-9a-f]{6}$", options: .regularExpression) != nil, RemoteTunnel.validID(String(session.dropLast(7))) else { return nil }
        let directory = "/" + parts.joined(separator: "/")
        guard directory.hasSuffix("/Conn/tunnels") || directory == "/tmp/conn-\(uid)" else { return nil }
        return RemoteTunnelPlace(directory: directory, session: session)
    }
}

// MARK: - The states

/// What a reachable remote Herdr said about itself in answer to `ping`. Every field may be missing: the real Herdr's reply is read tolerantly.
public struct RemoteHerdrInfo: Equatable, Sendable {
    public var version: String?
    public var protocolVersion: Int?
    public var endpointGeneration: Int?
    public init(version: String? = nil, protocolVersion: Int? = nil, endpointGeneration: Int? = nil) {
        self.version = version; self.protocolVersion = protocolVersion; self.endpointGeneration = endpointGeneration
    }

    /// The `result` of a `ping` answer.
    public init(pingResult result: [String: Any]) {
        version = result["version"] as? String
        protocolVersion = result["protocol"] as? Int
        endpointGeneration = result["endpoint_protocol_generation"] as? Int
    }
}

/// The closed table of tunnel states. Conn's sidebar sees only `isUp` (the contract's `up` and `down`); the status bar sees the words.
public enum RemoteTunnelState: Equatable, Sendable {
    /// Starting, for up to 20 seconds.
    case connecting
    /// A `ping` through the tunnel was answered, and the snapshot has the shape Conn knows.
    case up(RemoteHerdrInfo)
    /// ssh said permission denied in BatchMode: retried every 30 seconds, never prompted.
    case signInNeeded
    /// ssh named an unknown or changed host key: stopped. Conn never accepts a key and never edits `known_hosts`.
    case hostKeyProblem
    /// The tunnel is up but the far socket answers nothing: Herdr is not running there (the channel closed at once, three times in a row).
    case herdrNotRunning
    /// Anything unrecognised, with the last line ssh said (sanitised, capped).
    case notReachable(since: Date, detail: String)
    /// A snapshot without `panes`: a Herdr that speaks a shape Conn does not know.
    case unknownReply
    /// The configuration is not allowed: nothing started.
    case refused(String)

    public var isUp: Bool { if case .up = self { return true }; return false }

    /// A state the person can act on with a click (Reconnect): everything but a working or still-starting tunnel.
    public var offersReconnect: Bool {
        switch self { case .up, .connecting: return false; default: return true }
    }
}

// MARK: - ssh's own words

/// What ssh's stderr says, as a closed table.
public enum RemoteStderrClass: Equatable, Sendable {
    case signInNeeded
    case hostKeyProblem
    /// `channel N: open failed: connect failed: No such file or directory`: the forward is up and the far socket is not there.
    case farSocketMissing
    /// Anything else, with its sanitised last line (empty if there was none).
    case other(String)

    /// Classify the lines ssh wrote. The host key rule is checked first (its message also says "verification failed", and a changed key is the one thing never to retry), then sign-in. The
    /// `channel N: open failed` lines a live tunnel prints for every connection its far socket refuses are not what ended the process, so they are set apart: they alone (and saying "no such file")
    /// mean the far socket is missing, and otherwise they never decide the class. The patterns are OpenSSH's documented messages, matched case-insensitively; they are not proved against a real ssh.
    public static func classify(_ lines: [String]) -> RemoteStderrClass {
        let channel = lines.filter { $0.lowercased().contains("open failed") }
        let rest = lines.filter { !$0.lowercased().contains("open failed") }
        let text = rest.joined(separator: "\n").lowercased()
        let hostKey = ["host key verification failed", "remote host identification has changed", "no host key is known for", "no ecdsa host key is known", "no ed25519 host key is known",
                       "no rsa host key is known", "offending key", "host key for", "man-in-the-middle"]
        if hostKey.contains(where: { text.contains($0) }) { return .hostKeyProblem }
        let signIn = ["permission denied", "no more authentication methods", "too many authentication failures", "authentication failed"]
        if signIn.contains(where: { text.contains($0) }) { return .signInNeeded }
        let lastRest = rest.map { RemoteTunnel.sanitize($0) }.last { !$0.isEmpty }
        if let last = lastRest { return .other(last) }
        if let c = channel.last {
            return c.lowercased().contains("no such file") ? .farSocketMissing : .other(RemoteTunnel.sanitize(c))
        }
        return .other("")
    }
}

// MARK: - The words of the status bar

public enum RemoteStatusText {
    /// The words after the dot: `mbp · tunnel up · Herdr sending: off`. A failure says its plain reason.
    public static func reason(for state: RemoteTunnelState, alias: String? = nil, timeZone: TimeZone = .current) -> String {
        switch state {
        case .connecting: return "connecting"
        case .up(let info): return "tunnel up" + (info.version.map { " (Herdr \($0))" } ?? "")
        case .signInNeeded: return "sign-in needed" + (alias.map { ": run ssh \($0) in a terminal once, then reconnect" } ?? "")
        case .hostKeyProblem: return "host key problem: check the key in a terminal; Conn never accepts a key"
        case .herdrNotRunning: return "Herdr is not running there"
        case .notReachable(let since, let detail):
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone; f.dateFormat = "HH:mm"
            return "not reachable since \(f.string(from: since))" + (detail.isEmpty ? "" : " (\(detail))")
        case .unknownReply: return "Herdr answers in a shape Conn does not know"
        case .refused(let why): return "not started: \(why)"
        }
    }

    /// The whole line: `<id> · <reason> · Herdr sending: off` (or `Herdr sending: on`).
    public static func line(id: String, state: RemoteTunnelState, alias: String? = nil, sending: Bool = false, timeZone: TimeZone = .current) -> String {
        "\(id) \u{00b7} \(reason(for: state, alias: alias, timeZone: timeZone)) \u{00b7} \(sending ? "Herdr sending: on" : "Herdr sending: off")"
    }
}
