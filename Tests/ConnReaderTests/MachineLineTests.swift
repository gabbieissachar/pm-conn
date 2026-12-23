import Testing
import Foundation
@testable import ConnReader

/// The toolbar's words for a linked machine: the same texts and tones as `line()` in `prototype/machines.js`.
@Suite("Linked machines: the toolbar's line") struct MachineLineTests {
    let utc = TimeZone(identifier: "UTC")!
    /// 14:02 UTC on the first day of the epoch.
    let at: Double = 14 * 3600 + 2 * 60

    func line(_ m: MachineStatus) -> MachineLine { MachineLine.lines([m], timeZone: utc)[0] }

    @Test func thisMachineHasNoLineAndNoLinksGiveNone() {
        #expect(MachineLine.lines([]).isEmpty)
        #expect(MachineLine.lines([MachineStatus(id: "mac", isSelf: true)]).isEmpty)
    }

    @Test func upCountsSessionsAndSaysWhatIsHiddenAndTheClock() {
        #expect(line(MachineStatus(id: "sigma", label: "sigma-1", sessions: 1)).text == "sigma-1 · up · 1 session")
        #expect(line(MachineStatus(id: "sigma", label: "sigma-1")).text == "sigma-1 · up")
        let l = line(MachineStatus(id: "sigma", label: "sigma-1", sessions: 3, shadowed: 1, skew: -5))
        #expect(l.text == "sigma-1 · up · 3 sessions · 1 also on this machine, shown from here")
        #expect(l.badge == "sigma-1 · up · 3 sessions")
        #expect(l.short == "sigma-1 · up")
        #expect(l.tone == .ok)
        #expect(l.title == "Its clock is 5 s behind.")
    }

    @Test func notReachableSaysSinceWhenAndWhatIsShown() {
        let l = line(MachineStatus(id: "sigma", label: "sigma-1", status: .down, since: at, listedAt: at - 60, reason: "ssh failed", sessions: 2))
        #expect(l.text == "sigma-1 · not reachable since 14:02 · showing its list, last changed at 14:01")
        #expect(l.badge == "sigma-1 · not reachable since 14:02")
        #expect(l.short == "sigma-1 · not reachable")
        #expect(l.tone == .warn)
        #expect(l.title == "ssh failed")
        #expect(line(MachineStatus(id: "sigma", label: "sigma-1", status: .down, reason: "x")).text == "sigma-1 · not reachable")
        #expect(line(MachineStatus(id: "sigma", label: "sigma-1", status: .down, listedAt: 0, sessions: 1)).text == "sigma-1 · not reachable · showing its last list")
        #expect(line(MachineStatus(id: "sigma", label: "sigma-1", status: .down, reason: "connecting")).text == "sigma-1 · connecting…")
    }

    @Test func needsUpdateNamesTheCommitsOrTheVersions() {
        let l = line(MachineStatus(id: "sigma", label: "sigma-1", status: .needsUpdate, mine: .init(api: 2, commit: "aaaaaaaaaa"), theirs: .init(api: 1, commit: "dddddddddd")))
        #expect(l.text == "sigma-1 · needs update (this node is at aaaaaaa, sigma-1 at ddddddd): its sessions are not listed")
        #expect(l.badge == "sigma-1 · needs update")
        #expect(l.short == "sigma-1 · needs update")
        // The toolbar shows the state; the reason is whole in the tooltip.
        #expect(MachineLine.full([l]) == l.text)
        #expect(l.tone == .bad)
        let v = line(MachineStatus(id: "sigma", label: "sigma-1", status: .needsUpdate, mine: .init(api: 2), theirs: .init(api: 1)))
        #expect(v.text == "sigma-1 · needs update (this node speaks version 2, sigma-1 1): its sessions are not listed")
    }

    @Test func theBarNamesThemAll() {
        let lines = MachineLine.lines([MachineStatus(id: "mac", isSelf: true), MachineStatus(id: "a", sessions: 1), MachineStatus(id: "b", status: .down)], timeZone: utc)
        #expect(MachineLine.bar(lines) == "Linked machines: a · up · 1 session; b · not reachable")
        #expect(MachineLine.bar(lines, short: true) == "a · up; b · not reachable")
    }

    @Test func aLongBarDropsTheCountsBeforeAnyMachine() {
        let lines = MachineLine.lines([MachineStatus(id: "a", label: "sigma-1", sessions: 1), MachineStatus(id: "b", label: "macbook", sessions: 2)])
        #expect(MachineLine.bar(lines) == "Linked machines: sigma-1 · up; macbook · up")
        #expect(MachineLine.bar(lines, short: true) == "sigma-1 · up; macbook · up")
    }

