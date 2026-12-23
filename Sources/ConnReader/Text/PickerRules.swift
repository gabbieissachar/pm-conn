// The header's conversation picker and its count line (slice C2, ROADMAP N133), ported from the reader page's own rules (`prototype/picker.js`,
// whose cases are `setup/transcript-reader/picker.test.js`, and `summaryLine` in `template.html`). Pure functions of the index and the decoded turns,
// so the unit tests run them without a view. Foundation only: macOS and iOS.
import Foundation

/// Where the picker puts a conversation: starred ones in the top group, then those a live pane runs, then the rest (closed panes).
public enum PickerPart: Hashable, Sendable { case starred, running, closed }

/// One row of the picker's menu: the conversation it opens (its id, never its place in the list: the list is put in a new order by every build, so a
/// menu held open must not send a choice to whatever now stands at the old place), what it says, and whether it is the one on screen.
public struct PickerRow: Equatable, Sendable {
    public let id: String
    public let text: String
    public let checked: Bool
    public init(id: String, text: String, checked: Bool) { self.id = id; self.text = text; self.checked = checked }
}

public struct PickerSection: Equatable, Sendable {
    public let part: PickerPart
    public let title: String
    public let rows: [PickerRow]
    public init(part: PickerPart, title: String, rows: [PickerRow]) { self.part = part; self.title = title; self.rows = rows }
}

/// How many of a conversation's turns each count of the header's line covers.
public struct TurnCounts: Equatable, Sendable {
    public var fromYou = 0
    public var fromFirstmate = 0
    public var fromOtherSessions = 0
    public var wakeUps = 0
    public var needYou = 0
    public init(fromYou: Int = 0, fromFirstmate: Int = 0, fromOtherSessions: Int = 0, wakeUps: Int = 0, needYou: Int = 0) {
        self.fromYou = fromYou; self.fromFirstmate = fromFirstmate; self.fromOtherSessions = fromOtherSessions; self.wakeUps = wakeUps; self.needYou = needYou
    }
}

public enum PickerRules {
    /// The ids a conversation has had, the newest first: a star names a conversation by any of them, so a `/clear` that moves it under a new id keeps its star.
    static func ids(of e: LiveIndex.Entry) -> [String] { e.ids.contains(e.id) ? e.ids : [e.id] + e.ids }

    /// The star that names this conversation, in the order of the stars (the first that does), or nil. It is what to send to unstar it.
    public static func starOf(_ e: LiveIndex.Entry, in stars: [String]) -> String? {
        let own = Set(ids(of: e))
        return stars.first { own.contains($0) }
    }

    /// Whether a live pane runs the conversation: it has a pane label and the label is not the record of a pane that closed (the reader keeps the last
    /// label of a closed pane, with `live: false`, as the page's `paneLive` reads it).
    static func runs(_ e: LiveIndex.Entry) -> Bool { e.pane?.isEmpty == false && e.paneLive }

    /// Starred wins over running, running over closed.
    public static func part(of e: LiveIndex.Entry, starred: [String]) -> PickerPart {
        if starOf(e, in: starred) != nil { return .starred }
        return runs(e) ? .running : .closed
    }

    /// The name a conversation shows: its pane label alone, or the label and the first 8 characters of its id when another conversation in the same
    /// part has the same label (the page tells such twins apart by the session's title, which the index does not hold). With no label, the id's start.
    static func label(_ e: LiveIndex.Entry, parts: [PickerPart], among entries: [LiveIndex.Entry], at index: Int) -> String {
        let short = String(e.id.prefix(8))
        guard let name = e.pane, !name.isEmpty else { return short }
        let twins = entries.indices.filter { entries[$0].pane == name && parts[$0] == parts[index] && entries[$0].machine == entries[index].machine }
        return twins.count > 1 ? "\(name) · \(short)" : name
    }

    /// What a row says: the agent's state when it is known, the name, the turns, and how many replies need you.
    static func text(label: String, status: String?, turns: Int, needs: Int) -> String {
        var out: [String] = []
        if let s = status, !s.isEmpty { out.append(s) }
        out.append(label)
        out.append("\(turns) turn\(turns == 1 ? "" : "s")")
        if needs > 0 { out.append("\(needs) need you") }
        return out.joined(separator: " \u{00B7} ")
    }

