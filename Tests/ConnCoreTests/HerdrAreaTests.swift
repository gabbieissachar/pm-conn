import Testing
import Foundation
import ConnCore

/// The toolbar's one button for the Herdr client view and Watch: what it shows, what a click does, which view it takes the window back to.
@Suite("Herdr area button") struct HerdrAreaTests {
    private func area(_ mode: CenterMode, watch: Bool = false, last: HerdrAreaView = .client) -> HerdrAreaSwitch {
        HerdrAreaSwitch(mode: mode, watchOn: watch, remembered: last)
    }

    // MARK: in the Herdr client view

    @Test func inTheHerdrClientViewTheButtonShowsTheClientAndAClickSwitchesToWatch() {
        let a = area(.herdr)
        #expect(a.showing == .client && a.isShowing && a.view == .client)
        #expect(a.symbol == "rectangle.inset.filled.and.person.filled")
        #expect(a.target == .watch && a.press == .showWatch)
        #expect(a.shows(.herdr) && !a.shows(.editor) && !a.shows(.agent))
        #expect(a.tooltip == "Herdr client view. Click to switch to Watch, several sessions side by side (⇧⌘W)")
        #expect(a.accessibilityLabel == a.tooltip)
    }

    // MARK: in Watch

    @Test func inWatchTheSameButtonShowsWatchAndAClickSwitchesBackToTheClient() {
        let a = area(.herdr, watch: true, last: .watch)
        #expect(a.showing == .watch && a.isShowing && a.view == .watch)
        #expect(a.symbol == "rectangle.split.3x1")
        #expect(a.target == .client && a.press == .showClient)
        #expect(a.shows(.herdr))
        #expect(a.tooltip == "Watch view. Click to switch to the Herdr client view (⌥⌘1)")
    }

    @Test func watchOverTheEditorIsStillWatchAndTheEditorsButtonIsNotPressed() {
        // Watch stands over whatever centre view the window is on (Layout > Watch Several Sessions from the Editor): the bar shows Watch, not two pressed buttons.
        for under in [CenterMode.editor, .agent] {
            let a = area(under, watch: true, last: .watch)
            #expect(a.showing == .watch)
            #expect(a.shows(.herdr) && !a.shows(under), "\(under.rawValue) is under Watch, so its own button is not pressed")
            #expect(a.press == .showClient, "a click on the one button leaves Watch for the Herdr client view")
        }
    }

    // MARK: away from the area

    @Test func fromTheEditorAClickGoesBackToTheViewTheAreaWasLastIn() {
        let wasClient = area(.editor, last: .client)
        #expect(!wasClient.isShowing && wasClient.showing == nil && !wasClient.shows(.herdr) && wasClient.shows(.editor))
        #expect(wasClient.symbol == HerdrAreaView.client.symbol && wasClient.target == .client && wasClient.press == .showClient)
        #expect(wasClient.tooltip == "Editor view. Click to switch to the Herdr client view (⌥⌘1)")

        let wasWatch = area(.editor, last: .watch)
        #expect(wasWatch.symbol == HerdrAreaView.watch.symbol && wasWatch.target == .watch && wasWatch.press == .showWatch)
        #expect(wasWatch.tooltip == "Editor view. Click to switch to Watch, several sessions side by side (⇧⌘W)")
    }

    @Test func theAgentViewIsAwayFromTheAreaToo() {
        let a = area(.agent, last: .watch)
        #expect(!a.isShowing && a.shows(.agent) && !a.shows(.herdr))
        #expect(a.tooltip == "Agent view. Click to switch to Watch, several sessions side by side (⇧⌘W)")
    }

    // MARK: what is remembered

