// The setup guide's words (the owner's answers D1 to D4 on the phone-alerts evaluation, 2026-11-14): what a Focus made from the guide silences and what it does not,
// the numbers the guide quotes, and what the red warning and the 10-second test say.
import Testing
import Foundation
import ConnCore

@Suite("Focus setup guide") struct FocusSetupGuideTests {
    private func text(_ id: FocusSetupGuide.StepID) -> String { FocusSetupGuide.steps.first { $0.id == id }?.text ?? "" }

    @Test func everyStepIsThereOnceAndInTheOrderTheGuideNumbersThem() {
        #expect(FocusSetupGuide.steps.map(\.id) == FocusSetupGuide.StepID.allCases)
        #expect(Set(FocusSetupGuide.steps.map(\.title)).count == FocusSetupGuide.steps.count)
        #expect(FocusSetupGuide.number(of: .makeFocus) == 1 && FocusSetupGuide.number(of: .check) == FocusSetupGuide.steps.count)
        #expect(FocusSetupGuide.steps.allSatisfy { !$0.title.isEmpty && !$0.text.isEmpty })
    }

    @Test func theNotFoundLinesPointAtTheStepsThatMakeTheShortcuts() {
        #expect(FocusSetupGuide.shortcutSteps == "5 and 6")
        #expect(text(.shortcutOn).contains("Conn Focus On") && text(.shortcutOff).contains("Conn Focus Off"))
        #expect(FocusSetupGuide.steps[FocusSetupGuide.number(of: .shortcutOn) - 1].title.contains("Conn Focus On"))
        #expect(FocusSetupGuide.steps[FocusSetupGuide.number(of: .shortcutOff) - 1].title.contains("Conn Focus Off"))
    }

    @Test func d3StepTwoAlsoSwitchesOffRepeatedCallsAndIntelligentBreakthrough() {
        let t = text(.silence)
        #expect(t.contains("Allow repeated calls") && t.contains("Intelligent Breakthrough & Silencing") && t.contains("Time Sensitive Notifications"))
    }

    @Test func d1TheGuideSaysTheFocusCoversThisMacOnlyAndNotThePhone() {
        let t = text(.status)
        #expect(t.contains("Leave Share across devices off") && t.contains("this Mac only") && t.contains("iPhone"))
    }

    @Test func d2AStepNamesBothPlacesToTurnOffIPhoneNotificationsOnTheMac() {
        let t = text(.iPhoneOnMac)
        #expect(t.contains("System Settings > Notifications > Allow notifications from iPhone") && t.contains("Settings > Notifications > the app > Show on Mac"))
        #expect(t.contains("Neither is part of the Focus"))
    }

    @Test func d4TheCheckStepAnnouncesTheTenSecondTest() {
        #expect(text(.check).contains("Test for 10 seconds") && FocusSetupGuide.testSeconds == 10)
    }

    @Test func noWordIsAnEmDash() {
        for s in FocusSetupGuide.steps { #expect(!(s.title + s.text).contains("\u{2014}")) }
    }

    @Test func onlyTheSecondRedCaseHasAdvice() {
        #expect(FocusLink.didNotSwitchOn(FocusLink.macOSShowsNoFocus).advice?.contains("Until Turned Off") == true)
        #expect(FocusLink.didNotSwitchOn("the shortcut said: Error").advice == nil)
        #expect(FocusLink.onConfirmed.advice == nil && FocusLink.onUnconfirmed("x").advice == nil && FocusLink.off.advice == nil)
        #expect(FocusLink.macOSShowsNoFocus == "the shortcut ran, but macOS does not show a Focus as on")
    }

    @Test func theTestReportsHaveATonePerState() {
        #expect(FocusTestState.idle.report == nil && !FocusTestState.idle.isBusy)
        #expect(FocusTestState.running.report?.tone == .busy && FocusTestState.running.isBusy)
        #expect(FocusTestState.answered(.onConfirmed).report?.tone == .good && FocusTestState.answered(.onConfirmed).isBusy)
        #expect(FocusTestState.answered(.onConfirmed).report?.detail.contains("switches it off in a few seconds") == true)
        #expect(FocusTestState.finished(.onUnconfirmed("Focus Status is not allowed"), offProblem: nil).report?.tone == .neutral)
        #expect(FocusTestState.finished(.didNotSwitchOn("the shortcut said: Error"), offProblem: nil).report?.tone == .bad)
        let off = FocusTestState.finished(.onConfirmed, offProblem: "the shortcut did not finish in time").report
        #expect(off?.tone == .bad && off?.detail.contains("shortcut 6") == true)
    }
}
