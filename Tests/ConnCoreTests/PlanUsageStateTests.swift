import Foundation
import Testing
@testable import ConnCore

@Suite("Plan usage: what the bar says and when it reads") struct PlanUsageStateTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func report(_ p: Double = 42) -> PlanReadOutcome {
        let five = PlanWindow(kind: .fiveHour, percentUsed: p, resetsAt: now.addingTimeInterval(3600), pace: .ahead)
        let week = PlanWindow(kind: .week, percentUsed: 61, resetsAt: now.addingTimeInterval(86400))
        return .report(PlanReport(accounts: [PlanAccount(id: "work", label: "work", primary: true, five: five, week: week, readAt: now)], receivedAt: now))
    }

    @Test func colourFollowsTheRoundedNumber() {
        #expect(PlanLevel.of(percent: 69.4) == .ok)
        #expect(PlanLevel.of(percent: 69.6) == .warn)
        #expect(PlanLevel.of(percent: 84.4) == .warn)
        #expect(PlanLevel.of(percent: 84.6) == .bad)
    }
    @Test func firstReadUsesTheSavedLabel() {
        let s = PlanUsageState()
        #expect(s.rows(now: now, savedID: "work").first?.status == .firstRead)
    }
    @Test func aFailedReadKeepsTheLastNumberAndCountsItsAge() {
        var s = PlanUsageState(); _ = s.begin(now: now); s.finish(report(), now: now)
        _ = s.begin(now: now.addingTimeInterval(360)); s.finish(.failed(PlanFailure(reason: "offline", rateLimited: false)), now: now.addingTimeInterval(360))
        let row = s.rows(now: now.addingTimeInterval(360), savedID: nil).first
        #expect(row?.status == .old(minutes: 6, because: "offline"))
        #expect(row?.five?.percent == 42)
    }
    @Test func scheduleStartsImmediatelyAndThenEveryTwoMinutes() {
        var s = PlanUsageState(); #expect(s.isDue(now: now, windowVisible: true)); #expect(!s.isDue(now: now, windowVisible: false))
        _ = s.begin(now: now); s.finish(report(), now: now)
        #expect(!s.isDue(now: now.addingTimeInterval(119), windowVisible: true))
        #expect(s.isDue(now: now.addingTimeInterval(120), windowVisible: true))
    }
    @Test func namesAreCutFromBothEnds() {
        #expect(PlanUsageWords.cutName("personal 2", to: 8) == "pers…l 2")
        #expect(PlanUsageWords.cutName("personal 2", to: 4) == "pe…2")
    }
    @Test func theHotAccountUsesTheFourWordsShapes() {
        let row = PlanRow(id: "p", label: "personal 2", status: .current,
                          five: .init(percent: 76, level: .warn, ahead: true, resetsAt: nil, runsOutAt: nil),
                          week: .init(percent: 88, level: .bad, ahead: true, resetsAt: nil, runsOutAt: nil), readAt: now, reading: false)
        #expect(PlanUsageWords.text(PlanUsageWords.parts(row, shape: .full, now: now)) == "personal 2 5h 76% ahead wk 88% ahead")
        #expect(PlanUsageWords.text(PlanUsageWords.parts(row, shape: .compact, now: now)) == "pers…l 2 5h 76% ▲ wk 88% ▲")
        #expect(PlanUsageWords.text(PlanUsageWords.parts(row, shape: .tight, now: now)) == "pe…2 5h 76% ▲ wk 88% ▲")
        #expect(PlanUsageWords.text(PlanUsageWords.parts(row, shape: .higherOnly, now: now)) == "pe…2 wk 88% ▲")
    }
    @Test func firstWholeFailureSaysNothingReadable() {
        var s = PlanUsageState(); _ = s.begin(now: now); s.finish(.failed(PlanFailure(reason: "offline", rateLimited: false)), now: now)
        #expect(s.rows(now: now, savedID: nil).first?.status == .nothingReadable("offline"))
    }
    @Test func firstReadAndNoReadingWordsMatchTheBar() {
        let first = PlanRow(id: "work", label: "work", status: .firstRead, five: nil, week: nil, readAt: nil, reading: true)
        let none = PlanRow(id: "", label: "", status: .nothingReadable("offline"), five: nil, week: nil, readAt: nil, reading: false)
        let org = PlanRow(id: "org2", label: "org2", status: .noReading(PlanNoReading(code: .expired, reason: "sign-in expired")), five: nil, week: nil, readAt: nil, reading: false)
        #expect(PlanUsageWords.text(PlanUsageWords.parts(first, shape: .full, now: now)) == "work reading…")
        #expect(PlanUsageWords.text(PlanUsageWords.parts(none, shape: .full, now: now)) == "Claude usage: no reading")
        #expect(PlanUsageWords.text(PlanUsageWords.parts(org, shape: .full, now: now)) == "org2 no reading")
        #expect(PlanUsageWords.parts(none, shape: .full, now: now).contains(.marker(level: .warn, hollow: false)))
        #expect(PlanUsageWords.parts(org, shape: .full, now: now).contains(.marker(level: nil, hollow: true)))
    }
    @Test func oldAndDroppedWordsDoNotLookCurrent() {
        let old = PlanRow(id: "work", label: "work", status: .old(minutes: 6, because: "offline"),
                          five: .init(percent: 42, level: nil, ahead: false, resetsAt: nil, runsOutAt: nil),
                          week: .init(percent: 61, level: nil, ahead: false, resetsAt: nil, runsOutAt: nil), readAt: now, reading: false)
        let missing = PlanRow.Number(percent: nil, level: nil, ahead: false, resetsAt: nil, runsOutAt: nil)
        let dropped = PlanRow(id: "work", label: "work", status: .dropped(lastReadAt: now, because: "offline"), five: missing, week: missing, readAt: now, reading: false)
        #expect(PlanUsageWords.text(PlanUsageWords.parts(old, shape: .full, now: now)) == "work 5h 42% wk 61% old 6m")
        #expect(PlanUsageWords.text(PlanUsageWords.parts(dropped, shape: .full, now: now)) == "work 5h - wk - no reading")
    }
    @Test func limitsKeepTheirBackTimeInTheFullShape() {
        let back = now.addingTimeInterval(3600)
        let five = PlanRow(id: "work", label: "work", status: .limit(.fiveHour, back: back),
                           five: .init(percent: 100, level: .bad, ahead: false, resetsAt: back, runsOutAt: nil),
                           week: .init(percent: 61, level: .ok, ahead: false, resetsAt: back, runsOutAt: nil), readAt: now, reading: false)
        let week = PlanRow(id: "work", label: "work", status: .limit(.week, back: back),
                           five: .init(percent: 42, level: .ok, ahead: false, resetsAt: back, runsOutAt: nil),
                           week: .init(percent: 100, level: .bad, ahead: false, resetsAt: back, runsOutAt: nil), readAt: now, reading: false)
        #expect(PlanUsageWords.text(PlanUsageWords.parts(five, shape: .full, now: now)) == "work 5h limit back \(PlanUsageWords.resetText(back, now: now)) wk 61%")
        #expect(PlanUsageWords.parts(five, shape: .full, now: now).contains(.marker(level: .bad, hollow: false)))
        #expect(PlanUsageWords.text(PlanUsageWords.parts(week, shape: .full, now: now)) == "work 5h 42% wk limit back \(PlanUsageWords.resetText(back, now: now))")
        #expect(PlanUsageWords.text(PlanUsageWords.parts(week, shape: .tight, now: now)).contains("wk limit \(PlanUsageWords.resetText(back, now: now))"))
    }
    @Test func hoverNamesUnderPaceAndReadingAgain() {
        let row = PlanRow(id: "work", label: "work", status: .current,
                          five: .init(percent: 42, level: .ok, ahead: false, resetsAt: now.addingTimeInterval(3600), runsOutAt: nil, pace: .behind),
                          week: .init(percent: 61, level: .ok, ahead: false, resetsAt: now.addingTimeInterval(86_400), runsOutAt: nil, pace: .onPace),
                          readAt: now, reading: true)
        let hover = PlanUsageWords.hover(row, now: now, next: now.addingTimeInterval(120), multi: false)
        #expect(hover.contains("under pace"))
        #expect(hover.contains("on pace"))
        #expect(hover.contains("reading again now"))
        #expect(!hover.contains("next read about"))
    }
}
