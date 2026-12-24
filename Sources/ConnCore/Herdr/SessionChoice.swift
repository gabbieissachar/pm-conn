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

/// Several sessions of this Mac at once (multi-machine slice H3d; README "Choosing the Herdr session"). Conn shows one session as it always has and can load others beside it, each as a machine of
/// the fleet. The saved list (`SessionMemory`) holds both: the first name is the session shown, the others are the ones ticked in the chooser. Pure rules.
public enum LoadedSessions {
    /// The first `limit` names are loaded; the rest are handed back, so that leaving them out can be said.
    public static func fitting(_ names: [String], limit: Int) -> (loaded: [String], leftOut: [String]) {
        let n = max(0, limit)
        return (Array(names.prefix(n)), Array(names.dropFirst(n)))
    }

    /// The ticked sessions of a saved list, for a launch that shows `shown`. The saved first name is the session that was shown: when it is not the one shown now (it is gone, or `--session` named
    /// another) it is not loaded, so a saved list of one name behaves as it did before there were ticks.
    public static func atLaunch(remembered: [String], shown: String) -> [String] {
        SessionMemory.clean(Array(remembered.dropFirst())).filter { $0 != shown }
    }

    /// The ticked sessions after a person picks `name` to be shown, when `shown` was shown (nil: none was) and `ticked` were loaded beside it. A pick of a ticked session swaps the two, so
    /// nothing the person ticked goes away. Any other pick replaces the shown session and leaves the ticks alone.
    public static func afterPick(_ name: String, shown: String?, ticked: [String]) -> [String] {
        guard let i = ticked.firstIndex(of: name) else { return ticked.filter { $0 != shown } }
        var out = ticked
        if let shown = shown, shown != name { out[i] = shown } else { out.remove(at: i) }
        return SessionMemory.clean(out)
    }

    /// The chooser's rows: Herdr's own, then each ticked session Herdr no longer lists (renamed or deleted), as a stopped one, so it can still be unticked.
    public static func rows(listed: [HerdrSessionInfo], ticked: [String]) -> [HerdrSessionInfo] {
        let names = Set(listed.map(\.name))
        return listed + ticked.filter { !names.contains($0) }.map { HerdrSessionInfo(name: $0, running: false) }
    }

    /// Whether the chooser shows tick boxes: two sessions can be picked, or one is ticked already. With one running session and nothing ticked the list is as it always was.
    public static func offersTicks(listed: [HerdrSessionInfo], ticked: [String]) -> Bool {
        !ticked.isEmpty || listed.filter(\.selectable).count >= 2
    }
}

/// The session chosen last time and the ones ticked beside it, kept as a list of names: the first is the one shown.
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
