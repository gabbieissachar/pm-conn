import Foundation

public enum PlanUsageFixtures {
    public static func mixed(now: Date) -> PlanReport {
        PlanReport(accounts: [account("work", "work", true, 42, 61, now), account("personal-2", "personal 2", false, 76, 88, now),
                             PlanAccount(id: "org2", label: "org2", primary: false, noReading: PlanNoReading(code: .expired, reason: "Its saved Claude sign-in has expired, and Conn never renews one."))], receivedAt: now)
    }
    public static func single(now: Date) -> PlanReport { PlanReport(accounts: [account("work", "work", true, 42, 61, now)], receivedAt: now) }
    public static func limit5(now: Date) -> PlanReport { PlanReport(accounts: [account("work", "work", true, 100, 61, now)], receivedAt: now) }
    public static func limitWeek(now: Date) -> PlanReport { PlanReport(accounts: [account("work", "work", true, 42, 100, now)], receivedAt: now) }
    /// Accounts that do not have the same windows: one with a week window only (the five-hour one is absent, not empty), one with both and one that cannot be read.
    public static func uneven(now: Date) -> PlanReport {
        PlanReport(accounts: [PlanAccount(id: "second", label: "second", primary: false, week: PlanWindow(kind: .week, percentUsed: 42, resetsAt: now.addingTimeInterval(86400), pace: .onPace), readAt: now),
                             account("team", "team", false, 76, 88, now),
                             PlanAccount(id: "third", label: "third", primary: false, noReading: PlanNoReading(code: .expired, reason: "Its saved Claude sign-in has expired, and Conn never renews one."))], receivedAt: now)
    }
    private static func account(_ id: String, _ label: String, _ primary: Bool, _ five: Double, _ week: Double, _ now: Date) -> PlanAccount {
        PlanAccount(id: id, label: label, primary: primary, five: PlanWindow(kind: .fiveHour, percentUsed: five, resetsAt: now.addingTimeInterval(3600), pace: five > 70 ? .ahead : .onPace, projectedExhaustedAt: now.addingTimeInterval(1800)),
                    week: PlanWindow(kind: .week, percentUsed: week, resetsAt: now.addingTimeInterval(86400), pace: week > 70 ? .ahead : .onPace), readAt: now)
    }
}
