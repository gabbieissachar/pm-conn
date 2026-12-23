import Foundation

public enum PlanWindowKind: String, Equatable, Sendable {
    case fiveHour = "5h"
    case week = "wk"
}

public enum PlanPace: Equatable, Sendable { case ahead, onPace, behind, unknown }

public enum PlanLevel: Equatable, Sendable {
    case ok, warn, bad

    public static func of(percent: Double) -> PlanLevel {
        let rounded = Int(percent.rounded(.toNearestOrAwayFromZero))
        if rounded >= 85 { return .bad }
        if rounded >= 70 { return .warn }
        return .ok
    }
}

public struct PlanWindow: Equatable, Sendable {
    public var kind: PlanWindowKind
    public var percentUsed: Double?
    public var resetsAt: Date?
    public var pace: PlanPace
    public var projectedExhaustedAt: Date?

    public init(kind: PlanWindowKind, percentUsed: Double?, resetsAt: Date?, pace: PlanPace = .unknown, projectedExhaustedAt: Date? = nil) {
        self.kind = kind; self.percentUsed = percentUsed; self.resetsAt = resetsAt; self.pace = pace; self.projectedExhaustedAt = projectedExhaustedAt
    }
}

public struct PlanNoReading: Equatable, Sendable {
    public enum Code: String, Equatable, Sendable { case needsApproval, expired, needsSignIn, rateLimited, unavailable }
    public var code: Code
    public var reason: String
    public var lastReadAt: Date?

    public init(code: Code, reason: String, lastReadAt: Date? = nil) { self.code = code; self.reason = reason; self.lastReadAt = lastReadAt }
}

public struct PlanAccount: Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var primary: Bool
    public var five: PlanWindow?
    public var week: PlanWindow?
    public var readAt: Date?
    public var noReading: PlanNoReading?

    public init(id: String, label: String, primary: Bool, five: PlanWindow? = nil, week: PlanWindow? = nil, readAt: Date? = nil, noReading: PlanNoReading? = nil) {
        self.id = id; self.label = label; self.primary = primary; self.five = five; self.week = week; self.readAt = readAt; self.noReading = noReading
    }
}

public struct PlanReport: Equatable, Sendable {
    public var accounts: [PlanAccount]
    public var receivedAt: Date
    public init(accounts: [PlanAccount], receivedAt: Date) { self.accounts = accounts; self.receivedAt = receivedAt }
}

public struct PlanFailure: Equatable, Sendable {
    public var reason: String
    public var rateLimited: Bool
    public init(reason: String, rateLimited: Bool) { self.reason = reason; self.rateLimited = rateLimited }
}

public enum PlanReadOutcome: Equatable, Sendable { case report(PlanReport), failed(PlanFailure) }
