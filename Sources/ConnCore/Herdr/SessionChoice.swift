// Which Herdr session Conn opens on. Pure rules, so unit tests cover them without starting the app: the app only supplies the facts (what was asked for, what was chosen last
// time, what Herdr lists now).
//
// The order of the rules is the owner's: an explicit `--session` wins; else the session chosen last time, if it is running; else the only running session, if there is exactly one;
// else Conn asks. There is no built-in default name.
import Foundation

/// What a launch does about its session.
public enum SessionStart: Equatable, Sendable {
    /// Connect to this session.
    case use(String)
    /// Connect to nothing yet and show the chooser, for this reason.
    case ask(SessionAskReason)
}

/// Why Conn asks, with the words the status bar and the chooser show for it.
public enum SessionAskReason: Equatable, Sendable {
    /// No session is running. `gone` is the session chosen last time, when there is one.
    case noneRunning(gone: String?)
    /// Several are running and none of them is the one chosen last time. `gone` is that one, when there is one.
    case several(gone: String?)
    /// Herdr's list could not be read.
    case listFailed(String)

    /// The short line: the status bar's text and the chooser's heading.
    public var title: String {
        switch self {
        case .noneRunning: return "No Herdr session running"
        case .several(let gone): return gone.map { "Session \($0) is not running" } ?? "Choose a Herdr session"
        case .listFailed: return "Could not list Herdr sessions"
        }
    }

    /// One or two plain sentences under the title.
    public var detail: String {
        switch self {
        case .noneRunning(let gone):
            if let gone = gone { return "The session you used last, \(gone), is not running. Start a session in Herdr, then choose it here." }
            return "Start a session in Herdr, then choose it here."
        case .several(let gone):
            if gone != nil { return "Pick one of the running sessions for Conn to show." }
            return "More than one session is running. Pick the one Conn should show."
        case .listFailed(let why): return "\(why). Check that Herdr is installed, then try again."
        }
    }
}

public enum SessionChoice {
    /// The launch rule. `listing` is read only when `explicit` is empty (it is an autoclosure, so an explicit session never asks Herdr for its list). `remembered` is the saved list
    /// (`SessionMemory`): the first one that is running wins. A stopped session, the unnamed default and a name Conn cannot use are never picked.
    public static func start(explicit: String?, remembered: [String], listing: @autoclosure () -> SessionListing) -> SessionStart {
        if let explicit = explicit, !explicit.isEmpty { return .use(explicit) }
        switch listing() {
        case .failed(let why):
            return .ask(.listFailed(why))
        case .sessions(let all):
            let running = all.filter(\.selectable).map(\.name)
            if let hit = remembered.first(where: { running.contains($0) }) { return .use(hit) }
            if running.count == 1 { return .use(running[0]) }
            let gone = remembered.first
            return .ask(running.isEmpty ? .noneRunning(gone: gone) : .several(gone: gone))
        }
    }
}

/// The session chosen last time, kept as a list of names so that loading several sessions at once (a later step) needs no new saved format. One entry today.
public enum SessionMemory {
    /// The preferences key (an array of strings).
    public static let defaultsKey = "conn.herdr.sessions"
    /// A launch on stand-ins (`--fixture`, `--socket-dir`, `--herdr-bin`) keeps its own list, so a pick made there never replaces the real one.
    public static let standInKey = "conn.herdr.sessions.standin"
    /// More names than this are never kept.
    public static let limit = 32

    /// The names a save or a load keeps: usable ones, once each, in order, up to the limit.
    public static func clean(_ names: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for n in names where HerdrSessions.usableName(n) && seen.insert(n).inserted {
            out.append(n)
            if out.count == limit { break }
        }
        return out
    }

    /// What was saved. Anything that is not a list of usable names (an old or hand-edited value) is ignored.
    public static func load(from defaults: UserDefaults, key: String = defaultsKey) -> [String] {
        clean((defaults.array(forKey: key) ?? []).compactMap { $0 as? String })
    }

    /// An empty list removes the key.
    public static func save(_ names: [String], to defaults: UserDefaults, key: String = defaultsKey) {
        let kept = clean(names)
        if kept.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(kept, forKey: key) }
    }
}
