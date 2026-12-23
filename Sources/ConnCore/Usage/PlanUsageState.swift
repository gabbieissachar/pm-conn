import Foundation

public struct PlanRow: Equatable, Sendable, Identifiable {
    public struct Number: Equatable, Sendable {
        public var percent: Int?
        public var level: PlanLevel?
        public var ahead: Bool
        public var pace: PlanPace
        public var resetsAt: Date?
        public var runsOutAt: Date?
        public init(percent: Int?, level: PlanLevel?, ahead: Bool, resetsAt: Date?, runsOutAt: Date?, pace: PlanPace = .unknown) {
            self.percent = percent; self.level = level; self.ahead = ahead; self.resetsAt = resetsAt; self.runsOutAt = runsOutAt; self.pace = pace
        }
    }
    public enum Status: Equatable, Sendable {
        case firstRead, current, old(minutes: Int, because: String), dropped(lastReadAt: Date?, because: String)
        case limit(PlanWindowKind, back: Date?), noReading(PlanNoReading), nothingReadable(String)
    }
    public var id: String
    public var label: String
    public var status: Status
    public var five: Number?
    public var week: Number?
    public var readAt: Date?
    public var reading: Bool
}

public struct PlanUsageState: Equatable, Sendable {
    public static let interval: TimeInterval = 120
    public static let rateLimitedWait: TimeInterval = 300
    public static let keepOldFor: TimeInterval = 1800
    public struct Failure: Equatable, Sendable { public var reason: String; public var at: Date }
    public private(set) var lastStartedAt: Date?
    public private(set) var reading = false
    public private(set) var failure: Failure?
    private var report: PlanReport?
    private var lastGood: [String: PlanAccount] = [:]
    private var rateLimitedWait = false

    public init() {}
    public var nextAttemptAt: Date? { lastStartedAt.map { $0.addingTimeInterval(rateLimitedWait ? Self.rateLimitedWait : Self.interval) } }
    public func isDue(now: Date, windowVisible: Bool) -> Bool { guard windowVisible, !reading else { return false }; return lastStartedAt == nil || now >= (nextAttemptAt ?? .distantPast) }
    @discardableResult public mutating func begin(now: Date) -> Bool {
        guard !reading else { return false }; reading = true; lastStartedAt = now; return true
    }
    public mutating func finish(_ outcome: PlanReadOutcome, now: Date) {
        reading = false
        switch outcome {
        case .report(let value):
            for account in value.accounts where account.noReading == nil && (account.five != nil || account.week != nil) { lastGood[account.id] = account }
            report = value; failure = nil; rateLimitedWait = value.accounts.allSatisfy { $0.noReading?.code == .rateLimited }
        case .failed(let value): failure = Failure(reason: value.reason, at: now); rateLimitedWait = value.rateLimited
        }
    }
    public func rows(now: Date, savedID: String?) -> [PlanRow] {
        guard let report else {
            let id = savedID ?? ""
            let label = savedID.map { PlanUsageDecoder.label(folderName: $0, primary: $0 == ".claude") } ?? ""
            let status: PlanRow.Status = failure.map { .nothingReadable($0.reason) } ?? .firstRead
            return [PlanRow(id: id, label: label, status: status, five: nil, week: nil, readAt: nil, reading: reading)]
        }
        let accounts = report.accounts
        return accounts.map { account in
            let prior = account.noReading.flatMap { _ in lastGood[account.id] } ?? account
            let age = prior.readAt.map { max(1, Int(now.timeIntervalSince($0) / 60)) } ?? 1
            let tooOld = age >= 30
            func number(_ w: PlanWindow?) -> PlanRow.Number? {
                guard let w, let p = w.percentUsed, !tooOld, !(w.resetsAt.map { $0 <= now } ?? false) else { return w == nil ? nil : PlanRow.Number(percent: nil, level: nil, ahead: false, resetsAt: w?.resetsAt, runsOutAt: nil) }
                let rounded = Int(p.rounded(.toNearestOrAwayFromZero))
                let out = w.pace == .ahead ? w.projectedExhaustedAt : nil
                return PlanRow.Number(percent: rounded, level: failure == nil ? PlanLevel.of(percent: p) : nil, ahead: failure == nil && w.pace == .ahead, resetsAt: w.resetsAt, runsOutAt: out.flatMap { t in (w.resetsAt == nil || t < w.resetsAt!) ? t : nil }, pace: failure == nil ? w.pace : .unknown)
            }
            let five = number(prior.five), week = number(prior.week)
            let status: PlanRow.Status
            if let no = account.noReading {
                if prior.five != nil || prior.week != nil { status = tooOld ? .dropped(lastReadAt: prior.readAt, because: no.reason) : .old(minutes: age, because: no.reason) }
                else { status = .noReading(no) }
            }
            else if tooOld || failure != nil { status = tooOld ? .dropped(lastReadAt: prior.readAt, because: failure?.reason ?? "reading expired") : .old(minutes: age, because: failure?.reason ?? "read failed") }
            else if (five?.percent ?? 0) >= 100 { status = .limit(.fiveHour, back: five?.resetsAt) }
            else if (week?.percent ?? 0) >= 100 { status = .limit(.week, back: week?.resetsAt) }
            else if five?.percent == nil && week?.percent == nil { status = .dropped(lastReadAt: prior.readAt, because: "no reading") }
            else { status = .current }
            return PlanRow(id: prior.id, label: prior.label, status: status, five: five, week: week, readAt: prior.readAt, reading: reading)
        }
    }
}

public enum PlanUsageChoice {
    public static func shown(saved: String?, accounts: [PlanRow]) -> String? { saved.flatMap { id in accounts.contains(where: { $0.id == id }) ? id : nil } ?? accounts.first?.id }
}
