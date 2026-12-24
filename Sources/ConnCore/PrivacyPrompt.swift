// An agent that waits on a macOS privacy dialog (README "Waiting on a macOS prompt").
//
// When an agent's command reaches into a folder macOS protects (another app's data, Desktop, Documents, Downloads, a network or removable volume), macOS asks a person whether to allow it, and the
// command waits until someone answers. The agent never sees the dialog and Herdr cannot, so the pane just looks busy. macOS's own privacy daemon (tccd) writes each request to the unified log as three
// lines: a context line that names the service, an attribution line that names the process that asked, and, once the request is answered (at once from an earlier choice, or by a person), a result line.
// Conn reads those lines (`/usr/bin/log stream`, a person's launch only, behind a setting), finds which pane's process tree holds the asking process (the same tree code as the memory line) and marks
// the agent's row "waiting on a macOS prompt" until the result line comes.
//
// The format is Apple's, undocumented and free to change with a macOS update: the parser reads only the fields below and passes over any line it cannot read, so a change makes it see nothing, never crash.
// The three line kinds and the fields were taken from a public reference (Infinitary's privacy watch, read as data and never run) and checked against this Mac's own log by the lab proof (README "Waiting
// on a macOS prompt", which keeps the counts of each run): the context and result lines read in full, and the attribution line comes in four shapes (below), which is why the parser takes the asking
// process from `accessing`, else `requesting`. A line counts only if tccd wrote it: any process may log under any subsystem name, so a line is read only when the log says it came from the system's own
// tccd (`processImagePath`, a path under /System that ends in /tccd, which only the system can write) under the subsystem com.apple.TCC; every line the proof read had that path. A line that fails
// the test is dropped, so another process cannot put a mark on an agent's row by logging a line of its own.
// Everything here is pure: no log, no clock, no process; every race is a test.
import Foundation

/// The log program's arguments: tccd's request lines as JSON, one per line. Read-only.
public enum PrivacyLog {
    public static let program = "/usr/bin/log"
    public static let predicate = #"subsystem == "com.apple.TCC" AND category == "access" AND eventMessage BEGINSWITH "AUTHREQ_""#
    public static let streamArguments = ["stream", "--style", "ndjson", "--predicate", predicate]
    /// The one past read the lab proof makes (Q4 of the plan): what tccd wrote in the last day, counted and never kept.
    public static let proofArguments = ["show", "--last", "1d", "--style", "ndjson", "--predicate", predicate]
}

public enum PrivacyAnswer: Equatable, Sendable {
    case allowed, refused, other
}

public enum PrivacyLogLine: Equatable, Sendable {
    case context(request: String, service: String)
    /// The processes the attribution names: `responsible` (the app macOS holds responsible, the one its dialog names), `accessing` (the process that reached the data) and `requesting` (the process that made
    /// the request). On this Mac's log the line has any of these four shapes: all three, `accessing` and `requesting`, `responsible` and `requesting`, or `requesting` alone. At least one of the last two is there.
    case attribution(request: String, responsible: Int32?, accessing: Int32?, requesting: Int32?)
    case result(request: String, answer: PrivacyAnswer)

    /// The system's own privacy daemon: the only process whose request lines are believed.
    public static func writtenByTccd(_ object: [String: Any]) -> Bool {
        guard (object["subsystem"] as? String) == "com.apple.TCC", let image = object["processImagePath"] as? String else { return false }
        return image.hasPrefix("/System/") && image.hasSuffix("/tccd") && !image.contains("/../")
    }