    /// The menu's sections, empty ones left out. Starred first, in the order of `starred` (the list order breaking a tie); then the conversations a live
    /// pane runs, then the rest ("Closed panes"), each newest turn first (`last`), the list order breaking a tie. `current` is the id on screen.
    /// `status` gives the agent's state word for a conversation (nil: none), and is asked only of this machine's that a live pane runs. Another
    /// machine's row leads with that machine's name (`machines` has it), and says the state that machine last gave, or "unknown since" while it
    /// does not answer.
    public static func sections(_ entries: [LiveIndex.Entry], starred: [String], current: String? = nil, machines: [MachineStatus] = [],
                                timeZone: TimeZone = .current, status: (LiveIndex.Entry) -> String? = { _ in nil }) -> [PickerSection] {
        let parts = entries.map { part(of: $0, starred: starred) }
        func group(_ p: PickerPart) -> [Int] {
            let at = entries.indices.filter { parts[$0] == p }
            switch p {
            case .starred:
                let rank = at.reduce(into: [Int: Int]()) { $0[$1] = starred.firstIndex(of: starOf(entries[$1], in: starred) ?? "") ?? starred.count }
                return at.sorted { (rank[$0]!, $0) < (rank[$1]!, $1) }
            case .running, .closed:
                return at.sorted { (entries[$1].last, $0) < (entries[$0].last, $1) }
            }
        }
        func row(_ i: Int) -> PickerRow {
            let e = entries[i]
            var word: String?
            if let m = e.machine { word = FarRules.unknownWords(m, in: machines, timeZone: timeZone) ?? (runs(e) ? FarRules.stateWord(e.paneStatus) : nil) }
            else if runs(e) { word = status(e) }
            var words = text(label: label(e, parts: parts, among: entries, at: i), status: word, turns: e.turns, needs: e.needs)
            if let m = e.machine { words = FarRules.label(of: m, in: machines) + " \u{00B7} " + words }
            return PickerRow(id: e.id, text: words, checked: current.map { c in ids(of: e).contains(c) } ?? false)
        }
        return [(PickerPart.starred, "Starred"), (.running, "Running"), (.closed, "Closed panes")].compactMap { p, name in
            let at = group(p)
            return at.isEmpty ? nil : PickerSection(part: p, title: "\(name) \u{00B7} \(at.count)", rows: at.map(row))
        }
    }

    /// The conversation a choice opens: the entry the id names under any id it has had, or nil when the list no longer holds it.
    public static func entry(named id: String, in entries: [LiveIndex.Entry]) -> LiveIndex.Entry? {
        entries.first { $0.id == id } ?? entries.first { ids(of: $0).contains(id) }
    }

    // MARK: The count line

    /// The turns, then each count that is not zero ("0 from Firstmate" says nothing): the page's `summaryLine`. With no counts (the rest of a long
    /// conversation is still being built, so a count of the newest turns alone would be wrong) only the total.
    public static func countLine(turns: Int, counts: TurnCounts?) -> String {
        var parts = ["\(turns) turn\(turns == 1 ? "" : "s")"]
        if let c = counts {
            for (n, words) in [(c.fromYou, "from you"), (c.fromFirstmate, "from Firstmate"), (c.fromOtherSessions, "from other sessions"), (c.wakeUps, "wake-ups folded"), (c.needYou, "need you")] where n > 0 {
                parts.append("\(n) \(words)")
            }
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// The count line in the shortest forms that still say the most, the longest first, for a header with less room than the whole line wants: the line, then
    /// the turns with what is yours and what waits on you, then the turns with what waits on you, then the turns. A form the one before it already is, is left out.
    public static func countLines(turns: Int, counts: TurnCounts?) -> [String] {
        var forms = [countLine(turns: turns, counts: counts)]
        if let c = counts {
            forms.append(countLine(turns: turns, counts: TurnCounts(fromYou: c.fromYou, needYou: c.needYou)))
            forms.append(countLine(turns: turns, counts: TurnCounts(needYou: c.needYou)))
        }
        forms.append(countLine(turns: turns, counts: nil))
        return forms.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }

    /// The counts of a conversation's turns: who began each, the wake-ups the builder marks folded, and the replies that still wait on you.
    public static func counts(_ turns: [Turn]) -> TurnCounts {
        var c = TurnCounts()
        for t in turns {
            switch t.source {
            case "captain": c.fromYou += 1
            case "firstmate": c.fromFirstmate += 1
            case "peer": c.fromOtherSessions += 1
            default: break
            }
            if t.folded { c.wakeUps += 1 }
            if t.needsYou { c.needYou += 1 }
        }
        return c
    }

    // MARK: The star

    /// The shape the reader accepts for a conversation id (`CONV_RE` in `pinstore.js`): nothing else is ever posted.
    public static func validConv(_ s: String) -> Bool { s.range(of: "^[0-9A-Za-z_-]{1,64}\\z", options: .regularExpression) != nil }
}
