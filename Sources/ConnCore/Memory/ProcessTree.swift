// The processes under an agent's pane, and what they hold (README "The memory line in the status bar").
//
// Herdr names each pane's shell (`pane.process_info`); the agent and everything it started run under it. `ProcessTree` turns the kernel's (pid, parent) pairs into the subtree of a root, safe against
// a table that changed while it was read (a cycle, a parent that is gone, a pid that appears twice). `AgentMemory.top` sums each agent's tree. Only this user's own processes can be measured
// (`ProcessUsage.read` returns nil for any other, and for a root process the kernel refuses), so an agent's sum is of the processes that answered, and an agent with none is left out.
// fseventsd and the like are not in any pane's tree and are not counted: The owner chose to name the agents only (Q3 of the plan).
import Foundation
import Darwin

public struct ProcessEdge: Equatable, Sendable {
    public var pid: Int32
    public var ppid: Int32
    public init(pid: Int32, ppid: Int32) { self.pid = pid; self.ppid = ppid }
}

public struct ProcessTree: Sendable {
    private let children: [Int32: [Int32]]

    public init(_ table: [ProcessEdge]) {
        var c: [Int32: [Int32]] = [:]
        for e in table where e.pid > 0 && e.pid != e.ppid { c[e.ppid, default: []].append(e.pid) }
        children = c
    }

    /// The root and every process below it, the root first, breadth first. A pid is visited once (a cycle ends there) and at most `limit` are returned, so a runaway table cannot make this slow.
    public func subtree(of root: Int32, limit: Int = 4096) -> [Int32] {
        guard root > 0 else { return [] }
        var seen: Set<Int32> = [root]
        var out: [Int32] = [root]
        var next = 0
        while next < out.count, out.count < limit {
            for child in children[out[next]] ?? [] where seen.insert(child).inserted {
                out.append(child)
                if out.count >= limit { break }
            }
            next += 1
        }
        return out
    }
}

public enum AgentMemory {
    /// The `n` agents with the biggest trees, biggest first (equal sizes by name, so the answer does not change between two looks). `roots` is each agent's name and the pid of its pane's shell.
    /// `footprint` is the kernel's answer for one pid (nil: not this user's, gone, or refused): such a process adds nothing. An agent whose tree adds nothing is left out.
    public static func top(_ n: Int, roots: [(name: String, pid: Int32)], table: [ProcessEdge], footprint: (Int32) -> UInt64?) -> [AgentFootprint] {
        guard n > 0 else { return [] }
        let tree = ProcessTree(table)
        var sums: [AgentFootprint] = []
        for root in roots {
            var total: UInt64 = 0
            for pid in tree.subtree(of: root.pid) { total &+= footprint(pid) ?? 0 }
            if total > 0 { sums.append(AgentFootprint(name: root.name, bytes: total)) }
        }
        sums.sort { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.name < $1.name }
        return Array(sums.prefix(n))
    }
}

/// The kernel's process table, as (pid, parent) pairs: `proc_listallpids`, then the parent of each (`ProcessProbe`). Read when the line needs names and never otherwise.
public enum ProcessTable {
    public static func read(limit: Int = 20_000) -> [ProcessEdge] {
        let count = Int(proc_listallpids(nil, 0))
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: min(count + 64, limit))
        let got = Int(pids.withUnsafeMutableBufferPointer { buf in
            proc_listallpids(buf.baseAddress, Int32(buf.count * MemoryLayout<Int32>.size))
        })
        guard got > 0 else { return [] }
        var out: [ProcessEdge] = []
        out.reserveCapacity(got)
        for pid in pids.prefix(got) where pid > 0 {
            if let info = ProcessProbe.info(pid) { out.append(ProcessEdge(pid: pid, ppid: info.ppid)) }
        }
        return out
    }
}