    /// The patterns, compiled once: a busy Mac logs many request lines a second and each is read on the main thread.
    private static func compile(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
    private static let requestPattern = compile(#"^AUTHREQ_[A-Z]+: msgID=([^,\s]+),"#)
    private static let servicePattern = compile(#"\bservice=([A-Za-z]+)"#)
    private static let authValuePattern = compile(#"\bauthValue=(\d+)"#)
    private static func pidPattern(_ key: String) -> NSRegularExpression { compile("\\b" + key + #"=\{TCCDProcess: [^}]*?\bpid=(\d+)"#) }
    private static let responsiblePattern = pidPattern("responsible")
    private static let accessingPattern = pidPattern("accessing")
    private static let requestingPattern = pidPattern("requesting")

    /// One line of the log's JSON output. nil for anything that is not one of the three kinds (another line, a malformed one, a field that is missing, or a line tccd did not write).
    public static func parse(_ line: String) -> PrivacyLogLine? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        // A line without the marker cannot be one of the three kinds: it is dropped before the JSON is parsed.
        guard trimmed.hasPrefix("{"), trimmed.utf8.count <= 65_536, trimmed.contains("AUTHREQ_"),
              let object = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any],
              writtenByTccd(object),
              let message = object["eventMessage"] as? String,
              let request = capture(requestPattern, in: message) else { return nil }
        if message.hasPrefix("AUTHREQ_CTX:") {
            guard let service = capture(servicePattern, in: message) else { return nil }
            return .context(request: request, service: service)
        }
        if message.hasPrefix("AUTHREQ_ATTRIBUTION:") {
            func pid(_ re: NSRegularExpression) -> Int32? { capture(re, in: message).flatMap { Int32($0) } }
            let accessing = pid(accessingPattern), requesting = pid(requestingPattern)
            guard accessing != nil || requesting != nil else { return nil }
            return .attribution(request: request, responsible: pid(responsiblePattern), accessing: accessing, requesting: requesting)
        }
        if message.hasPrefix("AUTHREQ_RESULT:") {
            guard let value = capture(authValuePattern, in: message) else { return nil }
            return .result(request: request, answer: value == "2" ? .allowed : value == "0" ? .refused : .other)
        }
        return nil
    }

    private static func capture(_ re: NSRegularExpression, in s: String) -> String? {
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges > 1, let g = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[g])
    }
}

/// What the sidebar row says while a request waits.
public enum PrivacyWords {
    public static let waiting = "waiting on a macOS prompt"
}

/// Requests that wait on a person, from the three line kinds. A request counts only after it has lived `patienceSeconds` with no result: macOS answers most from an earlier choice in a few milliseconds
/// and shows no dialog, and those are never shown.
public struct PrivacyPromptTracker: Equatable, Sendable {
    /// Services that ask about files and folders (`kTCCServiceSystemPolicyAppData`, `...AllFiles`, `...DesktopFolder` and the rest). The microphone, camera and the like are Conn's own and never an agent's.
    public static let servicePrefix = "kTCCServiceSystemPolicy"
    public static let patienceSeconds: TimeInterval = 0.5
    /// At most this many requests are held; the oldest go first. A flood of requests (a search that walks a whole disk) cannot grow the table without end.
    public static let maxRequests = 512

    struct Request: Equatable, Sendable {
        var since: TimeInterval
        /// The processes to look for under a pane, the one that reached the data first.
        var pids: [Int32] = []
        /// Looked for in the panes' trees (once), whatever the answer was.
        var looked = false
        var pane: String?
    }
    private var requests: [String: Request] = [:]
    private var order: [String] = []

    public init() {}

    /// The panes with a request that is waiting on a person now.
    public var waitingPanes: Set<String> { Set(requests.values.compactMap { $0.looked ? $0.pane : nil }) }

    public var pendingCount: Int { requests.count }

    public mutating func apply(_ line: PrivacyLogLine, at now: TimeInterval) {
        switch line {
        case let .context(request, service):
            guard service.hasPrefix(Self.servicePrefix), requests[request] == nil else { return }
            requests[request] = Request(since: now)
            order.append(request)
            if order.count > Self.maxRequests { let drop = order.removeFirst(); requests[drop] = nil }
        case let .attribution(request, _, accessing, requesting):
            requests[request]?.pids = [accessing, requesting].compactMap { $0 }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        case let .result(request, _):
            requests[request] = nil
            order.removeAll { $0 == request }
        }
    }

    /// The requests that have waited long enough with no result and are not looked for yet: (request, the asking processes). The caller finds the pane of each and says so with `found`.
    public func due(at now: TimeInterval) -> [(request: String, pids: [Int32])] {
        order.compactMap { id in
            guard let r = requests[id], !r.looked, !r.pids.isEmpty, now - r.since >= Self.patienceSeconds else { return nil }
            return (id, r.pids)
        }
    }

    /// The answer to a look: the pane whose tree holds the asking process, or nil when it is under none (an app of the person's own, not an agent): such a request never shows.
    /// A request that was answered while the look ran is gone and this does nothing.
    public mutating func found(request: String, pane: String?) {
        guard requests[request] != nil else { return }
        requests[request]?.looked = true
        requests[request]?.pane = pane
    }

    /// Ends the wait of every request whose asking processes have all gone. A person who presses Ctrl-C at the command while its dialog is up may leave no result line (the proof's day had one context line more
    /// than result lines), and the row must not stay marked for good. `isAlive` is the kernel's word about a pid; a request with no asking process known yet is left alone.
    public mutating func dropEnded(isAlive: (Int32) -> Bool) {
        for id in order {
            guard let r = requests[id], !r.pids.isEmpty, !r.pids.contains(where: isAlive) else { continue }
            requests[id] = nil
        }
        order.removeAll { requests[$0] == nil }
    }

    /// The log reader ended: no result line will come for anything still open, so no row is left waiting for good.
    public mutating func readerEnded() {
        requests = [:]; order = []
    }
}

public enum PaneOfProcess {
    /// The pane whose process tree holds one of `pids` (the shell itself, or anything below it), the first pid that is under a pane deciding. `roots` are the panes' shells in the order given; the first
    /// that holds it wins. nil: under none.
    public static func find(_ pids: [Int32], roots: [(pane: String, shell: Int32)], table: [ProcessEdge]) -> String? {
        guard !roots.isEmpty else { return nil }
        let tree = ProcessTree(table)
        let trees = roots.map { (pane: $0.pane, members: Set(tree.subtree(of: $0.shell))) }
        for pid in pids where pid > 0 { for t in trees where t.members.contains(pid) { return t.pane } }
        return nil
    }

    public static func find(_ pid: Int32, roots: [(pane: String, shell: Int32)], table: [ProcessEdge]) -> String? { find([pid], roots: roots, table: table) }
}