    @Test func aBarTooLongEvenWithoutCountsNamesTheWorstAndCountsTheRest() {
        let lines = MachineLine.lines([
            MachineStatus(id: "a", label: "sigma-1", status: .down, since: at),
            MachineStatus(id: "b", label: "macbook", status: .needsUpdate),
        ], timeZone: utc)
        #expect(MachineLine.bar(lines) == "Linked machines: sigma-1 · not reachable; macbook · needs update")
        #expect(MachineLine.bar(lines, short: true) == "macbook · needs update + 1 more")
        let three = lines + MachineLine.lines([MachineStatus(id: "c", label: "studio")])
        #expect(MachineLine.bar(three) == "Linked machines: macbook · needs update + 2 more")
    }

    @Test func aVeryLongNameIsShortenedInTheToolbarOnly() {
        let l = line(MachineStatus(id: "x", label: "a-machine-with-a-very-long-name"))
        #expect(l.badge == "a-machine-…long-name · up")
        #expect(l.text == "a-machine-with-a-very-long-name · up")
    }

    /// Room for so many characters, in place of the view's measure in points.
    func room(_ count: Int) -> (String) -> Bool { { $0.count <= count } }

    @Test func aLongNameGivesWayInItsMiddleAndTheStateStaysWhole() {
        let lines = MachineLine.lines([MachineStatus(id: "a", label: "build-server-01", status: .needsUpdate)])
        #expect(MachineLine.bar(lines, short: true, fits: room(31)) == "build-server-01 · needs update")
        #expect(MachineLine.bar(lines, short: true, fits: room(26)) == "build…er-01 · needs update")
        // With no room at all the name stops at 3 characters and the state is still whole.
        #expect(MachineLine.bar(lines, short: true, fits: room(0)) == "b…1 · needs update")
        #expect(MachineLine.bar(lines, fits: room(43)) == "Linked machines: build…er-01 · needs update")
    }

    @Test func aNameOverTheCapIsShortenedFromTheWholeName() {
        let lines = MachineLine.lines([MachineStatus(id: "x", label: "a-machine-with-a-very-long-name")])
        #expect(MachineLine.bar(lines, short: true, fits: room(25)) == "a-machine-…long-name · up")
        #expect(MachineLine.bar(lines, short: true, fits: room(20)) == "a-machi…ng-name · up")
    }

    @Test func longNamesThatDifferAtTheirEndStillDo() {
        let lines = MachineLine.lines([MachineStatus(id: "a", label: "build-server-in-the-office-01"), MachineStatus(id: "b", label: "build-server-in-the-office-02")])
        #expect(lines.map(\.short) == ["build-serv…office-01 · up", "build-serv…office-02 · up"])
    }

    @Test func wordsThatHaveRoomAreUntouched() {
        let lines = MachineLine.lines([MachineStatus(id: "a", label: "sigma-1", status: .down, since: at)], timeZone: utc)
        #expect(MachineLine.bar(lines, short: true, fits: room(23)) == "sigma-1 · not reachable")
        #expect(MachineLine.bar(lines, fits: room(52)) == "Linked machines: sigma-1 · not reachable since 14:02")
        let tiny = MachineLine.lines([MachineStatus(id: "a", label: "mbp")])
        #expect(MachineLine.bar(tiny, short: true, fits: room(0)) == "mbp · up")
    }

    @Test func oneNameStandsForTheOthersAndGivesWay() {
        let lines = MachineLine.lines([MachineStatus(id: "a", label: "sigma-1"), MachineStatus(id: "b", label: "macbook-in-the-office", status: .needsUpdate)])
        #expect(MachineLine.bar(lines, short: true, fits: room(31)) == "mac…ice · needs update + 1 more")
        // Two that fit by count of characters but not by room are not both shown.
        let pair = MachineLine.lines([MachineStatus(id: "a", label: "sigma-1"), MachineStatus(id: "b", label: "macbook")])
        #expect(MachineLine.bar(pair, short: true, fits: room(21)) == "sigma-1 · up + 1 more")
    }

    @Test func aWiderWindowHasMoreRoomInSteps() {
        #expect(MachineLine.spare(windowWidth: 1000) == 0)
        #expect(MachineLine.spare(windowWidth: 1031) == 0)
        #expect(MachineLine.spare(windowWidth: 1032) == 16)
        #expect(MachineLine.spare(windowWidth: 1199) == 96)
        #expect(MachineLine.spare(windowWidth: 1200) == 0)
        #expect(MachineLine.spare(windowWidth: 1500) == 144)
    }
}
