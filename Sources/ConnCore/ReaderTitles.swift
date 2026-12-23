import Foundation

// The names the reader gives conversations that no Herdr pane names.
//
// A conversation that runs in a pane is named by the pane (the label Herdr shows, which Conn reads from `pane-labels.json`). A Craft Anything build runs Claude Code in no
// pane, so nothing names it: the chip said the first eight characters of its id ("7d835d94"). The reader knows what it is (its `craft.json` names the project) and says so in its
// glance feed (`out/glance.json`, reader README "The glance feed"): a conversation record's `title`, "Craft Anything · simple-gardenplan". The field is absent for every
// conversation a pane names, and an older reader never writes it, so an unlisted or untitled conversation keeps the name it had.

public enum ReaderTitles {
    /// The most characters of a title that Conn keeps (a chip clips its own text; the limit only keeps a hand-edited file from filling a menu).
    public static let maxLength = 120

    /// `{ "<session id>": "<title>" }` for a glance feed: each conversation's `title`, under its `id` and under every id of its `ids` (a star or a column may hold an older id of
    /// the conversation than the newest). A title is one trimmed line; a record without one, or with anything that is not a string, adds none. Anything that is not a glance
    /// feed gives an empty table.
    public static func parse(_ data: Data) -> [String: String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let convs = root["conversations"] as? [[String: Any]] else { return [:] }
        var out: [String: String] = [:]
        for c in convs {
            guard let raw = c["title"] as? String else { continue }
            let title = clean(raw)
            guard !title.isEmpty else { continue }
            var ids = (c["ids"] as? [String]) ?? []
            if let id = c["id"] as? String, !ids.contains(id) { ids.append(id) }
            for id in ids where ReaderStars.validConv(id) { out[id] = title }
        }
        return out
    }

    /// One line: control characters and runs of white space become single spaces, the ends are trimmed, and the whole is cut at `maxLength`.
    static func clean(_ s: String) -> String {
        let flat = s.unicodeScalars.map { $0.properties.generalCategory == .control || $0.properties.isWhitespace ? " " : String($0) }.joined()
        let one = flat.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return one.count <= maxLength ? one : String(one.prefix(maxLength - 1)) + "…"
    }
}

/// A starred session that no agent runs: what Cmd+K and the Watch bar offer to place in a column (an agent is placed from the sidebar, and a session an agent runs is placed through it).
public struct StarredChoice: Equatable, Sendable, Identifiable {
    public var conv: String
    public var label: String
    public var id: String { conv }
    public init(conv: String, label: String) { self.conv = conv; self.label = label }
}

public enum StarredChoices {
    /// The starred sessions no agent runs, in the order the row shows them. `hasAgent` says whether an agent runs a conversation; `label` names a star (`StarLabels.resolve`).
    public static func withoutAgent(order: [String], hasAgent: (String) -> Bool, label: (String) -> String) -> [StarredChoice] {
        order.filter { !hasAgent($0) }.map { StarredChoice(conv: $0, label: label($0)) }
    }

    /// The choices a switcher query leaves: every one for an empty query, else those whose name contains it (any case), and all of them for a word that names the group ("starred").
    public static func matching(_ choices: [StarredChoice], query: String) -> [StarredChoice] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty || "starred".contains(q) { return choices }
        return choices.filter { $0.label.lowercased().contains(q) || $0.conv.lowercased().hasPrefix(q) }
    }
}
