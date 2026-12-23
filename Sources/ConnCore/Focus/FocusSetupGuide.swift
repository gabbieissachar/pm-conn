// The one-time setup guide's words, the sentence under the red warning, and the 10-second switch test's report. Plain values, so tests can read
// what the person is told and that the step numbers the guide quotes are the real ones.
import Foundation

public enum FocusSetupGuide {
    public enum StepID: String, CaseIterable, Sendable {
        case makeFocus, silence, status, iPhoneOnMac, shortcutOn, shortcutOff, check
    }

    public struct Step: Equatable, Sendable {
        public let id: StepID
        public let title: String
        public let text: String
    }

    /// How long the guide's test keeps Conn Focus on.
    public static let testSeconds: TimeInterval = 10

    public static let steps: [Step] = [
        Step(id: .makeFocus, title: "Make the Focus",
             text: "Open System Settings > Focus > Add Focus > Custom. Name it exactly \"Conn Focus\"."),
        Step(id: .silence, title: "Silence everyone",
             text: "In Conn Focus, allow no people, no apps and no calls. Switch off Allow repeated calls, Time Sensitive Notifications and Intelligent Breakthrough & Silencing: each lets a banner through a Focus that allows nobody. Conn's Dock badge, bell count and Herdr's toasts are not banners and need no exception."),
        Step(id: .status, title: "Let Conn read the Focus (optional)",
             text: "System Settings > Focus > Focus Status: allow Conn, so it can confirm the Focus turned on and warn you if it did not (macOS asks once; button below). Leave Share across devices off. Conn Focus covers this Mac only: your iPhone does not follow it and keeps its own alerts."),
        Step(id: .iPhoneOnMac, title: "iPhone notifications on this Mac (optional)",
             text: "iPhone Mirroring can show your iPhone's notifications on this Mac (with an iPhone badge), and Apple does not say a Focus silences them. Turn them off in System Settings > Notifications > Allow notifications from iPhone, or on the iPhone in Settings > Notifications > the app > Show on Mac. Neither is part of the Focus, so they stay off after the session."),
        Step(id: .shortcutOn, title: "Shortcut: Conn Focus On",
             text: "In Shortcuts, make a shortcut named exactly \"Conn Focus On\" with one action: Set Focus, Focus: Conn Focus, turn on, Until Turned Off."),
        Step(id: .shortcutOff, title: "Shortcut: Conn Focus Off",
             text: "The same, named \"Conn Focus Off\", turned off."),
        Step(id: .check, title: "Check it in Conn",
             text: "Press Check Focus Setup (it only lists your shortcuts), then Test for 10 seconds: Conn turns Conn Focus on, says here what macOS shows, and turns it off. A 1-minute session is the full test."),
    ]

    /// The number the guide shows for a step (1 based).
    public static func number(of id: StepID) -> Int { (steps.firstIndex { $0.id == id } ?? 0) + 1 }

    /// "5 and 6": where the two shortcuts are made, as the "not found" lines say it.
    public static var shortcutSteps: String { "\(number(of: .shortcutOn)) and \(number(of: .shortcutOff))" }
}

extension FocusLink {
    /// The reason of the red warning when the On shortcut ran without an error and macOS still shows no Focus on (the second red case; the first is "the shortcut said: ...").
    public static let macOSShowsNoFocus = "the shortcut ran, but macOS does not show a Focus as on"

    /// What to check for that second case. The two usual causes: the Set Focus action names another Focus, or it turns the Focus on only until a time that has passed.
    public var advice: String? {
        guard case .didNotSwitchOn(let why) = self, why == Self.macOSShowsNoFocus else { return nil }
        return "Open \"Conn Focus On\" in Shortcuts: its Set Focus action must name the Focus \"Conn Focus\" and turn it on Until Turned Off, not until a time."
    }
}

/// The guide's 10-second test: Conn Focus is turned on, macOS is asked, the answer is shown, and Conn Focus is turned off again.
public enum FocusTestState: Equatable, Sendable {
    case idle
    /// "Conn Focus On" is running and macOS is being asked.
    case running
    /// The answer is in (`.onConfirmed`, `.onUnconfirmed` or `.didNotSwitchOn`); Conn Focus stays on until the 10 seconds are up.
    case answered(FocusLink)
    /// The test is over. `offProblem` is why "Conn Focus Off" did not finish, if it did not.
    case finished(FocusLink, offProblem: String?)

    public var isBusy: Bool {
        switch self { case .running, .answered: return true; case .idle, .finished: return false }
    }

    public struct Report: Equatable, Sendable {
        public enum Tone: Equatable, Sendable { case busy, good, neutral, bad }
        public let tone: Tone
        public let headline: String
        public let detail: String
    }

    /// What the guide shows for this state, or nil when no test has run.
    public var report: Report? {
        switch self {
        case .idle:
            return nil
        case .running:
            return Report(tone: .busy, headline: "Testing Conn Focus...", detail: "Conn is running \"Conn Focus On\" and asking macOS whether a Focus is on.")
        case .answered(let link):
            return Self.report(for: link, ending: "Conn switches it off in a few seconds.", offProblem: nil)
        case .finished(let link, let offProblem):
            return Self.report(for: link, ending: "It is off again.", offProblem: offProblem)
        }
    }

    private static func report(for link: FocusLink, ending: String, offProblem: String?) -> Report {
        if let problem = offProblem {
            return Report(tone: .bad, headline: "Conn Focus may still be on.",
                          detail: "\"Conn Focus Off\" did not finish (\(problem)). Turn the Focus off in Control Center, then check shortcut \(FocusSetupGuide.number(of: .shortcutOff)).")
        }
        switch link {
        case .onConfirmed:
            return Report(tone: .good, headline: "Conn Focus switched on.", detail: "macOS shows a Focus as on. \(ending)")
        case .onUnconfirmed(let why):
            return Report(tone: .neutral, headline: "The shortcut ran, but Conn cannot confirm the Focus.", detail: "\(why). \(ending)")
        case .didNotSwitchOn(let why):
            let advice = link.advice.map { " \($0)" } ?? ""
            return Report(tone: .bad, headline: "Conn Focus did not switch on.", detail: "Other apps' banners are not silenced (\(why)).\(advice)")
        case .off, .switchingOn, .couldNotSwitchOff:
            return Report(tone: .neutral, headline: "No answer.", detail: ending)
        }
    }
}
