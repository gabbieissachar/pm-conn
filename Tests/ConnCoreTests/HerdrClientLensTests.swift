import Testing
import Foundation
@testable import ConnCore

/// The rules of the embedded client lens (ROADMAP N5): the fleet's size and its debounce, the 65-column guard, the keyboard lock, and when the client exists.
@Suite("Herdr client lens rules") struct HerdrClientLensTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
    func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

    // MARK: the fit and the guard

    @Test func theGridIsTheWholeCellsThatFitTheArea() {
        // 7.2 by 15 point cells in a 1100 by 600 area.
        #expect(ClientFleetFit.fit(areaWidth: 1100, areaHeight: 600, cellWidth: 7.2, cellHeight: 15) == .grid(ClientGrid(cols: 152, rows: 40)))
        // A width that is a whole number of cells does not land one short.
        #expect(ClientFleetFit.fit(areaWidth: 7.2 * 100, areaHeight: 15 * 30, cellWidth: 7.2, cellHeight: 15) == .grid(ClientGrid(cols: 100, rows: 30)))
    }

    @Test func sixtyFourColumnsIsStillThePhoneLayoutAndSixtyFiveIsFine() {
        let cell: CGFloat = 8
        #expect(ClientFleetFit.fit(areaWidth: 63 * cell, areaHeight: 400, cellWidth: cell, cellHeight: 16) == .tooNarrow(columns: 63, missingPoints: 16))
        #expect(ClientFleetFit.fit(areaWidth: 64 * cell, areaHeight: 400, cellWidth: cell, cellHeight: 16) == .tooNarrow(columns: 64, missingPoints: 8))
        #expect(ClientFleetFit.fit(areaWidth: 65 * cell, areaHeight: 400, cellWidth: cell, cellHeight: 16) == .grid(ClientGrid(cols: 65, rows: 25)))
        #expect(ClientFleetFit.minimumColumns == 65)
    }

    @Test func aTooNarrowAreaSaysHowMuchWiderItMustBe() {
        let fit = ClientFleetFit.fit(areaWidth: 400, areaHeight: 400, cellWidth: 8, cellHeight: 16)
        let text = ClientFleetFit.notice(for: fit) ?? ""
        #expect(text.contains("65 columns") && text.contains("120 points"), "\(text)")
        #expect(ClientFleetFit.notice(for: .grid(ClientGrid(cols: 80, rows: 24))) == nil)
    }

    @Test func aVeryShortAreaIsNotAScreenEither() {
        #expect(ClientFleetFit.fit(areaWidth: 800, areaHeight: 30, cellWidth: 8, cellHeight: 16) == .tooShort(rows: 1))
    }

    @Test func nothingFitsAnEmptyOrDegenerateArea() {
        for (w, h, cw, ch) in [(0.0, 400.0, 8.0, 16.0), (800.0, 0.0, 8.0, 16.0), (800.0, 400.0, 0.0, 16.0), (-1.0, 400.0, 8.0, 16.0)] {
            if case .grid = ClientFleetFit.fit(areaWidth: CGFloat(w), areaHeight: CGFloat(h), cellWidth: CGFloat(cw), cellHeight: CGFloat(ch)) { Issue.record("a grid for \(w)x\(h) at \(cw)x\(ch)") }
        }
    }

    // MARK: mouse reports (the second layer of the lock)

    @Test func everyFormOfMouseReportIsRecognised() {
        func r(_ s: String) -> Bool { ClientMouseReport.isReport(Array(s.utf8)[...]) }
        #expect(r("\u{1b}[<0;12;7M") && r("\u{1b}[<0;12;7m"))                // SGR press and release
        #expect(r("\u{1b}[<35;130;40M"))                                       // SGR motion
        #expect(r("\u{1b}[<64;1;1M") && r("\u{1b}[<65;222;60M"))              // SGR wheel
        #expect(r("\u{1b}[<0;1204;803M"))                                      // SGR pixel
        #expect(r("\u{1b}[M !!") && r("\u{1b}[M#\u{7f}\u{7f}"))               // X10 and UTF-8 (three coded bytes)
        #expect(r("\u{1b}[32;12;7M"))                                          // urxvt
    }

    @Test func keysRepliesAndTextAreNeverMouseReports() {
        func r(_ s: String) -> Bool { ClientMouseReport.isReport(Array(s.utf8)[...]) }
        for s in ["x", "hello\r", "\u{1b}", "\u{1b}[A", "\u{1b}[1;5A", "\u{1b}[15;2~", "\u{1b}[97;5u", "\u{1b}[I", "\u{1b}[O", "\u{1b}[?1;2c", "\u{1b}[12;40R",
                  "\u{1b}]11;rgb:0000/0000/0000\u{1b}\\", "\u{1b}[200~paste\u{1b}[201~", "\u{2}w5", "\u{1b}[<0;12M", "\u{1b}[<0;a;7M", "\u{1b}[32;12M", "\u{1b}[<0;12;7x"] {
            #expect(!r(s), "\(s.debugDescription) was taken for a mouse report")
        }
        #expect(!ClientMouseReport.isReport([][...]))
    }

    // MARK: the debounce

    @Test func theFirstGridIsCommittedAtOnce() {
        var d = ClientFitDebounce()
        #expect(d.observe(ClientGrid(cols: 150, rows: 40), at: at(0)) == .apply(ClientGrid(cols: 150, rows: 40)))
        #expect(d.committed == ClientGrid(cols: 150, rows: 40))
    }

    @Test func aDragOfFortyStepsIsOneCommitAfterItGoesQuiet() {
        var d = ClientFitDebounce(delay: 0.35, maxWait: 2)
        _ = d.observe(ClientGrid(cols: 150, rows: 40), at: at(0))
        var applies = 0
        // 40 steps, 30 ms apart: a drag that lasts 1.2 s.
        for i in 1...40 {
            let a = d.observe(ClientGrid(cols: 150 - i, rows: 40), at: at(Double(i) * 0.03))
            if case .apply = a { applies += 1 }
            if case .wait = a {} else if case .apply = a {} else { Issue.record("step \(i) was \(a)") }
        }
        #expect(applies == 0, "a step of the drag resized the fleet")
        // The timer fires before the drag is quiet: still waiting.
        if case .wait = d.tick(at: at(1.2 + 0.1)) {} else { Issue.record("committed before the drag was quiet") }
        // Quiet for the delay: one commit, of the last grid.
        #expect(d.tick(at: at(1.2 + 0.4)) == .apply(ClientGrid(cols: 110, rows: 40)))
        #expect(d.committed == ClientGrid(cols: 110, rows: 40) && d.pending == nil)
        #expect(d.tick(at: at(5)) == .none)
    }

    @Test func aDragThatReturnsToTheCommittedGridCommitsNothing() {
        var d = ClientFitDebounce()
        _ = d.observe(ClientGrid(cols: 150, rows: 40), at: at(0))
        _ = d.observe(ClientGrid(cols: 120, rows: 40), at: at(0.1))
        #expect(d.observe(ClientGrid(cols: 150, rows: 40), at: at(0.2)) == .none)
        #expect(d.pending == nil)
        #expect(d.tick(at: at(2)) == .none)
    }

    @Test func aDragThatNeverGoesQuietCommitsAtMostEveryMaxWait() {
        var d = ClientFitDebounce(delay: 0.35, maxWait: 2)
        _ = d.observe(ClientGrid(cols: 150, rows: 40), at: at(0))
        var commits: [Double] = []
        var now = 0.0
        // A step every 100 ms for 7 s: never quiet for 0.35 s.
        for i in 1...70 {
            now = Double(i) * 0.1
            _ = d.observe(ClientGrid(cols: 150 - i, rows: 40), at: at(now))
            if case .apply = d.tick(at: at(now)) { commits.append(now) }
        }
        #expect(commits.count >= 3 && commits.count <= 4, "commits at \(commits)")
        for (a, b) in zip(commits, commits.dropFirst()) { #expect(b - a >= 1.9, "two commits \(b - a) s apart") }
    }

    @Test func fitNowCommitsTheNewestGridEvenWhenTheClientAlreadyHasIt() {
        var d = ClientFitDebounce()
        _ = d.observe(ClientGrid(cols: 150, rows: 40), at: at(0))
        #expect(d.fitNow(ClientGrid(cols: 150, rows: 40), at: at(1)) == ClientGrid(cols: 150, rows: 40))
        _ = d.observe(ClientGrid(cols: 120, rows: 40), at: at(2))
        #expect(d.fitNow(nil, at: at(2.05)) == ClientGrid(cols: 120, rows: 40))      // the pending grid, with no wait
        #expect(d.pending == nil && d.committed == ClientGrid(cols: 120, rows: 40))
        var fresh = ClientFitDebounce()
        #expect(fresh.fitNow(nil, at: at(0)) == nil)
    }

    @Test func resetMakesTheNextGridAFirstOne() {
        var d = ClientFitDebounce()
        _ = d.observe(ClientGrid(cols: 150, rows: 40), at: at(0))
        d.reset()
        #expect(d.observe(ClientGrid(cols: 100, rows: 30), at: at(9)) == .apply(ClientGrid(cols: 100, rows: 30)))
    }

    // MARK: the lock

    @Test func aNewLockIsLocked() {
        let lock = ClientKeyboardLock()
        #expect(lock.taken == false && lock.label == "Keyboard locked" && lock.menuTitle == "Take the Keyboard")
    }

    @Test func lockedDropsEveryKeyAndMouseEventAimedAtTheClientExceptCommandChords() {
        let lock = ClientKeyboardLock()
        #expect(lock.decide(.key(command: false), onClient: true) == .drop)
        #expect(lock.decide(.pointer, onClient: true) == .drop)
        #expect(lock.decide(.wheel, onClient: true) == .drop)
        #expect(lock.decide(.key(command: true), onClient: true) == .pass)       // Cmd chords stay Conn's
    }

    @Test func anEventNotAimedAtTheClientIsNeverTouched() {
        let lock = ClientKeyboardLock()
        for input in [ClientInput.key(command: false), .key(command: true), .pointer, .wheel] {
            #expect(lock.decide(input, onClient: false) == .pass)
        }
    }

    @Test func takenPassesEverythingAndLockingAgainDropsAgain() {
        var lock = ClientKeyboardLock()
        lock.take()
        #expect(lock.taken && lock.label == "Keyboard is yours" && lock.menuTitle == "Give the Keyboard Back")
        for input in [ClientInput.key(command: false), .key(command: true), .pointer, .wheel] {
            #expect(lock.decide(input, onClient: true) == .pass)
        }
        lock.giveBack()
        #expect(lock.decide(.key(command: false), onClient: true) == .drop)
        lock.toggle(); #expect(lock.taken); lock.toggle(); #expect(!lock.taken)
    }

    @Test func theLockTextsSayWhatTheyDo() {
        var lock = ClientKeyboardLock()
        #expect(lock.hint.contains("not sent") && lock.hint.contains("Cmd+L"))
        lock.take()
        #expect(lock.hint.contains("go to the focused agent") && lock.hint.contains("Cmd+L"))
    }

    // MARK: when the client exists

    @Test func showingTheLensAttachesTheClientUnlessStoppedOrScripted() {
        typealias A = ClientLensAttach
        #expect(A.action(showing: true, running: false, stoppedByPerson: false, scripted: false, hiddenFor: nil) == .attach)
        #expect(A.action(showing: true, running: true, stoppedByPerson: false, scripted: false, hiddenFor: nil) == .none)
        #expect(A.action(showing: true, running: false, stoppedByPerson: true, scripted: false, hiddenFor: nil) == .none)       // Stop stays stopped
        #expect(A.action(showing: true, running: false, stoppedByPerson: false, scripted: true, hiddenFor: nil) == .none)       // a scripted launch never attaches
    }

    @Test func aHiddenLensDetachesAfterTheGraceNotBefore() {
        typealias A = ClientLensAttach
        #expect(A.action(showing: false, running: true, stoppedByPerson: false, scripted: false, hiddenFor: 0.5) == .none)
        #expect(A.action(showing: false, running: true, stoppedByPerson: false, scripted: false, hiddenFor: A.hideGrace - 0.01) == .none)
        #expect(A.action(showing: false, running: true, stoppedByPerson: false, scripted: false, hiddenFor: A.hideGrace) == .detach)
        #expect(A.action(showing: false, running: false, stoppedByPerson: false, scripted: false, hiddenFor: 60) == .none)
        #expect(A.action(showing: false, running: true, stoppedByPerson: true, scripted: false, hiddenFor: 60) == .detach)
    }

    @Test func aHiddenLensNeverAttachesAndTheWaitIsTheRestOfTheGrace() {
        typealias A = ClientLensAttach
        #expect(A.action(showing: false, running: false, stoppedByPerson: false, scripted: false, hiddenFor: 1) == .none)
        #expect(A.detachesIn(showing: false, running: true, hiddenFor: 2) == A.hideGrace - 2)
        #expect(A.detachesIn(showing: false, running: true, hiddenFor: 99) == 0)
        #expect(A.detachesIn(showing: true, running: true, hiddenFor: nil) == nil)
        #expect(A.detachesIn(showing: false, running: false, hiddenFor: 1) == nil)
    }
}
