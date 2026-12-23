// What the web page's permission card says and where it goes (`prototype/askcards.js`, the page's `askCard` and `paintAsks`, `machines.js` `askAway`), as
// plain values with no view in them. `tools/permission-parity.js` runs the page's own code and the tests hold this to what it answers. Foundation only:
// macOS and iOS.
import Foundation

/// The card as the values a person reads.
struct PermissionCard: Equatable {
    struct Button: Equatable {
        /// `allow`, `deny` or `undo`.
        let kind: String
        let label: String
        let help: String
        let enabled: Bool
    }
    struct Chip: Equatable { let label: String; let help: String }

    var id: String
    var state: String
    var tone: PermissionRules.Tone = .open
    var settled: Bool
    var away: Bool
    var tag: String
    var title: String
    var time: String
    /// Another machine's name, for an ask that is on it.
    var chip: Chip?
    /// "In <folder>".
    var folder: String?
    var fields: [PermissionRules.Field]
    var buttons: [Button] = []
    var say = ""
    var problem = false
    var note: String?
}

/// What a card is drawn from beside its record.
struct PermissionContext {
    /// The reader lets this caller answer (`write` of the list).
    var write = true
    /// The native writes setting: there is a way to send an answer.
    var writesOn = true
    /// The answer in its Undo window, of any card.
    var held: (id: String, decision: String, left: Int)?
    /// The asks whose answer is out.
    var sending: Set<String> = []
    var problems: [String: String] = [:]
    var machines: [MachineStatus] = []
    var clock: (Double) -> String = { BarPointer.time($0) }
}

enum PermissionRules {
    /// How long an answer can be taken back before it is sent: the page's `ASK_UNDO_SECONDS`.
    static let undoSeconds: Double = 3

    static let coversText = "This answer covers this one use only. Nothing is remembered."
    static let sendingText = "Sending the answer\u{2026}"
    static let readOnlyText = "Answer it on the laptop's own page, or in the pane. This page only shows it."
    /// Writes are off in the native reader: the page has no such state, so it is the one sentence of every write control that is off (slice Q1).
    static let writesOffText = WritesWords.controlOff
    static let allowHelp = "Let Claude do exactly this, this one time (no standing permission)"
    static let denyHelp = "Refuse it and stop Claude's turn, as Esc does in the pane"
    static let undoHelp = "Take the answer back before it is sent (Esc)"

    /// What the pointer says over a card's button, by the button's action name.
    static func help(_ action: String) -> String? {
        switch action {
        case "perm-allow": return allowHelp
        case "perm-deny": return denyHelp
        case "perm-undo": return undoHelp
        default: return nil
        }
    }

    private static let verbs: [String: String] = [
        "Bash": "run a command", "Write": "write a file", "Edit": "edit a file", "MultiEdit": "edit a file", "NotebookEdit": "edit a notebook", "Read": "read a file",
        "Glob": "look for files", "Grep": "search files", "WebFetch": "fetch a web page", "WebSearch": "search the web", "Task": "start a helper agent", "Agent": "start a helper agent",
    ]
    private static let mcp = try! NSRegularExpression(pattern: "^mcp__(.+?)__(.+)$")

    /// "Claude asks to run a command". A tool this does not know is named as it is called.
    static func title(_ tool: String) -> String {
        let ns = tool as NSString
        if let m = mcp.firstMatch(in: tool, range: NSRange(location: 0, length: ns.length)) {
            return "Claude asks to use \(ns.substring(with: m.range(at: 2))) (from \(ns.substring(with: m.range(at: 1))))"
        }
        if let verb = verbs[tool] { return "Claude asks to \(verb)" }
        return "Claude asks to use \(tool.isEmpty ? "a tool" : tool)"
    }

    struct Field: Equatable {
        let key: String
        let text: String
        /// Shown under its key, not beside it.
        let block: Bool
        /// In the monospace face.
        let code: Bool
    }

    private static let firstKeys = ["command", "description", "file_path", "notebook_path", "path", "url", "pattern", "query", "prompt", "old_string", "new_string", "content", "edits"]
    private static let blockKeys: Set<String> = ["command", "old_string", "new_string", "content", "prompt"]
    private static let monoKeys: Set<String> = ["file_path", "notebook_path", "path", "url", "pattern"]
    static let inlineMax = 100

    /// Every key of the input, the main ones first and the rest in the order they came; nothing is dropped and nothing cut.
    static func fields(_ input: [PermissionMember]) -> [Field] {
        var order: [String] = [], values: [String: PermissionValue] = [:]
        for m in input {
            if values[m.key] == nil { order.append(m.key) }
            values[m.key] = m.value
        }
        let keys = firstKeys.filter { values[$0] != nil } + order.filter { !firstKeys.contains($0) }
        return keys.compactMap { key -> Field? in
            guard let value = values[key] else { return nil }
            let string = value.string
            let text = string ?? value.pretty()
            // The line feed is looked for by its byte: "\r\n" is one Swift character, and `contains("\n")` would not find it in it.
            let block = string == nil || blockKeys.contains(key) || text.utf8.contains(0x0A) || text.utf16.count > inlineMax
            return Field(key: key, text: text, block: block, code: block || monoKeys.contains(key))
        }
    }

    enum Tone: Equatable { case open, ok, no, other }

