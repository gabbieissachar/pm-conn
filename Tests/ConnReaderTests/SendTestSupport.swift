import Testing
import Foundation
@testable import ConnReader

/// A clock a test moves by hand: a timer fires when `advance` passes its time, in order, so no test waits for a real Undo window.
@MainActor final class ManualClock: SendClock {
    var time: Double
    private var timers: [(id: Int, due: Double, fn: @MainActor () -> Void)] = []
    private var next = 0
    init(start: Double = 1_800_000_000) { time = start }
    func now() -> Double { time }
    func after(_ seconds: Double, _ fn: @escaping @MainActor () -> Void) -> Int {
        next += 1
        timers.append((next, time + seconds, fn))
        return next
    }
    func cancel(_ handle: Int) { timers.removeAll { $0.id == handle } }
    var pending: Int { timers.count }
    func advance(_ seconds: Double) {
        let target = time + seconds
        while let t = timers.filter({ $0.due <= target }).min(by: { $0.due < $1.due }) {
            time = max(time, t.due)
            timers.removeAll { $0.id == t.id }
            t.fn()
        }
        time = target
    }
}

enum BarFixtures {
    static let conv = "aaaaaaaa-0000-4000-8000-000000000001"
    static let other = "bbbbbbbb-0000-4000-8000-000000000002"

    static func entry(_ id: String = conv, ids: [String]? = nil, pane: String? = "Atlas") -> LiveIndex.Entry {
        LiveIndex.Entry(id: id, ids: ids ?? [id], object: "s/\(id).json", stamp: "1", pane: pane)
    }

    @MainActor static func bar(sender: ReaderSending? = FixtureSender(), clock: ManualClock? = nil, gate: SendGate = OpenSendGate(),
                               storage: DraftStorage = MemoryDraftStorage(), entry: LiveIndex.Entry? = entry()) -> (MessageBarModel, ManualClock) {
        let clock = clock ?? ManualClock()
        let bar = MessageBarModel(clock: clock, drafts: DraftStore(storage: storage, now: { clock.time }), sender: sender, gate: gate)
        bar.setConversation(entry)
        return (bar, clock)
    }

    /// Lets the one request a release started finish.
    @MainActor static func settle(_ bar: MessageBarModel, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain({ !bar.flight }, sourceLocation: sourceLocation)
    }
}
