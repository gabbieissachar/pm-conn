// The list of machines Conn shows (multi-machine slice H3a; README "Machines").
//
// Two sources feed it: the launch's own flags (`--remote`, slice H1) and the shared links file (`~/.config/fleet/links.json`, the one list the reader node and Conn both read). This
// Mac comes first. Only an entry with a `herdr` object (`session`, optional `bin` and `far_socket`) is a machine for Conn; every other key and entry is for another reader of the file and is
// ignored without an error. An entry that tries to be a machine and breaks a rule is skipped and reported in `problems`, which slice H3b shows. At most `Fleet.maxMachines` machines, ids unique.
//
// Pure: it reads no file and starts nothing. The caller hands it the file's bytes.
import Foundation

public enum MachineKind: Equatable, Sendable {
    /// A Herdr session of this Mac.
    case local
    /// A Herdr session of another machine, reached through a Conn-managed ssh tunnel (slice H1).
    case remote(RemoteMachineSpec)
}

public struct MachineEntry: Equatable, Sendable {
    public var id: MachineID
    public var label: String
    public var kind: MachineKind
    public init(id: MachineID, label: String, kind: MachineKind) { self.id = id; self.label = label; self.kind = kind }
}

public struct MachineList: Equatable, Sendable {
    /// This Mac first, then the flags' machines, then the file's, in file order.
    public var entries: [MachineEntry]
    /// One sentence for each entry that was skipped, for a person to read.
    public var problems: [String]

    public init(entries: [MachineEntry], problems: [String]) { self.entries = entries; self.problems = problems }

    /// The remote entries' specs, in order.
    public var remotes: [RemoteMachineSpec] { entries.compactMap { if case .remote(let s) = $0.kind { return s } else { return nil } } }

    /// The most entries of the links file that are looked at (the file may hold other readers' entries too).
    public static let maxEntriesRead = 64

    /// Build the list. `local` is this Mac's id. `flags` are the launch's remote machines. `linksFile` is the file's bytes (nil: there is no file).
    public static func make(local: MachineID, flags: [RemoteMachineSpec] = [], linksFile: Data? = nil) -> MachineList {
        var entries = [MachineEntry(id: local, label: local.rawValue, kind: .local)]
        var problems: [String] = []
        var seen: Set<String> = [local.rawValue]

        func add(_ spec: RemoteMachineSpec, from where_: String) {
            guard let id = MachineID(spec.id), RemoteTunnel.validID(spec.id) else { problems.append("\(where_): the machine id \"\(RemoteTunnel.shown(spec.id))\" is not allowed"); return }
            if let why = spec.problem { problems.append("\(where_): \(why)"); return }
            if seen.contains(spec.id) { problems.append("\(where_): the machine id \(spec.id) is already in the list"); return }
            if entries.count >= Fleet.maxMachines { problems.append("\(where_): \(spec.id) was left out; Conn shows at most \(Fleet.maxMachines) machines"); return }
            seen.insert(spec.id)
            entries.append(MachineEntry(id: id, label: spec.label, kind: .remote(spec)))
        }

        for (i, spec) in flags.enumerated() { add(spec, from: "--remote \(i + 1)") }

        guard let data = linksFile else { return MachineList(entries: entries, problems: problems) }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            problems.append("links.json: the file is not a JSON object, so no machine was read from it")
            return MachineList(entries: entries, problems: problems)
        }
        // A file with no list is a file for another reader: nothing to read, nothing to report.
        let rawLinks = (root["links"] as? [Any]) ?? []
        if rawLinks.count > Self.maxEntriesRead { problems.append("links.json: only the first \(Self.maxEntriesRead) entries were read") }
        for (i, raw) in rawLinks.prefix(Self.maxEntriesRead).enumerated() {
            guard let entry = raw as? [String: Any], let herdr = entry["herdr"] as? [String: Any] else { continue }
            let at = "links.json entry \(i + 1)"
            guard let id = entry["id"] as? String else { problems.append("\(at): it has no machine id"); continue }
            let name = "\(at) (\(RemoteTunnel.shown(id)))"
            guard let alias = entry["ssh"] as? String else { problems.append("\(name): it has no ssh alias to reach the machine by"); continue }
            guard let session = herdr["session"] as? String else { problems.append("\(name): its herdr object has no session"); continue }
            if let key = ["bin", "far_socket"].first(where: { herdr[$0] != nil && !(herdr[$0] is String) }) { problems.append("\(name): herdr.\(key) is not a path"); continue }
            if let label = entry["label"], !(label is String) { problems.append("\(name): the label is not text"); continue }
            let spec = RemoteMachineSpec(id: id, label: entry["label"] as? String, alias: alias, farSession: session,
                                         farHerdrBin: herdr["bin"] as? String, farSocket: herdr["far_socket"] as? String)
            add(spec, from: name)
        }
        return MachineList(entries: entries, problems: problems)
    }
}
