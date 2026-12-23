import Combine
import ConnCore
import Foundation

@MainActor final class PlanUsageModel: ObservableObject {
    static let shownKey = "conn.planUsage.shown"
    @Published private(set) var rows: [PlanRow] = []
    @Published private(set) var shownID: String?
    @Published var listShown = false
    @Published private(set) var enabled = false
    private(set) var usesLiveSource = false
    private(set) var state = PlanUsageState()
    private let clock: () -> Date
    private let defaults: () -> UserDefaults
    private var source: (any PlanUsageSource)?
    private var readGeneration = 0
    private var visible: () -> Bool = { false }
    private var loop: Task<Void, Never>?
    var shownRow: PlanRow? { rows.first { $0.id == shownID } ?? rows.first }
    var multi: Bool { rows.count > 1 }

    init(clock: @escaping () -> Date = Date.init, defaults: (() -> UserDefaults)? = nil) { self.clock = clock; self.defaults = defaults ?? { AppModel.defaults } }
    func enable(source: PlanUsageSource, live: Bool = false, windowVisible: @escaping () -> Bool) {
        guard !enabled else { return }
        self.source = source; self.visible = windowVisible; usesLiveSource = live; enabled = true
        tick(); loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { return }; self.tick()
            }
        }
    }
    func disable() { readGeneration += 1; loop?.cancel(); loop = nil; source = nil; enabled = false; usesLiveSource = false; state = PlanUsageState(); rows = []; shownID = nil; listShown = false }
    func stop() { loop?.cancel(); loop = nil }
    func tick(now: Date? = nil) {
        guard enabled else { return }
        let at = now ?? clock()
        if state.isDue(now: at, windowVisible: visible()), state.begin(now: at), let source {
            startRead(source)
        }
        refreshRows()
    }
    func readNow() { guard enabled, !state.reading, state.begin(now: clock()), let source else { return }; refreshRows(); startRead(source) }
    func choose(_ id: String) { guard rows.contains(where: { $0.id == id }) else { return }; shownID = id; defaults().set(id, forKey: Self.shownKey); listShown = false }
    func awaitRead() async { while state.reading { try? await Task.sleep(nanoseconds: 20_000_000) } }
    private func startRead(_ source: any PlanUsageSource) {
        let generation = readGeneration
        Task {
            let result = await source.read()
            guard self.enabled, self.readGeneration == generation else { return }
            self.state.finish(result, now: self.clock())
            self.refreshRows()
        }
    }
    private func refreshRows() {
        let fresh = state.rows(now: clock(), savedID: defaults().string(forKey: Self.shownKey))
        if rows != fresh { rows = fresh }
        let next = PlanUsageChoice.shown(saved: defaults().string(forKey: Self.shownKey), accounts: fresh)
        if shownID != next { shownID = next }
    }
}

extension AppModel {
    func configurePlanUsage() {
        if !config.fixture && !Runtime.config.isScriptedLaunch { planUsage.enable(source: QuotaAxiSource(), live: true, windowVisible: { [weak self] in self?.windowVisible ?? false }) }
        else if config.fixtureUsage { planUsage.enable(source: ScriptedPlanSource([.report(PlanUsageFixtures.mixed(now: Date()))]), windowVisible: { [weak self] in self?.windowVisible ?? false }) }
        planUsage.$enabled.removeDuplicates().sink { [weak self] in self?.planUsageItemShown = $0 }.store(in: &cancellables)
    }
}
