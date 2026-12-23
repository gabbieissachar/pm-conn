// How often one machine's permission watch looks, and how many screens it reads at once (multi-machine slice H3c; README "Machines").
//
// A read on this Mac is quick, so the watch here reads one pane after another every 5 seconds, as it always has. A read through a tunnel takes a round trip: 43 reads at 0.18 s are 7.7 s one
// after another, longer than the interval. With 4 in flight the same beat takes 11 rounds, about 2 s. The remote numbers are provisional until the owner's timing check (40 `pane.read` calls
// through the tunnel).
import Foundation

public struct WatchSchedule: Equatable, Sendable {
    /// Seconds between two beats.
    public let interval: TimeInterval
    /// Reads in flight at once; 1 reads one pane after another.
    public let parallel: Int
    /// At most this many panes are read in one beat.
    public let maxReads: Int

    public init(interval: TimeInterval, parallel: Int, maxReads: Int = 48) {
        self.interval = interval
        self.parallel = max(1, parallel)
        self.maxReads = max(0, maxReads)
    }

    public static let local = WatchSchedule(interval: 5, parallel: 1)
    public static let remote = WatchSchedule(interval: 10, parallel: 4)

    public static func forMachine(remote isRemote: Bool) -> WatchSchedule { isRemote ? remote : local }

    /// Which of the candidate `panes` show a permission prompt after one beat. `showing` is what the last beat found: a pane this beat tries to read and cannot keeps that answer. Reads at most
    /// `maxReads`, at most `parallel` at once, and returns when all have answered. Call it off the main thread.
    public func beat(_ panes: [String], showing: Set<String>, read: @escaping @Sendable (String) -> String?) -> Set<String> {
        let ids = Array(panes.prefix(maxReads))
        let found = Found(showing.intersection(ids))
        let one: @Sendable (String) -> Void = { id in if let text = read(id) { found.set(id, showing: ClaudePermissionPrompt.isShowing(in: text)) } }
        if parallel == 1 {
            ids.forEach(one)
        } else {
            // Threads of its own, not an `OperationQueue`: the caller blocks here, and queued operations can get no dispatch worker while blocked callers hold Swift's concurrency pool.
            let next = Next(ids)
            let done = DispatchGroup()
            for _ in 0..<min(parallel, ids.count) {
                done.enter()
                let thread = Thread {
                    while let id = next.take() { one(id) }
                    done.leave()
                }
                thread.qualityOfService = .utility
                thread.start()
            }
            done.wait()
        }
        return found.all
    }

    /// Hands each pane of a beat to one reading thread.
    private final class Next: @unchecked Sendable {
        private let lock = NSLock()
        private var rest: ArraySlice<String>
        init(_ ids: [String]) { rest = ids[...] }
        func take() -> String? { lock.lock(); defer { lock.unlock() }; return rest.popFirst() }
    }

    private final class Found: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: Set<String>
        init(_ ids: Set<String>) { self.ids = ids }
        func set(_ id: String, showing: Bool) { lock.lock(); if showing { ids.insert(id) } else { ids.remove(id) }; lock.unlock() }
        var all: Set<String> { lock.lock(); defer { lock.unlock() }; return ids }
    }
}
