import Testing
@testable import ConnCore

@Suite("Plan usage: toolbar room") struct ToolbarShareTests {
    @Test func measuredFreeRoom() {
        #expect(ToolbarShare.free(windowWidth: 1500, viewButtons: 3, focusRunning: false) == 494)
        #expect(ToolbarShare.free(windowWidth: 1000, viewButtons: 3, focusRunning: true) == 191)
        #expect(ToolbarShare.free(windowWidth: 964, viewButtons: 3, focusRunning: true) == 173)
    }
    @Test func machineLineGivesWayBeforeTheWidget() {
        let c = ToolbarShare.choose(free: 190, windowWidth: 1000, machine: [.wide: 100, .short: 60, .dot: 8], shapes: [.full: 130, .compact: 120, .tight: 100, .higherOnly: 80])
        #expect(c == ToolbarShare.Choice(machine: .short, shape: .compact))
    }
    @Test func wideLineCompactPrecedesShortLineFull() {
        let c = ToolbarShare.choose(free: 200, windowWidth: 1500, machine: [.wide: 100, .short: 60, .dot: 24], shapes: [.full: 110, .compact: 90, .tight: 80, .higherOnly: 70])
        #expect(c == ToolbarShare.Choice(machine: .wide, shape: .compact))
    }
    @Test func wideWordsAreUnavailableBelowTwelveHundred() {
        let c = ToolbarShare.choose(free: 200, windowWidth: 1100, machine: [.wide: 40, .short: 60, .dot: 24], shapes: [.full: 130, .compact: 120, .tight: 100, .higherOnly: 80])
        #expect(c == ToolbarShare.Choice(machine: .short, shape: .full))
    }
    @Test func widgetFallsBackToHigherOnlyWhenNecessary() {
        let c = ToolbarShare.choose(free: 90, windowWidth: 1000, machine: nil, shapes: [.full: 130, .compact: 120, .tight: 100, .higherOnly: 80])
        #expect(c == ToolbarShare.Choice(machine: nil, shape: .higherOnly))
    }
}
