// The second clock of the sidebar's quiet rule (ROADMAP L8): when an agent's own session log was last written.
//
// Herdr sends an event only when an agent's state changes, so an agent in one long turn says nothing for as long as the turn lasts, while its session log is
// written all the way through. Only names, file numbers and modification times are read here, never a byte of a log, and never on the caller's thread.
//
// The log is found by the session id Herdr reports for the pane, in the harness's own folders: `projects/*/<id>.jsonl` of every Claude config folder in the home
// folder (`~/.claude` and any other `~/.claude<anything>` that holds `projects/`, the rule of the reader's claude-homes.js), or `rollout-*-<id>.jsonl` under
// `~/.codex/sessions`. No such file, or more than one, gives no time: the row then reads by Herdr's clock alone. An account switch copies a session's log into
// another config folder, so a session carried over that way has two and reads by Herdr's clock alone (ROADMAP L90).
import Foundation

/// The session an agent runs, as far as finding its log needs it.
public struct TranscriptID: Hashable, Sendable {
    public let harness: String
    public let sessionID: String
    public init(harness: String, sessionID: String) { self.harness = harness; self.sessionID = sessionID }
}

public final class TranscriptClock: @unchecked Sendable {
    /// How long a found file (or a "no file") is trusted before the folders are searched again.
    public static let searchAgainAfter: TimeInterval = 60

    private struct Found { var file: String?; var at: Date }

    private let home: URL?
    private let queue = DispatchQueue(label: "conn.transcript-clock", qos: .utility)
    private let lock = NSLock()
    private var times: [TranscriptID: Date] = [:]          // under lock: what `writtenAt` answers
    private var looking = false                            // under lock
    private var found: [TranscriptID: Found] = [:]         // queue only

    /// `home`: the folder that holds `.claude*` and `.codex`. nil: nothing is ever looked at (a fixture launch that was given no folder).
    public init(home: URL?) { self.home = home }

    /// The last write seen by the newest look, from memory. Never touches the disk.
    public func writtenAt(_ id: TranscriptID) -> Date? { lock.lock(); defer { lock.unlock() }; return times[id] }

    /// Looks at these sessions' logs on the clock's own queue, then calls `done` there. While one look runs another is dropped: the next one asks again.
    public func look(at ids: Set<TranscriptID>, now: Date = Date(), done: @escaping @Sendable () -> Void = {}) {
        lock.lock()
        let busy = looking
        looking = true
        lock.unlock()
        guard !busy else { done(); return }
        queue.async { [self] in
            let seen = read(ids, now: now)
            lock.lock(); times = seen; looking = false; lock.unlock()
            done()
        }
    }

    private func read(_ ids: Set<TranscriptID>, now: Date) -> [TranscriptID: Date] {
        found = found.filter { ids.contains($0.key) }
        // A found file that has gone (a clean-up, a moved folder) is searched for again at once.
        let stale = ids.filter { id in
            guard let f = found[id], now.timeIntervalSince(f.at) < Self.searchAgainAfter else { return true }
            return f.file.map { !FileManager.default.fileExists(atPath: $0) } ?? false
        }
        if !stale.isEmpty { for (id, file) in search(Set(stale)) { found[id] = Found(file: file, at: now) } }
        var seen: [TranscriptID: Date] = [:]
        for id in ids {
            if let file = found[id]?.file, let at = (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date { seen[id] = at }
        }
        return seen
    }

    /// The one log of each session, or nil for none and for more than one. Two paths to one file (a linked folder) are one log.
    private func search(_ ids: Set<TranscriptID>) -> [TranscriptID: String?] {
        var hits: [TranscriptID: [String: String]] = [:]          // file number -> path
        func take(_ id: TranscriptID, _ path: String) {
            let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            guard let a = try? FileManager.default.attributesOfItem(atPath: real), (a[.type] as? FileAttributeType) == .typeRegular else { return }
            hits[id, default: [:]]["\(a[.systemNumber] ?? 0):\(a[.systemFileNumber] ?? 0)"] = real
        }
        // The id becomes part of a file name, so it is held to the shape the reader opens: no separator, no dot.
        let safe = ids.filter { OpenAsk.validSession($0.sessionID) }
        let claude = safe.filter { $0.harness == "claude" }
        if !claude.isEmpty {
            for project in claudeProjectFolders() {
                for id in claude {
                    let path = project + "/" + id.sessionID + ".jsonl"
                    if FileManager.default.fileExists(atPath: path) { take(id, path) }
                }
            }
        }
        let codex = safe.filter { $0.harness == "codex" }
        if !codex.isEmpty, let home, let walk = FileManager.default.enumerator(atPath: home.appendingPathComponent(".codex/sessions").path) {
            let root = home.appendingPathComponent(".codex/sessions").path
            while let relative = walk.nextObject() as? String {
                let name = (relative as NSString).lastPathComponent
                guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl") else { continue }
                for id in codex where name.hasSuffix("-" + id.sessionID + ".jsonl") { take(id, root + "/" + relative) }
            }
        }
        return Dictionary(uniqueKeysWithValues: ids.map { ($0, hits[$0].flatMap { $0.count == 1 ? $0.values.first : nil }) })
    }

    private func claudeProjectFolders() -> [String] {
        guard let home, let names = try? FileManager.default.contentsOfDirectory(atPath: home.path) else { return [] }
        return names.filter { $0.hasPrefix(".claude") }.flatMap { name -> [String] in
            let projects = home.appendingPathComponent(name).appendingPathComponent("projects").path
            return ((try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? []).map { projects + "/" + $0 }
        }
    }
}
