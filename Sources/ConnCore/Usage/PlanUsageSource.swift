import Foundation

public protocol PlanUsageSource: Sendable { func read() async -> PlanReadOutcome }

public struct QuotaAxiSource: PlanUsageSource {
    private let runner: QuotaAxiRunner
    private let homeFolder: String
    private let clock: @Sendable () -> Date
    public init(runner: QuotaAxiRunner = QuotaAxiRunner(), homeFolder: String = NSHomeDirectory(), clock: @escaping @Sendable () -> Date = Date.init) {
        self.runner = runner; self.homeFolder = homeFolder; self.clock = clock
    }
    public func read() async -> PlanReadOutcome {
        let runner = self.runner, home = homeFolder, now = clock
        return await withCheckedContinuation { c in DispatchQueue.global(qos: .utility).async {
            let result = runner.run()
            if let why = result.launchError { c.resume(returning: .failed(PlanFailure(reason: why, rateLimited: false))); return }
            if result.timedOut { c.resume(returning: .failed(PlanFailure(reason: "quota-axi took longer than 60 seconds", rateLimited: false))); return }
            let data = Data(result.output.utf8)
            if result.status != 0 && (try? JSONSerialization.jsonObject(with: data)) == nil {
                let limited = result.output.range(of: "rate.?limit|too many requests", options: [.regularExpression, .caseInsensitive]) != nil
                c.resume(returning: .failed(PlanFailure(reason: "quota-axi stopped with status \(result.status)", rateLimited: limited))); return
            }
            c.resume(returning: PlanUsageDecoder.decode(data, homeFolder: home, now: now()))
        } }
    }
}

public final class ScriptedPlanSource: PlanUsageSource, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [PlanReadOutcome]
    private var index = 0
    private let repeatLast: Bool
    private let delay: TimeInterval
    public init(_ script: [PlanReadOutcome], repeatLast: Bool = true, delay: TimeInterval = 0) { self.script = script; self.repeatLast = repeatLast; self.delay = delay }
    public func push(_ outcome: PlanReadOutcome) { lock.lock(); script.append(outcome); lock.unlock() }
    public var reads: Int { lock.lock(); defer { lock.unlock() }; return index }
    public func read() async -> PlanReadOutcome {
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        lock.lock(); defer { lock.unlock() }
        guard !script.isEmpty else { return .failed(PlanFailure(reason: "no scripted reading", rateLimited: false)) }
        let item = script[min(index, script.count - 1)]; index += 1
        if !repeatLast && index > script.count { return .failed(PlanFailure(reason: "script ended", rateLimited: false)) }
        return item
    }
}
