// The rules of the embedded Herdr client lens (ROADMAP N5), as plain values: no AppKit, no clock of their own, so unit tests cover them without a window.
//
// The lens is Herdr's own client in a pty (`FallbackTerminalController`) beside Conn's sidebar. Four decisions are made here and carried out by the app:
//   - the size of the fleet: Herdr gives every agent the size of its one client, so the Conn pane area decides the terminal size of every agent (`ClientFleetFit`), a drag
//     of the window must not resize the whole fleet dozens of times (`ClientFitDebounce`), and at 64 columns or fewer Herdr draws its phone layout (the guard);
//   - the keyboard: keys and mouse typed into the client go to the focused agent, which breaks the one-write-path safety model, so the client is locked until the owner takes
//     the keyboard (`ClientKeyboardLock`): the lock drops key and mouse events before they reach the client, and Command chords stay Conn's;
//   - when the client exists: only while the lens is showing (`ClientLensAttach`), because Firstmate counts an attached client as the captain's foreground viewer;
//   - how the sidebar follows the client (`HerdrClientFocusFollower` in ClientNavigation.swift, its follow mode).
import Foundation
import CoreGraphics

/// A terminal size in cells.
public struct ClientGrid: Equatable, Sendable {
    public var cols: Int
    public var rows: Int
    public init(cols: Int, rows: Int) { self.cols = cols; self.rows = rows }
}

public enum ClientFleetFit {
    /// At 64 columns and fewer Herdr draws its phone layout whatever `mobile_width_threshold` says, and from 65 it draws the desktop screen (lab run A, check 6, 150 and 80 columns
    /// too; README "Herdr client mode"): the lens never sizes the client under 65.
    public static let minimumColumns = 65
    /// A view with fewer rows than this is not a screen: the client is left at its last size.
    public static let minimumRows = 4

    public enum Fit: Equatable, Sendable {
        case grid(ClientGrid)
        /// The area holds fewer than `minimumColumns` columns. `missingPoints` is how much wider it must be.
        case tooNarrow(columns: Int, missingPoints: CGFloat)
        case tooShort(rows: Int)
    }

    /// The whole cells that fit the area. `cellWidth` and `cellHeight` are one cell of the client's font as SwiftTerm measures it, so the grid is exact: a view that is
    /// `cols * cellWidth` wide holds `cols` columns. A half point of slack keeps a width that is a whole number of cells from landing one cell short.
    public static func fit(areaWidth: CGFloat, areaHeight: CGFloat, cellWidth: CGFloat, cellHeight: CGFloat) -> Fit {
        guard areaWidth > 0, areaHeight > 0, cellWidth > 0, cellHeight > 0 else { return .tooNarrow(columns: 0, missingPoints: CGFloat(minimumColumns) * max(cellWidth, 1)) }
        let cols = Int(((areaWidth + 0.5) / cellWidth).rounded(.down))
        let rows = Int(((areaHeight + 0.5) / cellHeight).rounded(.down))
        if cols < minimumColumns { return .tooNarrow(columns: cols, missingPoints: CGFloat(minimumColumns) * cellWidth - areaWidth) }
        if rows < minimumRows { return .tooShort(rows: rows) }
        return .grid(ClientGrid(cols: cols, rows: rows))
    }

    /// What the header says for a fit that cannot be used (nil for a grid).
    public static func notice(for fit: Fit) -> String? {
        switch fit {
        case .grid: return nil
        case .tooNarrow(let cols, let missing):
            return "Too narrow for Herdr's screen: it needs \(minimumColumns) columns and this has \(cols). Make the window about \(Int(missing.rounded(.up))) points wider, or hide a column."
        case .tooShort(let rows): return "Too short for Herdr's screen: it needs \(minimumRows) rows and this has \(rows)."
        }
    }
}

/// Holds the client at its last grid while the area changes, and commits a new grid once after a quiet period, so a window drag is one resize of the whole fleet.
/// The first grid is committed at once. A drag that never goes quiet commits at most once every `maxWait` (the screen keeps up with a long drag without following every step).
public struct ClientFitDebounce: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case none
        /// Resize the client to this grid now.
        case apply(ClientGrid)
        /// Ask again at this time (`tick`).
        case wait(until: Date)
    }

    public var delay: TimeInterval
    public var maxWait: TimeInterval
    /// The grid the client was last resized to.
    public private(set) var committed: ClientGrid?
    /// The newest grid the area asked for that has not been committed.
    public private(set) var pending: ClientGrid?
    private var pendingSince: Date?
    private var lastChange: Date?

    /// 250 ms is the shortest delay the lab tried (N4 check 2) that made a 40-step drag one resize of the fleet.
    public init(delay: TimeInterval = 0.25, maxWait: TimeInterval = 2) { self.delay = delay; self.maxWait = maxWait }

    /// The area now holds `grid`.
    public mutating func observe(_ grid: ClientGrid, at now: Date) -> Action {
        guard let current = committed else { committed = grid; pending = nil; pendingSince = nil; lastChange = nil; return .apply(grid) }
        if grid == current {
            // The drag came back to where the client already is: nothing to commit.
            pending = nil; pendingSince = nil; lastChange = nil
            return .none
        }
        if pending == nil { pendingSince = now }
        pending = grid
        lastChange = now
        return .wait(until: due(now: now))
    }

    /// The timer asked for fired.
    public mutating func tick(at now: Date) -> Action {
        guard let p = pending else { return .none }
        let when = due(now: now)
        if now >= when { committed = p; pending = nil; pendingSince = nil; lastChange = nil; return .apply(p) }
        return .wait(until: when)
    }

    /// Fit fleet to window: commit the newest grid at once, even if it is the one the client already has (the app decides how to make Herdr see it). nil when no grid is known.
    public mutating func fitNow(_ grid: ClientGrid?, at now: Date) -> ClientGrid? {
        guard let g = grid ?? pending ?? committed else { return nil }
        committed = g; pending = nil; pendingSince = nil; lastChange = nil
        return g
    }

    /// Forget everything, as when the client ends: the next grid is a first one again.
    public mutating func reset() { committed = nil; pending = nil; pendingSince = nil; lastChange = nil }

    private func due(now: Date) -> Date {
        let quiet = (lastChange ?? now).addingTimeInterval(delay)
        let limit = (pendingSince ?? now).addingTimeInterval(maxWait)
        return min(quiet, limit)
    }
}