    /// What a record says once it is no longer open (`askOutcome`).
    static func outcome(_ ask: PermissionAsk, clock: (Double) -> String) -> (tone: Tone, say: String) {
        let at = [ask.answeredAt, ask.endedAt].compactMap { $0 }.first { $0 != 0 } ?? ask.at
        let time = clock(at)
        switch ask.state {
        case "allowed": return (.ok, "Answered: Allowed once \u{00B7} \(time)")
        case "denied": return (.no, "Answered: Denied \u{00B7} \(time)")
        case "elsewhere": return (.other, "Answered in the pane, not here \u{00B7} \(time)")
        case "expired": return (.other, "Not answered here in time; the pane's own prompt took over \u{00B7} \(time)")
        case "gone": return (.other, "Ended without an answer from here (the reader restarted) \u{00B7} \(time)")
        default: return (.open, "")
        }
    }

    /// The index of the last turn that began at or before `at`, or -1 when it came before them all (`askPlace`). A turn with no time is passed over.
    static func place(_ times: [Double?], _ at: Double) -> Int {
        var place = -1
        for (i, t) in times.enumerated() { if let t, t != 0, t <= at { place = i } }
        return place
    }

    /// The asks of a conversation (a `/clear` starts a new session), in the order they happened (`asksOf`).
    static func asks(_ asks: [PermissionAsk], of ids: [String]) -> [PermissionAsk] {
        asks.filter { ids.contains($0.session) }.sorted { $0.at != $1.at ? $0.at < $1.at : $0.id < $1.id }
    }

    struct Placed: Equatable {
        var before: [PermissionAsk] = []
        var after: [PermissionAsk] = []
    }

    /// Which asks are drawn on which turn, as `paintAsks` places them: an open one after the last turn, an answered one after the turn it came in, one older
    /// than every turn before the first. While only the newest turns are in the text (`whole` false) an older one belongs to a turn that is not drawn.
    static func placements(_ mine: [PermissionAsk], turns: [(uid: String, at: Double?)], whole: Bool) -> [String: Placed] {
        guard let first = turns.first, let last = turns.last else { return [:] }
        let times = turns.map(\.at)
        var out: [String: Placed] = [:]
        for ask in mine {
            if ask.state == "open" { out[last.uid, default: Placed()].after.append(ask); continue }
            let p = place(times, ask.at)
            if p >= 0 { out[turns[p].uid, default: Placed()].after.append(ask) }
            else if whole { out[first.uid, default: Placed()].before.append(ask) }
        }
        return out
    }

    /// A linked machine's name, or its id when the list does not name it.
    static func label(_ machines: [MachineStatus], _ id: String) -> String { machines.first { $0.id == id }?.label ?? id }

    /// Why an ask of another machine cannot be answered now (`askAway`); "" when it can.
    static func away(_ machines: [MachineStatus], _ id: String?, clock: (Double) -> String) -> String {
        guard let id, let m = machines.first(where: { $0.id == id }), m.status != .up else { return "" }
        if m.status == .needsUpdate { return "\(m.label) needs an update before this can be answered from here." }
        let since = m.since.flatMap { $0 != 0 ? " since \(clock($0))" : nil } ?? ""
        return "\(m.label) is not reachable\(since), so this cannot be answered now."
    }

    /// The card for one record (the page's `askCard`).
    static func card(_ ask: PermissionAsk, _ c: PermissionContext) -> PermissionCard {
        let open = ask.state == "open"
        let away = self.away(c.machines, ask.machine, clock: c.clock)
        var card = PermissionCard(id: ask.id, state: ask.state, settled: !open, away: !away.isEmpty, tag: open && away.isEmpty ? "Needs you" : "Permission ask",
                                  title: title(ask.tool), time: c.clock(ask.at), fields: fields(ask.input))
        if let machine = ask.machine {
            let name = label(c.machines, machine)
            card.chip = PermissionCard.Chip(label: name, help: "This ask is on \(name); the answer is sent there.")
        }
        if !ask.cwd.isEmpty { card.folder = "In \(ask.cwd)" }
        if !open {
            let o = outcome(ask, clock: c.clock)
            card.tone = o.tone
            card.say = o.say
            return card
        }
        if !away.isEmpty { card.say = away }
        else if !c.write { card.say = readOnlyText }
        else if !c.writesOn { card.say = writesOffText }
        else if let held = c.held, held.id == ask.id {
            card.buttons = [PermissionCard.Button(kind: "undo", label: "Undo \(held.left)", help: undoHelp, enabled: true)]
            card.say = "\(held.decision == "allow" ? "Allowing" : "Denying") in \(held.left) s \u{00B7} nothing has been answered yet"
        } else if c.sending.contains(ask.id) { card.say = sendingText }
        else {
            let free = c.held == nil && c.sending.isEmpty
            if !ask.partial { card.buttons.append(PermissionCard.Button(kind: "allow", label: "Allow once", help: allowHelp, enabled: free)) }
            card.buttons.append(PermissionCard.Button(kind: "deny", label: "Deny", help: denyHelp, enabled: free))
            if let problem = c.problems[ask.id] { card.say = problem; card.problem = true }
            else if ask.partial { card.say = "Part of what it asks cannot be shown here, so it cannot be allowed from here: answer in the pane on \(card.chip?.label ?? "that machine"), or Deny." }
            else { card.say = coversText }
        }
        if !ask.suggestions.isEmpty {
            card.note = "Claude also offers \"don't ask again\" (\(ask.suggestions.joined(separator: "; "))). That choice is not offered here: answer in the pane for it."
        }
        return card
    }
}
