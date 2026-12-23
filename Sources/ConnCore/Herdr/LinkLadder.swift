// The link-health ladder (ROADMAP L22): every hop between Conn and what it shows, each ok, failed or unchecked, the first failed one named, each with a
// "since" age. It answers "what is down?" where the status bar's one link state could only say "reconnecting".
//
// The hops, in the order a request travels: the Herdr socket, the Herdr session (snapshot and subscription), the pane stream, the reader's server and the
// organizer's server. A hop that depends on a failed one is `unchecked`, never `ok`, so the first failed hop is the cause.
//
// The ladder reads only what Conn already holds (the store's link, the pane streams' states, the pages' load phases). It never makes a request of its
// own: the reader and the organizer are measured on the owner's Mac and are not probed. A page that was never opened is `unchecked("not opened")`.
import Foundation

public enum Hop: Int, CaseIterable, Sendable {
    case herdrSocket, herdrSession, paneStream, reader, organizer

    public var title: String {
        switch self {
        case .herdrSocket: return "Herdr socket"
        case .herdrSession: return "Herdr session"
        case .paneStream: return "Pane stream"
        case .reader: return "Reader"
        case .organizer: return "Organizer"
        }
    }
}

public enum HopStatus: Equatable, Sendable {
    case ok
    case failed(String)
    case unchecked(String)
    /// A reader or organizer page loaded without a problem, and a page that failed to load. Nothing asks their server again until the page is loaded again, so these say
    /// "last load" and not "ok" or "failed": a server that went down an hour ago still shows the page's last good load, and one that came back still shows its last bad one.
    case loaded
    case loadFailed(String)

    /// The kind alone, which `since` follows: a new reason of the same kind is not a new state.
    public var kind: Kind {
        switch self {
        case .ok, .loaded: return .ok
        case .failed, .loadFailed: return .failed
        case .unchecked: return .unchecked
        }
    }
    public enum Kind: Equatable, Sendable { case ok, failed, unchecked }

    public var reason: String? {
        switch self { case .ok, .loaded: return nil; case .failed(let r), .unchecked(let r), .loadFailed(let r): return r }
    }

    public var word: String {
        switch self {
        case .ok: return "ok"
        case .failed: return "failed"
        case .unchecked: return "unchecked"
        case .loaded: return "last load ok"
        case .loadFailed: return "last load failed"
        }
    }

    /// False for what a page's last load said: it may be old, so the status bar does not name it as the cause of what is wrong now.
    public var isCurrent: Bool {
        switch self { case .loaded, .loadFailed: return false; case .ok, .failed, .unchecked: return true }
    }
}

public struct HopState: Equatable, Sendable {
    public var hop: Hop
    public var status: HopStatus
    /// When this hop took its current kind (ok, failed or unchecked). Conn's own clock.
    public var since: Date
    public init(hop: Hop, status: HopStatus, since: Date) { self.hop = hop; self.status = status; self.since = since }
}

public struct LinkLadder: Equatable, Sendable {
    public var hops: [HopState]
    public init(hops: [HopState] = []) { self.hops = hops }

    public static let empty = LinkLadder()

    public func state(_ hop: Hop) -> HopState? { hops.first { $0.hop == hop } }
    public var firstFailed: HopState? { hops.first { $0.status.kind == .failed } }
    /// The first hop that is failing now, not one whose page last failed to load (that may be long ago).
    public var firstCurrentFailure: HopState? { hops.first { $0.status.kind == .failed && $0.status.isCurrent } }
    public var anyFailed: Bool { firstFailed != nil }

    /// The first failed hop with its age and, unless `reason` is false, why ("Herdr socket failed for 12 s (no socket for session x)"); nil when nothing has failed.
    /// The status bar leaves the reason out (it is one short line) and the ladder keeps it. `currentOnly` leaves out a page whose last load failed: the status bar
    /// names only what is failing now.
    public func headline(now: Date, reason withReason: Bool = true, currentOnly: Bool = false) -> String? {
        guard let f = currentOnly ? firstCurrentFailure : firstFailed else { return nil }
        let age = AgeText.short(now.timeIntervalSince(f.since))
        let why = withReason ? (f.status.reason.map { " (\($0))" } ?? "") : ""
        let what = f.status.isCurrent ? "failed" : "last load failed"
        return "\(f.hop.title) \(what) \(age == "just now" ? "just now" : "for " + age)\(why)"
    }