/// What an input event is, as far as the lock cares.
public enum ClientInput: Equatable, Sendable {
    /// A key press, release or modifier change. `command` is true when Command is held.
    case key(command: Bool)
    /// A mouse button, a drag, or a mouse move.
    case pointer
    /// The scroll wheel or a trackpad scroll.
    case wheel
}

/// The bytes a terminal sends a program for one mouse event (the reports Herdr's client asks for when it turns mouse reporting on). The lens drops them while the keyboard is locked,
/// as a second layer behind the event filter: SwiftTerm feeds hover motion to its view from a monitor of its own, so an event dropped in front of the view is not enough for motion.
/// A key, a terminal reply (device attributes, a cursor position, a focus report) and plain text are never reports.
public enum ClientMouseReport {
    public static func isReport(_ data: ArraySlice<UInt8>) -> Bool {
        let b = Array(data)
        guard b.count >= 6, b[0] == 0x1b, b[1] == 0x5b else { return false }
        let last = b[b.count - 1]
        func digitsAndSemicolons(_ range: Range<Int>) -> (ok: Bool, semicolons: Int) {
            var semis = 0
            for i in range {
                if b[i] == 0x3b { semis += 1 } else if b[i] < 0x30 || b[i] > 0x39 { return (false, semis) }
            }
            return (true, semis)
        }
        switch b[2] {
        case 0x3c:                       // SGR and SGR pixel: ESC [ < button ; x ; y M (press, motion, wheel) or m (release)
            guard last == 0x4d || last == 0x6d else { return false }
            let d = digitsAndSemicolons(3..<(b.count - 1))
            return d.ok && d.semicolons == 2
        case 0x4d:                       // X10 and UTF-8: ESC [ M then three coded bytes
            return b.count >= 6
        case 0x30...0x39:                // urxvt: ESC [ button ; x ; y M
            guard last == 0x4d else { return false }
            let d = digitsAndSemicolons(2..<(b.count - 1))
            return d.ok && d.semicolons == 2
        default:
            return false
        }
    }
}

/// The keyboard of the embedded client: locked until the owner takes it (decision Q6). While locked the lens drops every key and every mouse event aimed at the client before it
/// reaches the client's pty, because the client would pass them on to the focused agent. Command chords are never dropped: they are Conn's (README "Keyboard ownership"), and the
/// client never receives them anyway. Conn's own typed navigation bytes do not pass through this at all.
public struct ClientKeyboardLock: Equatable, Sendable {
    public enum Decision: Equatable, Sendable { case pass, drop }

    /// True once the owner has taken the keyboard. A new lock is locked: every attach starts locked.
    public private(set) var taken = false
    public init() {}

    public mutating func take() { taken = true }
    public mutating func giveBack() { taken = false }
    public mutating func toggle() { taken.toggle() }

    /// What to do with an event. `onClient` is whether the event is aimed at the client's view (a key while the view has the keyboard, a pointer event over it); anything else is not ours.
    public func decide(_ input: ClientInput, onClient: Bool) -> Decision {
        guard onClient, !taken else { return .pass }
        switch input {
        case .key(let command): return command ? .pass : .drop
        case .pointer, .wheel: return .drop
        }
    }

    /// The chip in the header.
    public var label: String { taken ? "Keyboard is yours" : "Keyboard locked" }
    public var hint: String { taken ? "Keys and mouse go to the focused agent. Cmd+L locks it again." : "Keys and mouse are not sent to the agent. Cmd+L takes the keyboard." }
    /// The menu item: what it does.
    public var menuTitle: String { taken ? "Give the Keyboard Back" : "Take the Keyboard" }
}

/// When the Herdr client exists: only while the lens shows.
public enum ClientLensAttach {
    public enum Action: Equatable, Sendable { case attach, detach, none }

    /// How long the lens may stay hidden before its client is detached: a quick switch to another view and back does not drop the client's own scroll position.
    public static let hideGrace: TimeInterval = 5

    /// `showing`: the Herdr client view is on, Watch is off, Conn's window is visible and the app is not hidden. `stoppedByPerson`: the owner pressed Stop (Attach clears it).
    /// `scripted`: a check, a capture or a test launch, which never attaches a client. `hiddenFor`: seconds since the lens stopped showing (nil while it shows).
    public static func action(showing: Bool, running: Bool, stoppedByPerson: Bool, scripted: Bool, hiddenFor: TimeInterval?) -> Action {
        if showing {
            return (!running && !stoppedByPerson && !scripted) ? .attach : .none
        }
        guard running else { return .none }
        return (hiddenFor ?? 0) >= hideGrace ? .detach : .none
    }

    /// Seconds until a hidden lens's client is detached, or nil when there is nothing to wait for.
    public static func detachesIn(showing: Bool, running: Bool, hiddenFor: TimeInterval?) -> TimeInterval? {
        guard !showing, running else { return nil }
        return max(0, hideGrace - (hiddenFor ?? 0))
    }
}
