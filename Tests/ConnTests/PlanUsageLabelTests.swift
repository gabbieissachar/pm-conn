import AppKit
import ConnCore
import ConnReader
import SwiftUI
import Testing
@testable import Conn

/// The title bar's usage item as the app draws it, hosted with no window. The toolbar offers it whatever room is left; it must say its figures whole in any room.
@Suite("Plan usage: the bar never cuts a figure off") @MainActor struct PlanUsageLabelTests {
    struct Case: CustomTestStringConvertible, Sendable {
        var shown: String
        var alone: Bool
        var reading: Bool
        var testDescription: String { "\(shown) \(alone ? "alone" : "among others") \(reading ? "reading" : "idle")" }
    }

    /// `second` has a week window only, `team` has both.
    nonisolated static let cases: [Case] = ["second", "team"].flatMap { shown in
        [false, true].flatMap { alone in [false, true].map { Case(shown: shown, alone: alone, reading: $0) } }
    }
    static let windows = [1000.0, 1200.0, 1500.0]
    static let machines = MachineLine.lines([MachineStatus(id: "sigma", label: "sigma-1", sessions: 9)])

    private func usage(_ c: Case) async -> (PlanUsageModel, HeldPlanSource) {
        var accounts = PlanUsageFixtures.uneven(now: Date()).accounts
        accounts = accounts.filter { $0.id == c.shown } + (c.alone ? [] : accounts.filter { $0.id != c.shown })
        let source = HeldPlanSource(.report(PlanReport(accounts: accounts, receivedAt: Date())))
        let suite = "dev.local.conn.test.planUsageLabel"
        let model = PlanUsageModel(defaults: { UserDefaults(suiteName: suite)! })
        source.release()
        model.enable(source: source, windowVisible: { true })
        await model.awaitRead()
        if c.reading { model.readNow() }
        return (model, source)
    }

    private func done(_ model: PlanUsageModel, _ source: HeldPlanSource) async {
        source.release()
        await model.awaitRead()
        model.disable()
    }

    private func item(_ model: PlanUsageModel, window: Double) -> PlanUsageToolbarItem {
        PlanUsageToolbarItem(model: model, windowWidth: window, viewButtons: 2, focusRunning: false, machineLines: Self.machines)
    }

    private func width(_ view: PlanUsageToolbarItem, offered: Double) -> Double {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: offered, height: 40)).width
    }

    @Test("an account without a five-hour window shows none") func absentWindow() async {
        let (model, source) = await usage(Case(shown: "second", alone: false, reading: false))
        let row = model.shownRow
        #expect(row?.five == nil)
        #expect(row.map { PlanUsageWords.text(PlanUsageWords.parts($0, shape: .full, now: Date())) } == "second wk 42%")
        await done(model, source)
    }

    @Test("offered less room than it needs, the item keeps its own width", arguments: cases) func keepsItsWidth(_ c: Case) async {
        let (model, source) = await usage(c)
        #expect(model.state.reading == c.reading)
        for window in Self.windows {
            let view = item(model, window: window)
            let own = width(view, offered: 10_000)
            let squeezed = width(view, offered: own - 40)
            #expect(squeezed >= own - 0.5, "window \(Int(window)): own \(own), offered 40 less, drew \(squeezed)")
        }
        await done(model, source)
    }

    @Test("the width the toolbar shares out covers what the item draws", arguments: cases) func plannedCoversDrawn(_ c: Case) async {
        let (model, source) = await usage(c)
        for window in Self.windows {
            let view = item(model, window: window)
            let drawn = width(view, offered: 10_000)
            let planned = PlanUsageMeasure.width(model.shownRow, shape: view.selectedShape, multi: model.multi)
            #expect(planned >= drawn - 0.5, "window \(Int(window)), \(view.selectedShape): planned \(planned), drawn \(drawn)")
        }
        await done(model, source)
    }

    /// Every state the item can be in, made by the model's own state machine from made-up reports.
    static func rows() -> [PlanRow] {
        let now = Date()
        func rows(_ outcomes: [PlanReadOutcome], after: TimeInterval = 0) -> [PlanRow] {
            var state = PlanUsageState()
            for outcome in outcomes { state.begin(now: now); state.finish(outcome, now: now) }
            return state.rows(now: now.addingTimeInterval(after), savedID: "second")
        }
        let mixed = PlanReadOutcome.report(PlanUsageFixtures.mixed(now: now))
        let failed = PlanReadOutcome.failed(PlanFailure(reason: "offline", rateLimited: false))
        let first = rows([]), nothing = rows([failed])
        let current = rows([mixed]) + rows([.report(PlanUsageFixtures.uneven(now: now))])
        let limits = rows([.report(PlanUsageFixtures.limit5(now: now))]) + rows([.report(PlanUsageFixtures.limitWeek(now: now))])
        let old = rows([mixed, failed], after: 300), dropped = rows([mixed, failed], after: 2700)
        return first + nothing + current + limits + old + dropped
    }

    private static func kind(_ status: PlanRow.Status) -> String {
        switch status {
        case .firstRead: "first read"; case .current: "current"; case .old: "old"; case .dropped: "dropped"
        case .limit: "limit"; case .noReading: "no reading"; case .nothingReadable: "nothing readable"
        }
    }

    @Test("the planned width covers what every part draws, in every shape, and is not far over it") func plannedCoversEveryPart() {
        let rows = Self.rows()
        #expect(Set(rows.map { Self.kind($0.status) }).count == 7, "a state is not covered: \(Set(rows.map { Self.kind($0.status) }))")
        for row in rows {
            for shape in PlanUsageShape.allCases {
                for multi in [false, true] {
                    let label = PlanUsageLabel(row: row, shape: shape, multi: multi, reading: true)
                    let drawn = NSHostingController(rootView: label).sizeThatFits(in: CGSize(width: 10_000, height: 40)).width
                    let planned = PlanUsageMeasure.width(row, shape: shape, multi: multi)
                    let words = PlanUsageWords.text(PlanUsageLabel.parts(row, shape: shape))
                    #expect(planned >= drawn - 0.5 && planned <= drawn + 8, "\(words) multi=\(multi): planned \(planned), drawn \(drawn)")
                }
            }
        }
    }
}