    @Test func theAreaRemembersTheLastOfTheTwoViewsItWasIn() {
        // Client -> Watch -> Editor -> (the button) -> Watch -> client -> Editor -> (the button) -> client.
        var last = HerdrAreaView.client
        last = HerdrAreaSwitch.remembered(previous: last, mode: .herdr, watchOn: true)
        #expect(last == .watch)
        // The window goes to the Editor: Watch is turned off by choosing a view, and the area is left as it was.
        last = HerdrAreaSwitch.remembered(previous: last, mode: .editor, watchOn: false)
        #expect(last == .watch, "the Editor is not one of the two views, so the button still means Watch")
        last = HerdrAreaSwitch.remembered(previous: last, mode: .herdr, watchOn: false)
        #expect(last == .client)
        last = HerdrAreaSwitch.remembered(previous: last, mode: .editor, watchOn: false)
        #expect(last == .client)
        last = HerdrAreaSwitch.remembered(previous: last, mode: .agent, watchOn: false)
        #expect(last == .client)
        // Watch turned on over the Editor (the menu, Shift+Cmd+W) counts as being in Watch.
        last = HerdrAreaSwitch.remembered(previous: last, mode: .editor, watchOn: true)
        #expect(last == .watch)
    }

    // MARK: a whole walk, the way the app does it

    /// What the app does with a press: showing the client sets the centre view (which leaves Watch), showing Watch only turns it on.
    private struct Window {
        var mode: CenterMode = .herdr
        var watchOn = false
        var last: HerdrAreaView = .client
        var button: HerdrAreaSwitch { HerdrAreaSwitch(mode: mode, watchOn: watchOn, remembered: last) }
        mutating func press() {
            switch button.press {
            case .showClient: choose(.herdr)
            case .showWatch: watchOn = true; note()
            }
        }
        mutating func choose(_ m: CenterMode) { mode = m; watchOn = false; note() }
        mutating func note() { last = HerdrAreaSwitch.remembered(previous: last, mode: mode, watchOn: watchOn) }
    }

    @Test func oneButtonTogglesBetweenTheTwoViewsAndBack() {
        var w = Window()
        #expect(w.button.view == .client)
        w.press(); #expect(w.watchOn && w.mode == .herdr && w.button.view == .watch)
        w.press(); #expect(!w.watchOn && w.mode == .herdr && w.button.view == .client)
        w.press(); #expect(w.watchOn)
        w.press(); #expect(!w.watchOn)
    }

    @Test func theEditorAndBackBringsTheSameViewBack() {
        var w = Window()
        w.press()                                   // Watch
        w.choose(.editor)                           // the Editor's button
        #expect(!w.button.isShowing && w.button.shows(.editor) && !w.watchOn)
        w.press()                                   // the one button: back to Watch
        #expect(w.watchOn && w.button.view == .watch)
        w.press()                                   // client
        w.choose(.editor)
        w.press()                                   // back to the client
        #expect(!w.watchOn && w.mode == .herdr && w.button.view == .client)
    }

    @Test func watchTurnedOnOverTheEditorIsLeftForTheClientByTheButton() {
        var w = Window()
        w.choose(.editor)
        w.watchOn = true; w.note()                  // Layout > Watch Several Sessions from the Editor
        #expect(w.mode == .editor && w.button.view == .watch && !w.button.shows(.editor))
        w.press()                                   // the one button: the Herdr client view
        #expect(w.mode == .herdr && !w.watchOn && w.button.view == .client)
    }

    // MARK: the views' keys

    @Test func theKeysAreTheOnesTheLayoutMenuGives() {
        #expect(CenterMode.herdr.shortcut == "⌥⌘1")
        #expect(CenterMode.agent.shortcut == "⌥⌘2")
        #expect(CenterMode.editor.shortcut == "⌥⌘3")
        #expect(HerdrAreaView.client.shortcut == "⌥⌘1")
        #expect(HerdrAreaView.watch.shortcut == "⇧⌘W")
        #expect(HerdrAreaView.client.other == .watch && HerdrAreaView.watch.other == .client)
        #expect(HerdrAreaView.allCases.map(\.title) == ["Herdr client view", "Watch view"])
    }
}
