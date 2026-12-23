// The names Conn knows, as the recognizer's contextual strings (Apple allows at most 100 short phrases, and only DictationTranscriber reads them).
// Ranked as the scout's report says: the selected agent first, then the registered session names (`fm-session list`), then Herdr's agent names and
// session name, then project names. The first spelling of a name wins; a name that differs only in case is a duplicate.
import Foundation

public enum DictationNames {
    public static let limit = 100
    /// A phrase longer than this is not a name; it would only crowd the list.
    public static let maxLength = 64

    public static func rank(selected: String? = nil, registered: [String] = [], agents: [String] = [], sessions: [String] = [], projects: [String] = [], limit: Int = DictationNames.limit) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        let tiers: [[String]] = [selected.map { [$0] } ?? [], registered, agents, sessions, projects]
        for tier in tiers {
            for raw in tier {
                if out.count >= limit { return out }
                let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, name.count <= maxLength, !name.contains(where: { $0.isNewline }) else { continue }
                if seen.insert(name.lowercased()).inserted { out.append(name) }
            }
        }
        return out
    }
}
