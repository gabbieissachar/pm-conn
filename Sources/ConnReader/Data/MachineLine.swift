// The words for each linked machine of the merged index, for Conn's window toolbar. A port of `line()` in the reader page's
// `prototype/machines.js`: the same texts and tones, so change the two together. The toolbar has room for a name and a state only,
// so it shows `badge` or `short` and keeps the page's whole `text` for the tooltip. A long machine name is what gives way when the
// words have too little room, never the state. Foundation only: macOS and iOS.
import Foundation

public struct MachineLine: Equatable, Sendable {
    public enum Tone: String, Equatable, Sendable { case ok, warn, bad }

    public let id: String
    /// The page's whole line, for example "sigma-1 · up · 1 session".
    public let text: String
    /// The machine's whole name, and what `badge` and `short` put after it.
    let name: String
    let badgeState: String
    let shortState: String
    public let tone: Tone
    /// What a tooltip adds (empty when there is nothing to add).
    public let title: String

    /// What the toolbar shows: name, state, and for a machine that is up its sessions or for one that is down since when.
    public var badge: String { "\(brief) · \(badgeState)" }
    /// Name and state only, for a narrow window.
    public var short: String { "\(brief) · \(shortState)" }
    /// A very long name is shortened in the toolbar however much room there is; the tooltip has it whole.
    private var brief: String { name.count > 20 ? Self.shortened(name, to: 20) : name }

    /// One line for every machine that is not the one that wrote the index, in the block's order.
    public static func lines(_ machines: [MachineStatus], timeZone: TimeZone = .current) -> [MachineLine] {
        machines.filter { !$0.isSelf }.map { line($0, timeZone: timeZone) }
    }

    /// The toolbar's one string; `short` for a narrow window. `fits` says whether a string has room there. The state is never cut:
    /// when the machines together are too long, it gives each one's name and state only, and when that is still too long it names
    /// the worst one and counts the others. When even one machine's words have no room, its name is shortened until they do.
    public static func bar(_ lines: [MachineLine], short: Bool = false, fits: (String) -> Bool = { _ in true }) -> String {
        let prefix = short ? "" : "Linked machines: "
        guard let worst = lines.first(where: { $0.tone == .bad }) ?? lines.first(where: { $0.tone == .warn }) ?? lines.first else { return prefix }
        var more = ""
        if lines.count > 1 {
            let limit = short ? 30 : 48
            let states = lines.map(\.short).joined(separator: "; ")
            for all in [short ? states : lines.map(\.badge).joined(separator: "; "), states] where all.count <= limit && fits(prefix + all) {
                return prefix + all
            }
            more = " + \(lines.count - 1) more"
        }
        // One machine alone says what `badge` says; one that stands for the others has room for its state only.
        let state = short || lines.count > 1 ? worst.shortState : worst.badgeState
        var all = prefix + (short || lines.count > 1 ? worst.short : worst.badge) + more
        // At 3 characters ("a…z") the name has given all it can.
        var length = min(worst.name.count - 1, 20)
        while length >= 3, !fits(all) {
            all = "\(prefix)\(shortened(worst.name, to: length)) · \(state)\(more)"
            length -= 1
        }
        return all
    }

    /// `length` characters with the middle left out, so that names which differ at their end still do.
    static func shortened(_ name: String, to length: Int) -> String {
        let kept = length - 1
        return String(name.prefix(kept - kept / 2)) + "…" + String(name.suffix(kept / 2))
    }

    /// The window width under which the toolbar has the narrow words.
    public static let wideFrom = 1200.0

    /// The longest words a run on a Mac showed whole in the narrowest window that has these words, each with its weight: the widest
    /// of them is the room the item has there. The time is the widest one.
    public static func widest(short: Bool) -> [(words: String, bold: Bool)] {
        short ? [(words: "macbook · needs update + 1 more", bold: true)]
              : [(words: "Linked machines: sigma-1 · not reachable since 00:00", bold: false), (words: "Linked machines: macbook · needs update + 1 more", bold: true)]
    }

    /// The points a wider window adds to that room. The view buttons stay in the middle, so the right of the bar gets half of
    /// what the window grows by. In steps of 16, so a resize does not redraw on every point.
    public static func spare(windowWidth: Double) -> Double {
        let from = windowWidth < wideFrom ? 1000 : wideFrom
        return max(0, ((windowWidth - from) / 32).rounded(.down) * 16)
    }

    /// Every machine's whole line and what goes with it: the tooltip.
    public static func full(_ lines: [MachineLine]) -> String {
        lines.map { $0.title.isEmpty ? $0.text : "\($0.text)\n\($0.title)" }.joined(separator: "\n")
    }

    /// The page's "14:02".
    static func clock(_ at: Double, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "HH:mm"
        return f.string(from: Date(timeIntervalSince1970: at))
    }

    static func line(_ m: MachineStatus, timeZone: TimeZone) -> MachineLine {
        let name = m.label
        func make(_ state: String, _ rest: String, _ tone: Tone, _ title: String, badge: String? = nil, short: String? = nil) -> MachineLine {
            MachineLine(id: m.id, text: "\(name) · \(state)\(rest)", name: name, badgeState: badge ?? state,
                        shortState: short ?? state, tone: tone, title: title)
        }
        func clock(_ at: Double) -> String { Self.clock(at, timeZone: timeZone) }
        let count = m.sessions == 0 ? "" : " · \(m.sessions) session\(m.sessions == 1 ? "" : "s")"
        switch m.status {
        case .up:
            let hidden = m.shadowed == 0 ? "" : " · \(m.shadowed) also on this machine, shown from here"
            var title = ""
            if let skew = m.skew, skew != 0 {
                let s = abs(skew)
                title = "Its clock is \(s == s.rounded() && s < 1e15 ? String(Int(s)) : String(s)) s \(skew > 0 ? "ahead" : "behind")."
            }
            return make("up", count + hidden, .ok, title, badge: "up" + count)
        case .needsUpdate:
            func commit(_ v: MachineStatus.Version?) -> String? { v?.commit.flatMap { $0.isEmpty ? nil : String($0.prefix(7)) } }
            func api(_ v: MachineStatus.Version?) -> String { v?.api.map(String.init) ?? "unknown" }
            let mine = commit(m.mine), theirs = commit(m.theirs)
            let detail = mine != nil || theirs != nil
                ? "this node is at \(mine ?? "an unknown commit"), \(name) at \(theirs ?? "an unknown commit")"
                : "this node speaks version \(api(m.mine)), \(name) \(api(m.theirs))"
            return make("needs update", " (\(detail)): its sessions are not listed", .bad, m.reason ?? "")
        case .down:
            let since = m.since.flatMap { $0 == 0 ? nil : $0 }
            if m.reason == "connecting" && since == nil && m.sessions == 0 { return make("connecting…", "", .warn, "") }
            var last = ""
            if m.sessions != 0 {
                if let at = m.listedAt, at != 0 { last = " · showing its list, last changed at \(clock(at))" } else { last = " · showing its last list" }
            }
            let state = "not reachable" + (since.map { " since \(clock($0))" } ?? "")
            return make(state, last, .warn, m.reason ?? "", short: "not reachable")
        }
    }
}