    /// One row of the ladder: "Herdr socket · failed for 12 s · no socket for session x", "Reader · unchecked · not opened".
    public func line(_ hop: Hop, now: Date) -> String {
        guard let s = state(hop) else { return "\(hop.title) · unchecked" }
        var parts = [hop.title, s.status.word]
        let age = AgeText.short(now.timeIntervalSince(s.since))
        if s.status.kind != .unchecked { parts[1] += age == "just now" ? " just now" : " for \(age)" }
        if let r = s.status.reason { parts.append(r) }
        return parts.joined(separator: " · ")
    }
}

/// Keeps each hop's `since` while its kind stays the same and restarts it when the kind changes. Feed it the five statuses whenever any input moves.
public struct LinkLadderTracker: Equatable, Sendable {
    private var last: [Hop: HopState] = [:]
    public init() {}

    public mutating func update(_ statuses: [Hop: HopStatus], now: Date) -> LinkLadder {
        var hops: [HopState] = []
        for hop in Hop.allCases {
            let status = statuses[hop] ?? .unchecked("not checked")
            let since: Date
            if let prev = last[hop], prev.status.kind == status.kind { since = prev.since } else { since = now }
            let s = HopState(hop: hop, status: status, since: since)
            last[hop] = s
            hops.append(s)
        }
        return LinkLadder(hops: hops)
    }
}

/// Which hop the store's last failure was at (a missing socket, or the session that answered badly), with the reason.
public struct LinkFailure: Equatable, Sendable {
    public var hop: Hop
    public var reason: String
    public init(hop: Hop, reason: String) { self.hop = hop; self.reason = reason }
}

/// A page's load state as the ladder reads it: the app maps its own web box and reader phases onto this.
public enum PageHealth: Equatable, Sendable {
    case notOpened, loading, ready
    case failed(String)
}

/// The input mappers: what each hop reads, as a pure function of what the app already holds.
public enum LadderInputs {
    /// The two Herdr hops from the store's link and its last failure.
    public static func herdr(link: HerdrStore.Link, failure: LinkFailure?) -> (socket: HopStatus, session: HopStatus) {
        switch link {
        case .live: return (.ok, .ok)
        case .fixture: return (.unchecked("fixture data"), .unchecked("fixture data"))
        case .connecting: return (.unchecked("connecting"), .unchecked("connecting"))
        case .reconnecting(let why):
            let f = failure ?? LinkFailure(hop: .herdrSession, reason: why)
            if f.hop == .herdrSocket { return (.failed(f.reason), .unchecked("after the Herdr socket")) }
            return (.ok, .failed(f.reason))
        }
    }

    /// The pane stream, from the two pane sessions (primary and secondary), the stream-or-text verdict and whether the Herdr hops are fine.
    /// `herdrFailed` names the Herdr hop that failed, so the stream reads `unchecked` after it instead of reporting its own stale state.
    public static func stream(primary: PaneSession.State, secondary: PaneSession.State, verdict: StreamVerdict, herdrFailed: Hop?) -> HopStatus {
        if let h = herdrFailed { return .unchecked("after the \(h.title)") }
        switch verdict {
        case .down(let m): return .failed(m)
        case .textOnly(let m): return .unchecked("text panes: \(m)")
        case .ok, .untested: break
        }
        let states = [primary, secondary]
        for s in states {
            switch s {
            case .failed(let r): return .failed(r)
            case .reconnecting(_, let r): return .failed("reconnecting: \(r)")
            default: continue
            }
        }
        if states.contains(.live) { return .ok }
        if states.contains(.starting) { return .unchecked("starting") }
        return .unchecked("no pane open")
    }

    /// A page the app serves from its own web view (the reader or the organizer). `fixture`: a fixture launch has no real server to ask. A loaded page is the page's
    /// last load, not the server's health today: nothing here asks the server.
    public static func page(_ health: PageHealth, fixture: Bool) -> HopStatus {
        if fixture { return .unchecked("fixture data") }
        switch health {
        case .notOpened: return .unchecked("not opened")
        case .loading: return .unchecked("loading")
        case .ready: return .loaded
        case .failed(let r): return .loadFailed(r)
        }
    }

    /// All five hops at once.
    public static func all(link: HerdrStore.Link, failure: LinkFailure?, primary: PaneSession.State, secondary: PaneSession.State,
                           verdict: StreamVerdict, reader: PageHealth, organizer: PageHealth, fixture: Bool) -> [Hop: HopStatus] {
        let h = herdr(link: link, failure: failure)
        var failedHop: Hop?
        if case .failed = h.socket { failedHop = .herdrSocket } else if case .failed = h.session { failedHop = .herdrSession }
        return [.herdrSocket: h.socket, .herdrSession: h.session,
                .paneStream: stream(primary: primary, secondary: secondary, verdict: verdict, herdrFailed: failedHop),
                .reader: page(reader, fixture: fixture), .organizer: page(organizer, fixture: fixture)]
    }
}
