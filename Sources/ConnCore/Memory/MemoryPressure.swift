// The memory line (README "The memory line in the status bar"): when the Mac is short of memory, the status bar names the three agents that hold the most and says how much swap is in use.
// This file is the pure part: the pressure level and swap as values, the rule for when the line shows, and the words it says. Reading the kernel is `MemoryProbe`; the process tree and the sums are
// `ProcessTree.swift`. No clock, no process, no window: the machine is given the time, so every rule is a test.
//
// The rule (the owner's answer I10=A, with Q2=b of the plan): the line shows once the system's memory pressure has been at warning or critical for **2 minutes in a row**, or swap in use has been
// above **6 GB for 10 minutes in a row**. It stays while either still holds, and for **30 minutes after both have cleared**, so a line that came and went is still on the screen when the person looks up.
import Foundation
import Darwin

/// The kernel's memory pressure: `kern.memorystatus_vm_pressure_level` is 1 (normal), 2 (warning) or 4 (critical).
public enum MemoryLevel: Int, Equatable, Sendable {
    case normal = 1
    case warning = 2
    case critical = 4

    /// Anything the kernel says that is not one of the three is normal: the line must never show on a number nobody defined.
    public init(kernel value: Int) { self = MemoryLevel(rawValue: value) ?? .normal }
}

/// Why the line is showing now.
public enum MemoryLineReason: Equatable, Sendable {
    case critical
    case warning
    /// Pressure is normal but swap has been high for long enough.
    case swap
    /// Both have cleared; the line stays for the rest of its 30 minutes.
    case eased
}

public struct MemoryLineMachine: Equatable, Sendable {
    public static let pressureSeconds: TimeInterval = 120
    public static let swapSeconds: TimeInterval = 600
    public static let swapBytes: UInt64 = 6 * 1_073_741_824
    public static let easeSeconds: TimeInterval = 1800

    private var pressureSince: TimeInterval?
    private var swapSince: TimeInterval?
    private var clearSince: TimeInterval?
    public private(set) var shown = false

    public init() {}

    /// One reading, at `now` (seconds, any steady clock). `swapUsed` nil: unreadable, so it counts as not high. Returns why the line shows, nil when it does not.
    @discardableResult
    public mutating func update(level: MemoryLevel, swapUsed: UInt64?, now: TimeInterval) -> MemoryLineReason? {
        let pressured = level != .normal
        let swapHigh = (swapUsed ?? 0) > Self.swapBytes
        // "In a row": a reading that is fine starts the count again, so a pressure that comes and goes around the two minutes never shows the line.
        pressureSince = pressured ? (pressureSince ?? now) : nil
        swapSince = swapHigh ? (swapSince ?? now) : nil
        let pressureHeld = pressureSince.map { now - $0 >= Self.pressureSeconds } ?? false
        let swapHeld = swapSince.map { now - $0 >= Self.swapSeconds } ?? false
        if pressureHeld || swapHeld {
            shown = true; clearSince = nil
        } else if shown {
            if pressured || swapHigh {
                clearSince = nil          // still bad, only not for long enough to start it: once up it stays up
            } else {
                clearSince = clearSince ?? now
                if now - clearSince! >= Self.easeSeconds { shown = false; clearSince = nil }
            }
        }
        guard shown else { return nil }
        if level == .critical { return .critical }
        if level == .warning { return .warning }
        return swapHigh ? .swap : .eased
    }
}

/// One agent's memory: its name and the footprint of its whole process tree.
public struct AgentFootprint: Equatable, Sendable {
    public var name: String
    public var bytes: UInt64
    public init(name: String, bytes: UInt64) { self.name = name; self.bytes = bytes }
}

public enum MemoryLine {
    /// "1.4 GB" from a gigabyte up, "640 MB" below it.
    public static func size(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / 1_048_576
        // "1024 MB" is a gigabyte said badly: from the first size that rounds to it, the unit is GB.
        if mb.rounded() >= 1024 { return String(format: "%.1f GB", Double(bytes) / 1_073_741_824) }
        return String(format: "%.0f MB", mb)
    }

    /// The words of the line: why, the swap in use, then the biggest agents with their sizes. No agents (Herdr could not be asked, or no agent has memory this user may read) leaves that part out; it is never an error.
    public static func text(reason: MemoryLineReason, swapUsed: UInt64?, agents: [AgentFootprint]) -> String {
        var parts: [String]
        switch reason {
        case .critical: parts = ["Memory critical"]
        case .warning: parts = ["Memory warning"]
        case .swap: parts = ["Swap is high"]
        case .eased: parts = ["Memory pressure has eased"]
        }
        if let swap = swapUsed { parts.append("swap \(size(swap))") }
        if !agents.isEmpty { parts.append("biggest agents: " + agents.map { "\($0.name) \(size($0.bytes))" }.joined(separator: ", ")) }
        return parts.joined(separator: " \u{b7} ")
    }
}

/// The kernel's answers. Both calls are sysctl reads: no process is touched and nothing is written.
public enum MemoryProbe {
    public static func level() -> MemoryLevel {
        var v: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &v, &size, nil, 0) == 0 else { return .normal }
        return MemoryLevel(kernel: Int(v))
    }

    /// Swap in use, in bytes (`vm.swapusage`); nil if the kernel does not say.
    public static func swapUsed() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return usage.xsu_used
    }
}
