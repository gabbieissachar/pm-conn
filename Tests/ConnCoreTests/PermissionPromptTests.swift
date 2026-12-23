import Testing
import Foundation
import ConnCore

@Suite("Claude permission prompt on the pane") struct PermissionPromptTests {
    private let webFetch = """
    ● Fetching the how-to page now.

    ╭──────────────────────────────────────────────────────────────────────────────╮
    │ Fetch                                                                        │
    │                                                                              │
    │   https://example.invalid/guides/whatsapp                                    │
    │   Claude wants to fetch content from example.invalid                         │
    │                                                                              │
    │ Do you want to allow Claude to fetch this content?                           │
    │ ❯ 1. Yes                                                                     │
    │   2. Yes, and don't ask again for example.invalid                            │
    │   3. No, and tell Claude what to do differently (esc)                        │
    ╰──────────────────────────────────────────────────────────────────────────────╯
    """

    // Screens captured from a real Claude Code 2.1.346 in a Herdr lab session (ROADMAP N11, tools/herdr-prompt-lab). The address is a made-up `.invalid` one and the
    // working folder is written as "~".
    private let realWebFetch = """
    ───────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
     Fetch · from the web-fetch agent                                                   ctrl+x r to report unwanted prompt
     Claude wants to fetch content from example.invalid

    ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
     url: https://example.invalid/n11-lab
     prompt: What is the contents of the page's <title> element? Return only the title text.
    ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌

     Rule WebFetch from enterprise managed settings says to ask.

     Do you want to allow Claude to fetch this content?
     ❯ 1. Yes
       2. Yes, and don't ask again for example.invalid
       3. No, and tell Claude what to do differently

     enter to confirm · esc to cancel
    """

    // The Bash prompt of the same version has four answers (the last is No) and an answer that wraps onto two more lines.
    private let realBash = """
    ───────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
     Bash command
     Create empty file n11-lab-ok.txt in the lab working directory

    ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
     │ touch '~/lab-cwd/n11-lab
     │ -ok.txt'
    ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌

     Do you want to proceed?
     ❯ 1. Yes
       2. Yes, and always allow access to
          ~/lab-cwd from this
          project
       3. Yes, and switch to auto mode · auto mode handles these prompts for you
       4. No

     tab to amend · ctrl+x r to report unwanted prompt · esc to cancel
    """

    // The same panes after the answer: the question is gone and the input box is back.
    private let realAnswered = """
    ⏺ Bash(touch '~/lab-cwd/n11-lab-ok.txt')
      ⎿  Done

    ⏺ I ran the touch command. It completed with no output.

    ✻ Churned for 3s · done 1:01 AM

    ───────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
    ❯
    ───────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
      ⏸ manual mode on · ? for shortcuts · ← 1 agent
    """

    @Test func theRealPromptsOfClaude2_1_346AreRecognised() {
        #expect(ClaudePermissionPrompt.isShowing(in: realWebFetch))
        #expect(ClaudePermissionPrompt.isShowing(in: realBash))
        #expect(ClaudePermissionPrompt.isShowing(in: realBash.replacingOccurrences(of: "❯ 1. Yes", with: "  1. Yes").replacingOccurrences(of: "  4. No", with: "❯ 4. No")))
    }

    @Test func theBashPromptInANarrowPaneWithWrappedAnswersIsRecognised() {
        #expect(ClaudePermissionPrompt.isShowing(in: """
         Bash command
         │ touch '~/lab-cwd/n11-lab-ok.txt'

         Do you want to proceed?
         ❯ 1. Yes
           2. Yes, and always allow access to
              ~/lab-cwd from
              this project
           3. Yes, and switch to auto mode ·
              auto mode handles these prompts
              for you
           4. No

         tab to amend · esc to cancel
        """))
    }

    @Test func aWrappedLastAnswerOrQuestionInANarrowPaneIsRecognised() {
        // The last answer wraps onto a second row (indented under its text), as it does below about 50 columns.
        #expect(ClaudePermissionPrompt.isShowing(in: """
         Do you want to allow Claude to fetch this content?
         ❯ 1. Yes
           2. Yes, and don't ask again for
              example.invalid
           3. No, and tell Claude what to do
              differently

         enter to confirm · esc to cancel
        """))
        // The question itself wraps.
        #expect(ClaudePermissionPrompt.isShowing(in: """
         Do you want to allow Claude to fetch
         this content?
         ❯ 1. Yes
           2. No

         esc to cancel
        """))
    }

    @Test func aQuotedPromptWithAFifthAnswerOrADottedFooterIsNotOne() {
        // Answers must run 1, 2, 3 ... with a No last, and only a real hint row may stand under them.
        #expect(!ClaudePermissionPrompt.isShowing(in: """
        Do you want to proceed?
        1. Yes
        2. Yes
        3. Yes
        4. Something else
        5. No
        showing transcript · ctrl+o to toggle
        """))
        #expect(!ClaudePermissionPrompt.isShowing(in: "Do you want to proceed?\n1. Yes\n2. Maybe\n3. Later"))               // no No
        #expect(!ClaudePermissionPrompt.isShowing(in: "Do you want to proceed?\n1. Yes\n3. No"))                           // not numbered in order
        // More rows between the question and the footer than any real prompt has.
        let long = (1...12).map { "          row \($0)" }.joined(separator: "\n")
        #expect(!ClaudePermissionPrompt.isShowing(in: "Do you want to proceed?\n  1. Yes\n" + long + "\n  2. No\n  esc to cancel"))
    }

    @Test func theRealScreenAfterTheAnswerIsNotAPrompt() {
        #expect(!ClaudePermissionPrompt.isShowing(in: realAnswered))
        // The answered prompt's own box is redrawn away, so a stale question above the input box does not count.
        #expect(!ClaudePermissionPrompt.isShowing(in: realBash + "\n\n" + realAnswered))
    }

    @Test func theWebFetchPromptIsRecognised() {
        #expect(ClaudePermissionPrompt.isShowing(in: webFetch))
    }

    @Test func theSamePromptWithoutItsBoxOrWithAnotherAnswerChosenIsRecognised() {
        let plain = """
        Do you want to allow Claude to fetch this content?
        ❯ 1. Yes
          2. Yes, and don't ask again for example.invalid
          3. No
        """
        #expect(ClaudePermissionPrompt.isShowing(in: plain))
        #expect(ClaudePermissionPrompt.isShowing(in: plain.replacingOccurrences(of: "❯ 1. Yes", with: "  1. Yes").replacingOccurrences(of: "  3. No", with: "❯ 3. No")))
    }

    @Test func otherClaudePermissionPromptsHaveTheSameShape() {
        #expect(ClaudePermissionPrompt.isShowing(in: """
        │ Bash command
        │   git status
        │ Do you want to proceed?
        │ ❯ 1. Yes
        │   2. Yes, and don't ask again for git status commands in /tmp
        │   3. No, and tell Claude what to do differently (esc)
        """))
        #expect(ClaudePermissionPrompt.isShowing(in: """
        Edit file
        Do you want to make this edit to Sources/App.swift?
        ❯ 1. Yes
          2. Yes, allow all edits during this session (shift+tab)
          3. No, and tell Claude what to do differently (esc)
        Esc to cancel · Tab to amend
        """))
        #expect(ClaudePermissionPrompt.isShowing(in: """
        Do you want to proceed?
        ❯ 1. Yes
          2. No
        """))
    }

    @Test func anAnsweredPromptIsNotOne() {
        // The prompt box is redrawn away and the input box comes back: a stale question above it is not waiting.
        let answered = webFetch + """


        ● Fetched. The page lists three steps.

        ╭──────────────────────────────────────────────────────────────────────────────╮
        │ >                                                                            │
        ╰──────────────────────────────────────────────────────────────────────────────╯
          ? for shortcuts
        """
        #expect(!ClaudePermissionPrompt.isShowing(in: answered))
        // The input box straight under the answers (before Claude has redrawn anything else) is not a prompt either.
        #expect(!ClaudePermissionPrompt.isShowing(in: """
        Do you want to allow Claude to fetch this content?
        1. Yes
        2. No
        ╭────────────╮
        │ ❯          │
        ╰────────────╯
        """))
    }

    @Test func aPromptThatScrolledUpOrIsQuotedInTheConversationIsNotOne() {
        let filler = (1...20).map { "● working line \($0)" }.joined(separator: "\n")
        #expect(!ClaudePermissionPrompt.isShowing(in: webFetch + "\n" + filler))
        #expect(!ClaudePermissionPrompt.isShowing(in: """
        ● You asked what the prompt says. It reads:
          Do you want to allow Claude to fetch this content?
          1. Yes
          3. No
        ● That is all it says. Anything else?
        """))
    }

    @Test func otherQuestionsAreNotPermissionPrompts() {
        #expect(!ClaudePermissionPrompt.isShowing(in: "● Do you want to proceed with option 1?\n  Say yes and I will."))
        #expect(!ClaudePermissionPrompt.isShowing(in: "Do you want to allow Claude to fetch this content?"))                    // no answers yet
        #expect(!ClaudePermissionPrompt.isShowing(in: "Do you want to continue?\n1. Maybe\n2. Later"))                         // no Yes / No
        #expect(!ClaudePermissionPrompt.isShowing(in: "Would you like to continue?\n❯ 1. Yes\n  2. No"))                       // not Claude's "Do you want to" shape
        #expect(!ClaudePermissionPrompt.isShowing(in: ""))
    }

    @Test func aPaneShownAsBlockedChangesOnlyAWorkingOrIdleAgent() {
        let working = Agent(pane: "w1:p1", name: "a", harness: "claude", state: .working, workspaceID: "w1", tabID: "w1:t1", sessionID: nil, cwd: "")
        let idle = Agent(pane: "w1:p2", name: "b", harness: "claude", state: .idle, workspaceID: "w1", tabID: "w1:t2", sessionID: nil, cwd: "")
        let done = Agent(pane: "w1:p3", name: "c", harness: "claude", state: .done, workspaceID: "w1", tabID: "w1:t3", sessionID: nil, cwd: "")
        var snap = Snapshot()
        snap.agents = [working, idle, done]
        let shown = snap.showingPermissionPrompts(on: ["w1:p1", "w1:p2", "w1:p3", "gone"])
        #expect(shown.agent("w1:p1")?.state == .blocked && shown.agent("w1:p2")?.state == .blocked)
        #expect(shown.agent("w1:p3")?.state == .done)               // Herdr's own state stands
        #expect(snap.showingPermissionPrompts(on: []) == snap)
        #expect(snap.agent("w1:p1")?.state == .working)             // the original is untouched
    }
}

@Suite("The permission watch's schedule") @BlockingTests struct WatchScheduleTests {
    nonisolated private static let prompt = "Do you want to proceed?\n\u{276F} 1. Yes\n  2. No"

    /// Counts the reads in flight, to see how many the schedule runs at once.
    private final class Gauge: @unchecked Sendable {
        private let lock = NSLock()
        private var now = 0
        private(set) var most = 0
        private(set) var asked: [String] = []
        func enter(_ id: String) { lock.lock(); now += 1; most = max(most, now); asked.append(id); lock.unlock() }
        func leave() { lock.lock(); now -= 1; lock.unlock() }
    }

    @Test func thisMacKeepsItsFiveSecondsOneReadAtATimeAndARemoteMachineHasItsOwn() {
        #expect(WatchSchedule.forMachine(remote: false) == WatchSchedule(interval: 5, parallel: 1, maxReads: 48))
        #expect(WatchSchedule.forMachine(remote: true) == WatchSchedule(interval: 10, parallel: 4, maxReads: 48))
    }

    @Test func aRemoteBeatHasFourReadsInFlightAndReadsEveryPaneOnce() {
        let ids = (1...43).map { "w1:p\($0)" }
        let gauge = Gauge()
        let started = Date()
        let found = WatchSchedule.remote.beat(ids, showing: []) { id in
            gauge.enter(id)
            Thread.sleep(forTimeInterval: 0.09)
            gauge.leave()
            return id.hasSuffix(":p7") ? Self.prompt : "nothing here"
        }
        #expect(found == ["w1:p7"])
        #expect(gauge.most == 4)
        #expect(gauge.asked.sorted() == ids.sorted())
        #expect(Date().timeIntervalSince(started) < WatchSchedule.remote.interval)
    }

    @Test func onlyAScreenThatWasReadChangesWhatAPaneShows() {
        let screens = ["w1:p2": "nothing here", "w1:p3": Self.prompt]
        for schedule in [WatchSchedule(interval: 5, parallel: 1, maxReads: 3), WatchSchedule(interval: 10, parallel: 4, maxReads: 3)] {
            // p1 cannot be read and keeps its prompt. p2 was read without one, p4 is over the cap and not tried, and "gone" is no longer a candidate.
            let found = schedule.beat(["w1:p1", "w1:p2", "w1:p3", "w1:p4"], showing: ["w1:p1", "w1:p2", "w1:p4", "gone"]) { screens[$0] }
            #expect(found == ["w1:p1", "w1:p3"])
        }
    }

    @Test func aLocalBeatReadsOneAtATimeInOrderAndStopsAtTheCap() {
        let ids = (1...60).map { "w1:p\($0)" }
        let gauge = Gauge()
        _ = WatchSchedule.local.beat(ids, showing: []) { id in
            gauge.enter(id)
            gauge.leave()
            return nil
        }
        #expect(gauge.most == 1)
        #expect(gauge.asked == Array(ids.prefix(48)))
    }
}
