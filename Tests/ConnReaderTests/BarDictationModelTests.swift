import Testing
import Foundation
import ConnDictation
@testable import ConnReader

/// The bar's dictation rules (`BarDictationModel`) against a fake box, a fake host and timers that only move when a test moves them. Each test is an event sequence the web page's
/// script handles (`Resources/dictation/page.js`); nothing here opens a microphone, an engine or a network.
@MainActor private final class FakeHost: DictationHost {
    var sent: [DictationPageMessage] = []
    func send(_ message: DictationPageMessage) { sent.append(message) }
    func take() -> [DictationPageMessage] { defer { sent = [] }; return sent }
}

/// A host that answers the way the Mac controller does: at once, in the same call. A cancel gets an idle state, a settled edit the line about what was learned.
@MainActor private final class AnsweringHost: DictationHost {
    var sent: [DictationPageMessage] = []
    var learned: String?
    weak var model: BarDictationModel?
    func send(_ message: DictationPageMessage) {
        sent.append(message)
        if message == .cancel { model?.receive(.state(.idle, note: nil, warn: false)) }
        if case .settle = message, let learned { model?.receive(.note(learned, warn: false)) }
    }
}

@MainActor private final class FakeBox: BarTextBox {
    /// A box that keeps at most this many UTF-16 units of what it is given (a length cap).
    var limit: Int?
    var text: String { didSet { if let n = limit, text.utf16.count > n { text = (text as NSString).substring(to: n) }; onWrite?() } }
    var onWrite: (() -> Void)?
    var selection: Range<Int>
    var hasKeyboardFocus = true
    var isEditable = true
    var focusCount = 0
    init(_ text: String = "", caret: Int? = nil) { self.text = text; let c = caret ?? text.utf16.count; selection = c..<c }
    func focus() { focusCount += 1; hasKeyboardFocus = true }
}

@MainActor private final class ManualTimers: DictationTimers {
    final class Handle: DictationTimer {
        var cancelled = false
        let due: Double
        let action: @MainActor () -> Void
        init(due: Double, action: @escaping @MainActor () -> Void) { self.due = due; self.action = action }
        func cancel() { cancelled = true }
    }
    var now = 0.0
    private(set) var handles: [Handle] = []
    func after(_ seconds: Double, _ action: @escaping @MainActor () -> Void) -> any DictationTimer {
        let h = Handle(due: now + seconds, action: action)
        handles.append(h)
        return h
    }
    /// Moves the clock and runs the timers that came due, in order.
    func advance(_ seconds: Double) {
        let target = now + seconds
        while let next = handles.filter({ !$0.cancelled && $0.due <= target }).min(by: { $0.due < $1.due }) {
            now = max(now, next.due)
            next.cancelled = true
            next.action()
        }
        now = target
    }
}

@MainActor private final class Rig {
    let host = FakeHost()
    let timers = ManualTimers()
    let box: FakeBox
    let model: BarDictationModel
    var clock = 1000.0
    init(_ text: String = "", caret: Int? = nil) {
        box = FakeBox(text, caret: caret)
        model = BarDictationModel(host: host, box: box, timers: timers, clock: { 0 })
        model.clock = { [unowned self] in self.clock }
    }
    func prepare(hands: Bool = false) { model.receive(.state(.preparing, note: nil, warn: false, handsFree: hands)) }
    func listen(hands: Bool = false) { model.receive(.state(.listening, note: nil, warn: false, handsFree: hands)) }
    func say(_ settled: String, _ live: String = "") { model.receive(.text(settled: settled, live: live)) }
    func done(_ text: String, press: Int = 1) { model.receive(.done(text: text, press: press)) }
    /// A whole press that lands `text`.
    func land(_ text: String, press: Int = 1) { prepare(); listen(); say(text); model.receive(.state(.finishing, note: nil, warn: false)); done(text, press: press) }
    func propose(_ pass: String, _ cleaned: String, from raw: String, press: Int = 1) {
        model.receive(.proposal(pass: pass, title: pass == "apple" ? "Apple" : "Claude Haiku", cleaned: cleaned, diff: TextDiff.segments(from: raw, to: cleaned), press: press))
    }
}

@Suite("Bar dictation: the model", .serialized) @MainActor struct BarDictationModelTests {

    // MARK: words in the box

    @Test func livingWordsAreDimmedAndSettledOnesAreNotAndTheyLandAtTheCaret() {
        let r = Rig()
        r.prepare()
        #expect(r.model.phase == .preparing && r.model.boxLocked && r.model.micWaiting && !r.model.micLit)
        r.listen()
        #expect(r.model.phase == .listening && r.model.micLit && r.model.micPressed)
        r.say("hello ", "wor")
        #expect(r.box.text == "hello wor" && r.box.selection == 9..<9)
        #expect(r.model.dictated == .init(settled: 0..<6, live: 6..<9))
        r.say("hello world", "")
        #expect(r.box.text == "hello world" && r.model.dictated == .init(settled: 0..<11, live: 11..<11))
        r.model.receive(.state(.finishing, note: nil, warn: false))
        #expect(r.model.phase == .finishing && r.model.micWaiting)
        r.done("Hello world")
        #expect(r.box.text == "Hello world" && r.box.selection == 11..<11)
        #expect(r.model.phase == .idle && r.model.dictated == nil && !r.model.boxLocked && !r.model.micPressed)
    }

    @Test func wordsGoToTheSelectionWhenTheBoxHasTheKeyboardAndToTheEndWhenItDoesNot() {
        let focused = Rig("a b c", caret: 3)
        focused.land("X")
        // "a b" + the words + " c": the selection was empty at 3, so the words go after "a b".
        #expect(focused.box.text == "a b X c")

        let away = Rig("abc", caret: 0)
        away.box.hasKeyboardFocus = false
        away.land("X")
        #expect(away.box.text == "abc X")

        // A selection is replaced.
        let selected = Rig("a-b-c")
        selected.box.selection = 1..<4
        selected.land("X")
        #expect(selected.box.text == "a X c")
    }

    @Test func aSpaceIsAddedOnlyWhereTheWordsWouldRunIntoTheirNeighbours() {
        let after = Rig("Hi, bye", caret: 3)
        after.land("there")
        #expect(after.box.text == "Hi, there bye")
        let before = Rig("Hi bye", caret: 3)
        before.land("there")
        #expect(before.box.text == "Hi there bye")
        let both = Rig("Hibye", caret: 2)
        both.land("there")
        #expect(both.box.text == "Hi there bye")
        let empty = Rig("")
        empty.land("there")
        #expect(empty.box.text == "there")
    }

    @Test func offsetsCountUTF16UnitsSoAnEmojiBeforeTheWordsShiftsThemByTwo() {
        let r = Rig("\u{1F600}")
        r.land("ok")
        #expect(r.box.text == "\u{1F600} ok" && r.box.selection == 5..<5)
        r.propose("apple", "OK", from: "ok")
        r.model.useProposal(pass: "apple")
        #expect(r.box.text == "\u{1F600} OK")
    }

    @Test func nothingHeardGivesTheBoxBackAndSaysSo() {
        let r = Rig("keep")
        r.prepare(); r.listen(); r.say("", "um")
        #expect(r.box.text == "keep um")
        r.done("")
        #expect(r.box.text == "keep" && r.box.selection == 4..<4 && r.model.phase == .idle)
        #expect(r.model.note == .init(text: "Nothing heard.", warn: false, hasUndo: false))
        r.timers.advance(3)
        #expect(r.model.note == nil)
    }

    @Test func textAndDoneThatArriveWithNoPressAreIgnored() {
        let r = Rig("x")
        r.say("late")
        r.done("late")
        #expect(r.box.text == "x" && r.model.phase == .idle)
    }

    @Test func aBoxThatCannotTakeWordsRefusesAPressAndTellsTheEnginesOwnerToCancel() {
        let r = Rig("x")
        r.box.isEditable = false
        r.prepare()
        #expect(r.model.phase == .idle)
        #expect(r.host.take() == [.cancel])
        #expect(r.model.note == .init(text: "The message box is busy right now.", warn: true, hasUndo: false))
        r.timers.advance(4)
        #expect(r.model.note == nil)
    }

    // MARK: how a press ends

    @Test func aFailedPressGivesTheBoxBackAndShowsItsNote() {
        let r = Rig("keep")
        r.prepare(); r.listen(); r.say("half")
        r.model.receive(.state(.idle, note: "Conn cannot use the microphone.", warn: true))
        #expect(r.box.text == "keep" && r.model.phase == .idle && r.model.dictated == nil)
        #expect(r.model.note?.warn == true)
        r.timers.advance(7.9)
        #expect(r.model.note != nil)
        r.timers.advance(0.1)
        #expect(r.model.note == nil)
    }

    @Test func anIdleWithAPlainNoteShowsItForFourSecondsAndOneWithoutANoteShowsNothing() {
        let r = Rig()
        r.model.receive(.state(.idle, note: "Cleaning gave nothing.", warn: false))
        #expect(r.model.note?.warn == false)
        r.timers.advance(4)
        #expect(r.model.note == nil)
        r.model.receive(.state(.idle, note: nil, warn: false))
        #expect(r.model.note == nil)
    }

    @Test func theCleaningNoteStaysUntilTheCleanupEndsOrSomethingReplacesIt() {
        let r = Rig("hi")
        r.land("hello", press: 1)
        r.model.receive(.state(.cleaning, note: "Cleaning up\u{2026}", warn: false))
        #expect(r.model.note?.text == "Cleaning up\u{2026}")
        r.timers.advance(60)
        #expect(r.model.note?.text == "Cleaning up\u{2026}")
        r.model.receive(.state(.idle, note: nil, warn: false))
        #expect(r.model.note == nil)
        // A note that took its place is not the cleanup's to clear.
        r.model.receive(.state(.cleaning, note: nil, warn: false))
        r.model.receive(.note("Learned.", warn: false))
        r.model.receive(.state(.idle, note: nil, warn: false))
        #expect(r.model.note?.text == "Learned.")
    }

    @Test func aCleanupThatStartsAfterEscapeLeavesNoNoteBehind() {
        let r = Rig("keep")
        r.prepare(); r.listen(); r.say("words")
        #expect(r.model.escape())
        r.done("words")
        r.model.receive(.state(.cleaning, note: nil, warn: false))
        r.model.receive(.state(.idle, note: nil, warn: false))
        #expect(r.model.note == nil && r.model.cards.isEmpty && r.box.text == "keep")
    }

    @Test func escapeThrowsAwayTheWordsOnlyWhilePreparingOrListening() {
        let r = Rig("keep")
        #expect(!r.model.escape())
        r.prepare()
        #expect(r.model.escape())
        #expect(r.host.take() == [.cancel] && r.model.phase == .idle && r.box.text == "keep")
        r.prepare(); r.listen(); r.say("words")
        #expect(r.box.text == "keep words")
        #expect(r.model.escape())
        #expect(r.box.text == "keep" && r.box.selection == 4..<4 && r.host.take() == [.cancel])
        r.prepare(); r.listen(); r.say("words")
        r.model.receive(.state(.finishing, note: nil, warn: false))
        #expect(!r.model.escape() && r.model.phase == .finishing && r.box.text == "keep words")
    }

    @Test func theBoxIsLockedAgainstTypingExactlyWhileAPressRuns() {
        let r = Rig()
        #expect(!r.model.boxLocked)
        r.prepare()
        #expect(r.model.boxLocked)
        r.model.receive(.state(.idle, note: nil, warn: false))
        #expect(!r.model.boxLocked)
    }

    // MARK: the mic, hold and tap

    @Test func theMicReportsHowLongItWasDownWithTheInjectedClock() {
        let r = Rig()
        r.clock = 50
        r.model.micDown()
        r.clock = 50.9
        r.model.micUp()
        let sent = r.host.take()
        #expect(sent.count == 2 && sent[0] == .start)
        if case let .stop(heldFor)? = sent.last { #expect(abs((heldFor ?? -1) - 0.9) < 0.0001) } else { Issue.record("no stop") }
        // A tap.
        r.clock = 60
        r.model.micDown(); r.clock = 60.08; r.model.micUp()
        if case let .stop(heldFor)? = r.host.take().last { #expect((heldFor ?? 9) < PushToTalk.tapSeconds) } else { Issue.record("no stop") }
    }

    @Test func anInterruptedPointerSendsNoLengthAndAnUpWithoutADownSendsNothing() {
        let r = Rig()
        r.model.micUp()
        #expect(r.host.take().isEmpty)
        r.model.micDown()
        r.model.micUp(interrupted: true)
        #expect(r.host.take() == [.start, .stop(heldFor: nil)])
        r.model.micUp()
        #expect(r.host.take().isEmpty)
    }

    @Test func theMicIsIgnoredWhileAPressRunsUnlessItIsHandsFree() {
        let r = Rig()
        r.prepare(); r.listen()
        r.model.micDown(); r.model.micUp()
        #expect(r.host.take().isEmpty)
        r.listen(hands: true)
        #expect(r.model.hands)
        r.model.micDown(); r.model.micUp()
        #expect(r.host.take().count == 2)
    }

    // MARK: hands-free

    @Test func handsFreeShowsAHintThatNamesTheChordAndLooksLikeAStopButton() {
        let r = Rig()
        r.model.receive(.config(language: .english, chord: "\u{2318}\u{21E7}Space", synthetic: false))
        #expect(r.model.micLabel == "Dictate" && r.model.micTitle.contains("\u{2318}\u{21E7}Space does the same"))
        r.prepare(hands: true)
        #expect(r.model.hands && r.model.micLabel == "Stop dictation")
        #expect(r.model.note == .init(text: "Listening, hands-free. Click the mic or tap \u{2318}\u{21E7}Space to stop. Esc cancels.", warn: false, hasUndo: false))
        #expect(r.model.micTitle.contains("Dictating hands-free. Click to stop, or tap \u{2318}\u{21E7}Space."))
    }

    @Test func theHintHasNoChordWordsWhenThereIsNoChord() {
        let r = Rig()
        r.prepare(hands: true)
        #expect(r.model.note?.text == "Listening, hands-free. Click the mic to stop. Esc cancels.")
    }

    @Test func theHintComesBackWhenATimedNoteEndsAndGoesWhenHandsFreeDoes() {
        let r = Rig()
        r.prepare(hands: true); r.listen(hands: true)
        let hint = r.model.note
        r.model.receive(.note("Learned a word.", warn: false))
        #expect(r.model.note?.text == "Learned a word.")
        r.timers.advance(4)
        #expect(r.model.note == hint)
        // Stopping (finishing) turns hands-free off and takes the hint with it.
        r.model.receive(.state(.finishing, note: nil, warn: false))
        #expect(!r.model.hands && r.model.note == nil)
    }

    @Test func aNoteThatIsNotTheHintSurvivesHandsFreeEnding() {
        let r = Rig()
        r.prepare(hands: true)
        r.model.receive(.note("Something else.", warn: false))
        r.model.receive(.state(.finishing, note: nil, warn: false))
        #expect(r.model.note?.text == "Something else.")
    }

    @Test func enterOrSendWhileHandsFreeStopsTheDictationAndIsSwallowedOtherwiseItGoesAhead() {
        let r = Rig("hi")
        #expect(!r.model.sendRequested())
        #expect(r.host.take().isEmpty)
        r.prepare(hands: true); r.listen(hands: true)
        #expect(r.model.sendRequested())
        #expect(r.host.take() == [.finish])
    }

    // MARK: the language, the names

    @Test func theLanguageChipFlipsOnlyBetweenPressesAndTellsTheEnginesOwner() {
        let r = Rig()
        r.model.receive(.config(language: .english, chord: "", synthetic: false))
        #expect(r.model.languageLabel == "EN")
        r.model.toggleLanguage()
        #expect(r.model.language == .vietnamese && r.model.languageLabel == "VI" && r.host.take() == [.language(.vietnamese)])
        r.prepare()
        r.model.toggleLanguage()
        #expect(r.model.language == .vietnamese && r.host.take().isEmpty)
    }

    @Test func registeredNamesAreCappedAtTheWiresLimit() {
        let r = Rig()
        r.model.updateNames((0..<(DictationPageMessage.maxNames + 50)).map { "name-\($0)" })
        guard case let .names(list)? = r.host.take().first else { Issue.record("no names"); return }
        #expect(list.count == DictationPageMessage.maxNames && list.first == "name-0")
    }

    // MARK: the cleanup card, Use it, Keep mine, Undo

    @Test func aProposalForTheLandedWordsShowsOneCardAndASecondPassGetsItsOwn() {
        let r = Rig()
        r.land("hello world")
        r.propose("apple", "Hello, world.", from: "hello world")
        #expect(r.model.cards.map(\.pass) == ["apple"] && r.model.cards.first?.title == "Apple")
        #expect(r.model.cards.first?.diff == TextDiff.segments(from: "hello world", to: "Hello, world."))
        r.propose("haiku", "Hello world!", from: "hello world")
        #expect(r.model.cards.map(\.pass) == ["apple", "haiku"])
        // The same pass again replaces its card and goes last.
        r.propose("apple", "Hello, world", from: "hello world")
        #expect(r.model.cards.map(\.pass) == ["haiku", "apple"] && r.model.cards[1].cleaned == "Hello, world")
    }

    @Test func useItReplacesOnlyTheDictatedWordsKeepsTheRestClosesBothCardsAndOffersOneUndo() {
        let r = Rig("Say: ")
        r.land("hello world")
        #expect(r.box.text == "Say: hello world")
        r.propose("apple", "Hello, world.", from: "hello world")
        r.propose("haiku", "Hello world!", from: "hello world")
        let focused = r.box.focusCount
        r.model.useProposal(pass: "haiku")
        #expect(r.box.text == "Say: Hello world!" && r.box.selection == 17..<17)
        #expect(r.model.cards.isEmpty && r.box.focusCount == focused + 1)
        #expect(r.model.note == .init(text: "Cleaned up.", warn: false, hasUndo: true))
    }

    @Test func useItKeepsWhatWasTypedAroundTheDictatedWords() {
        let r = Rig("Hi, bye", caret: 3)
        r.land("hello world")
        #expect(r.box.text == "Hi, hello world bye")
        r.propose("apple", "Hello, world.", from: "hello world")
        r.model.useProposal(pass: "apple")
        #expect(r.box.text == "Hi, Hello, world. bye" && r.box.selection == 17..<17)
    }

    @Test func undoGivesTheWordsAndTheSelectionBackThenSaysSo() {
        let r = Rig()
        r.land("hello world")
        r.propose("apple", "Hello, world.", from: "hello world")
        r.box.selection = 3..<5
        r.model.useProposal(pass: "apple")
        r.model.undo()
        #expect(r.box.text == "hello world" && r.box.selection == 3..<5)
        #expect(r.model.note == .init(text: "Back to what you said.", warn: false, hasUndo: false))
        r.timers.advance(3)
        #expect(r.model.note == nil)
        // One Undo only.
        r.model.undo()
        #expect(r.box.text == "hello world")
        // A second Use it is possible again, and the landing is what it was.
        r.propose("apple", "Hello, world.", from: "hello world")
        r.model.useProposal(pass: "apple")
        #expect(r.box.text == "Hello, world.")
    }

    @Test func undoIsOffAfterAnyOtherChangeToTheBox() {
        let r = Rig()
        r.land("hello world")
        r.propose("apple", "Hello, world.", from: "hello world")
        r.model.useProposal(pass: "apple")
        // The box changes without the bar saying so (a send emptied it, a draft came back).
        r.box.text = "something else"
        r.model.undo()
        #expect(r.box.text == "something else")
        #expect(r.model.note == .init(text: "The box changed, so Undo is off.", warn: false, hasUndo: false))
        r.model.undo()
        #expect(r.box.text == "something else")
    }

    @Test func aRealEditTurnsUndoOffAndDropsTheCards() {
        let r = Rig()
        r.land("hello world")
        r.propose("apple", "Hello, world.", from: "hello world")
        r.box.text = "hello worlds"
        r.model.boxChanged(byUser: true)
        #expect(r.model.cards.isEmpty)
        // After Use it, an edit takes the Undo line away.
        let u = Rig()
        u.land("hello world")
        u.propose("apple", "Hello, world.", from: "hello world")
        u.model.useProposal(pass: "apple")
        #expect(u.model.note?.hasUndo == true)
        u.box.text += "!"
        u.model.boxChanged(byUser: true)
        #expect(u.model.note == nil)
        u.model.undo()
        #expect(u.box.text == "Hello, world.!")
    }

    @Test func keepMineClosesEveryCardAndLeavesTheWords() {
        let r = Rig()
        r.land("hello world")
        r.propose("apple", "Hello, world.", from: "hello world")
        r.propose("haiku", "Hello world!", from: "hello world")
        r.model.keepMine()
        #expect(r.model.cards.isEmpty && r.box.text == "hello world" && r.model.note == nil)
    }

    @Test func aProposalForAnOlderPressOrAfterTheBoxChangedOrWithNoLandingIsDropped() {
        let r = Rig()
        // Nothing landed yet.
        r.propose("apple", "x", from: "y")
        #expect(r.model.cards.isEmpty)
        r.land("first", press: 1)
        // The next press begins and lands: the first press's answer would sit over the new words.
        r.land("second", press: 2)
        r.propose("apple", "First.", from: "first", press: 1)
        #expect(r.model.cards.isEmpty)
        r.propose("apple", "Second.", from: "second", press: 2)
        #expect(r.model.cards.count == 1)
        // The person pressed Send: the box was emptied. A late proposal is dropped.
        let s = Rig()
        s.land("hello")
        s.box.text = ""
        s.propose("apple", "Hello.", from: "hello")
        #expect(s.model.cards.isEmpty)
    }

    @Test func useItOnACardWhoseWordsAreGoneJustClosesTheCards() {
        let r = Rig()
        r.land("hello")
        r.propose("apple", "Hello.", from: "hello")
        r.box.text = "changed"
        r.model.useProposal(pass: "apple")
        #expect(r.box.text == "changed" && r.model.cards.isEmpty && r.model.note == nil)
    }

    @Test func aNewPressClosesTheCardsAndTheUndo() {
        let r = Rig()
        r.land("hello world")
        r.propose("apple", "Hello, world.", from: "hello world")
        r.model.useProposal(pass: "apple")
        r.prepare()
        #expect(r.model.cards.isEmpty && r.model.note == nil)
    }

    @Test func useItAndUndoDoNothingWhileTheBoxTakesNoWords() {
        let r = Rig()
        r.land("hello world")
        r.propose("apple", "Hello, world.", from: "hello world")
        r.box.isEditable = false  // another bar on the conversation is dictating
        r.model.useProposal(pass: "apple")
        #expect(r.box.text == "hello world" && r.model.cards.count == 1)
        #expect(r.model.note?.text == "The message box is busy right now.")
        r.box.isEditable = true
        r.model.useProposal(pass: "apple")
        r.box.isEditable = false
        r.model.undo()
        #expect(r.box.text == "Hello, world.")
        r.box.isEditable = true
        r.model.undo()
        #expect(r.box.text == "hello world")
    }

    @Test func aPressPutsTheKeyboardInTheBoxAfterChoosingWhereItsWordsGo() {
        let r = Rig("abc", caret: 1)
        r.box.hasKeyboardFocus = false
        r.prepare(); r.say("x")
        #expect(r.box.text == "abc x", "the words still go to the end of a box nobody had clicked")
        #expect(r.box.focusCount == 1 && r.box.hasKeyboardFocus, "so Escape reaches the press")
    }

    @Test func howLongTheMicWasDownIsTheViewsWhenItHasThePointersTimes() {
        let r = Rig()
        r.model.micDown(); r.clock += 0.6; r.model.micUp(heldFor: 0.08)
        #expect(r.host.take() == [.start, .stop(heldFor: 0.08)], "a busy main thread does not turn a tap into a hold")
    }

    @Test func whatSettlingTheLastEditSaysStaysUpWhenTheNextPressBegins() {
        let host = AnsweringHost()
        host.learned = "Learned one word."
        let box = FakeBox()
        let model = BarDictationModel(host: host, box: box, timers: ManualTimers(), clock: { 0 })
        host.model = model
        model.receive(.state(.preparing, note: nil, warn: false))
        model.receive(.done(text: "fm send", press: 1))
        box.text = "fm-send"
        model.boxChanged(byUser: true)
        model.receive(.state(.preparing, note: nil, warn: false))
        #expect(model.note?.text == "Learned one word.")
    }

    // MARK: learning from an edit

    @Test func anEditedLandingIsSettledOnceWithItsRangeAndTheEditedFlag() {
        let r = Rig("Say: ")
        r.land("hello world")
        r.box.text = "Say: hello there"
        r.model.boxChanged(byUser: true)
        r.model.settle()
        #expect(r.host.take() == [.settle(landed: "Say: hello world", final: "Say: hello there", start: 5, end: 16, cleaned: false, edited: true)])
        r.model.settle()
        #expect(r.host.take().isEmpty)
    }

    @Test func aProgramsChangeIsNotAnEditSoItNeverTeachesTheTable() {
        let r = Rig()
        r.land("hello world")
        r.box.text = "hello world, and more"
        r.model.boxChanged(byUser: false)
        r.model.settle()
        #expect(r.host.take() == [.settle(landed: "hello world", final: "hello world, and more", start: 0, end: 11, cleaned: false, edited: false)])
    }

    @Test func theModelsOwnWritesAreNeverCountedAsEdits() {
        let r = Rig()
        // A box whose delegate wrongly reports every write as the person's input: the model ignores the reports that come while it writes.
        r.box.onWrite = { [unowned r] in r.model.boxChanged(byUser: true) }
        r.land("hello world")
        r.propose("apple", "Hello, world.", from: "hello world")
        #expect(r.model.cards.count == 1)
        r.model.useProposal(pass: "apple")
        #expect(r.model.note?.hasUndo == true)
        r.box.onWrite = nil
        r.box.text = "Hello, world.!"
        r.model.settle()
        #expect(r.host.take() == [.settle(landed: "Hello, world.", final: "Hello, world.!", start: 0, end: 13, cleaned: true, edited: false)])
    }

    @Test func anUnchangedLandingSettlesWithoutAMessage() {
        let r = Rig()
        r.land("hello world")
        r.model.settle()
        #expect(r.host.take().isEmpty)
    }

    @Test func aCleanedLandingIsSettledAsCleanedSoTheTableDoesNotLearnFromIt() {
        let r = Rig()
        r.land("hello world")
        r.propose("apple", "Hello, world.", from: "hello world")
        r.model.useProposal(pass: "apple")
        r.box.text = "Hello, world!"
        r.model.boxChanged(byUser: true)
        r.model.settle()
        #expect(r.host.take() == [.settle(landed: "Hello, world.", final: "Hello, world!", start: 0, end: 13, cleaned: true, edited: true)])
    }

    @Test func theNextPressSettlesThePreviousLandingFirst() {
        let r = Rig()
        r.land("hello")
        r.box.text = "hello!"
        r.model.boxChanged(byUser: true)
        r.prepare()
        #expect(r.host.take() == [.settle(landed: "hello", final: "hello!", start: 0, end: 5, cleaned: false, edited: true)])
    }

    @Test func sendAndLeavingTheBoxSettleButOnlyWhileTheWindowIsActive() {
        let r = Rig()
        r.land("hello")
        r.box.text = "hello!"
        r.model.boxChanged(byUser: true)
        r.model.boxLostFocus(windowIsActive: false)
        #expect(r.host.take().isEmpty)
        r.model.boxLostFocus(windowIsActive: true)
        #expect(r.host.take().count == 1)
        r.land("again", press: 2)
        r.box.text = "again!"
        r.model.boxChanged(byUser: true)
        #expect(!r.model.sendRequested())
        #expect(r.host.take().count == 1)
    }

    // MARK: limits

    @Test func aHeldPressNobodyEndsLetsGoOfTheBoxAtTheBarsLimit() {
        #expect(BarDictationModel.pressLimitSeconds > 120, "the Mac controller stops at 120 s and says why: the bar's own limit must not come first")
        let r = Rig("keep")
        r.prepare(); r.listen(); r.say("half")
        r.timers.advance(BarDictationModel.pressLimitSeconds - 1)
        #expect(r.model.phase == .listening && r.host.take().isEmpty)
        r.timers.advance(1)
        #expect(r.model.phase == .idle && r.box.text == "keep" && r.host.take() == [.cancel])
    }

    @Test func handsFreeAtTheLimitAsksToFinishAndKeepsItsWordsThenGivesUpOnlyIfNothingAnswers() {
        let r = Rig("keep")
        r.prepare(hands: true); r.listen(hands: true); r.say("some words")
        r.timers.advance(BarDictationModel.pressLimitSeconds)
        #expect(r.host.take() == [.finish] && r.model.phase == .listening)
        // The engine's owner answers: the words land and the second timer is gone.
        r.model.receive(.state(.finishing, note: nil, warn: false))
        r.done("some words")
        r.timers.advance(60)
        #expect(r.box.text == "keep some words" && r.host.take().isEmpty)

        let stuck = Rig("keep")
        stuck.prepare(hands: true); stuck.listen(hands: true); stuck.say("some words")
        stuck.timers.advance(BarDictationModel.pressLimitSeconds)
        _ = stuck.host.take()
        stuck.timers.advance(15)
        #expect(stuck.host.take().isEmpty && stuck.model.phase == .listening, "the Mac controller allows a finish 15 s: the bar must not give up first")
        stuck.timers.advance(BarDictationModel.finishGraceSeconds - 15)
        #expect(stuck.host.take() == [.cancel] && stuck.model.phase == .idle && stuck.box.text == "keep")
    }

    @Test func aPressThatIsFinishingNearTheLimitKeepsItsWordsForTheControllersWholeGraceTime() {
        for hands in [false, true] {
            // Stopped just before the bar's limit; the recognizer answers at the end of the Mac controller's 15 s.
            let r = Rig("keep")
            r.prepare(hands: hands); r.listen(hands: hands); r.say("some words")
            r.timers.advance(BarDictationModel.pressLimitSeconds - 1)
            r.model.receive(.state(.finishing, note: nil, warn: false))
            r.timers.advance(15)
            #expect(r.host.take().isEmpty && r.model.phase == .finishing)
            r.done("some words")
            r.timers.advance(500)
            #expect(r.box.text == "keep some words" && r.model.phase == .idle && r.host.take().isEmpty)
        }
        // Asked to finish by the bar's own limit, and answered late: the finish has its whole time from the answer.
        let late = Rig("keep")
        late.prepare(hands: true); late.listen(hands: true); late.say("some words")
        late.timers.advance(BarDictationModel.pressLimitSeconds)
        #expect(late.host.take() == [.finish])
        late.timers.advance(10)
        late.model.receive(.state(.finishing, note: nil, warn: false))
        late.timers.advance(15)
        late.done("some words")
        #expect(late.box.text == "keep some words" && late.host.take().isEmpty)
    }

    @Test func aFinishThatNothingEndsLetsGoOfTheBox() {
        let r = Rig("keep")
        r.prepare(); r.listen(); r.say("half")
        r.model.receive(.state(.finishing, note: nil, warn: false))
        r.timers.advance(BarDictationModel.finishGraceSeconds)
        #expect(r.host.take() == [.cancel] && r.model.phase == .idle && r.box.text == "keep")
    }

    @Test func aPressThatEndedInTimeCancelsItsLimit() {
        let r = Rig()
        r.land("hello")
        r.timers.advance(500)
        #expect(r.host.take().isEmpty && r.box.text == "hello")
    }

    // MARK: moving away

    @Test func resetCancelsAPressWithoutWritingIntoTheBoxAndDropsEverythingAboutTheOldWords() {
        let r = Rig("abc")
        r.prepare(hands: true); r.listen(hands: true); r.say("words")
        // The bar moved to another conversation: the box now holds that conversation's draft.
        r.box.text = "other draft"
        r.model.reset()
        #expect(r.host.take() == [.cancel])
        #expect(r.box.text == "other draft" && r.model.phase == .idle && !r.model.hands && r.model.dictated == nil && r.model.note == nil)
        // A landing and its card go too, and nothing is settled for them.
        let l = Rig()
        l.land("hello")
        l.propose("apple", "Hello.", from: "hello")
        l.model.reset()
        #expect(l.model.cards.isEmpty)
        l.box.text = "hello!"
        l.model.settle()
        #expect(l.host.take().isEmpty)
    }

    @Test func resetWithAHostThatAnswersACancelAtOnceLeavesTheNewConversationsDraftAlone() {
        let box = FakeBox("old draft")
        let host = AnsweringHost()
        let model = BarDictationModel(host: host, box: box, timers: ManualTimers(), clock: { 0 })
        host.model = model
        model.receive(.state(.preparing, note: nil, warn: false, handsFree: false))
        model.receive(.state(.listening, note: nil, warn: false, handsFree: false))
        model.receive(.text(settled: "words", live: ""))
        #expect(box.text == "old draft words")
        // The bar moved to another conversation: its box now holds that conversation's draft.
        box.text = "new draft"
        model.reset()
        #expect(host.sent == [.cancel] && box.text == "new draft" && model.phase == .idle)
    }

    @Test func aBoxThatKeepsLessThanItWasGivenNeverTrapsAndTheLandingIsWhatItKept() {
        let r = Rig()
        r.box.limit = 8
        r.land("hello world")
        #expect(r.box.text == "hello wo")
        // The landing is the words the box kept, so a card for them applies to them and nothing runs past the text.
        r.propose("apple", "Hello, world.", from: "hello world")
        #expect(r.model.cards.count == 1)
        r.model.useProposal(pass: "apple")
        #expect(r.box.text == "Hello, w")
        // Settling reports a range inside what the box holds.
        r.box.text = "hello w"
        r.model.settle()
        guard case let .settle(landed, final, start, end, _, _)? = r.host.take().first else { Issue.record("no settle"); return }
        #expect(landed == "Hello, w" && final == "hello w" && start == 0 && end <= landed.utf16.count)
    }

    @Test func aCapThatRefusesEvenTheLeadingSpaceNeverMakesABackwardsRange() {
        let r = Rig("abcdefgh")
        r.box.limit = 8
        r.prepare(); r.listen(); r.say("hi")
        #expect(r.box.text == "abcdefgh" && r.box.selection == 8..<8 && r.model.dictated == .init(settled: 8..<8, live: 8..<8))
        r.done("hi")
        r.box.text = "abcdefg"
        _ = r.host.take()
        r.model.settle()
        guard case let .settle(landed, _, start, end, _, _)? = r.host.take().first else { Issue.record("no settle"); return }
        #expect(start <= end && end <= landed.utf16.count)
    }

    @Test func aSelectionInsideASurrogatePairNeverCutsIt() {
        // "a", U+1F600 (two UTF-16 units, at 1..<3), "b": the caret reported between the two halves.
        let r = Rig("a\u{1F600}b")
        r.box.selection = 2..<2
        r.prepare(); r.listen(); r.say("x")
        #expect(r.box.text == "a x \u{1F600}b")
        #expect(r.model.escape())
        #expect(r.box.text == "a\u{1F600}b" && r.box.selection == 1..<1)
    }

    @Test func escapeAndTheLimitWithAHostThatAnswersAtOnceGiveTheBoxBackOnce() {
        for byLimit in [false, true] {
            let box = FakeBox("keep")
            let host = AnsweringHost()
            let timers = ManualTimers()
            let model = BarDictationModel(host: host, box: box, timers: timers, clock: { 0 })
            host.model = model
            model.receive(.state(.preparing, note: nil, warn: false, handsFree: false))
            model.receive(.state(.listening, note: nil, warn: false, handsFree: false))
            model.receive(.text(settled: "words", live: ""))
            if byLimit { timers.advance(BarDictationModel.pressLimitSeconds) } else { #expect(model.escape()) }
            #expect(host.sent == [.cancel] && box.text == "keep" && model.phase == .idle && model.dictated == nil)
        }
    }

    @Test func aPrecomposedAndADecomposedSpellingAreNotTheSameLanding() {
        let r = Rig()
        r.land("e\u{301}")
        r.propose("apple", "\u{E9}", from: "e\u{301}")
        #expect(r.model.cards.count == 1)
        // The box now holds the precomposed form: canonically equal, different UTF-16 length. The words are not as landed.
        r.box.text = "\u{E9}"
        r.propose("haiku", "x", from: "e\u{301}")
        #expect(r.model.cards.count == 1)
        r.model.useProposal(pass: "apple")
        #expect(r.box.text == "\u{E9}" && r.model.note == nil)
    }

    @Test func enterWhileAnInputMethodIsComposingBelongsToIt() {
        let r = Rig("hi")
        r.prepare(hands: true); r.listen(hands: true)
        #expect(!r.model.sendRequested(isComposing: true))
        #expect(r.host.take().isEmpty)
        #expect(r.model.sendRequested(isComposing: false))
        #expect(r.host.take() == [.finish])
    }

    @Test func theRealTimersFireOnceAndNeverAfterACancel() async {
        let timers = SystemDictationTimers()
        var fired = 0, cancelledFired = 0
        let cancelled = timers.after(0.01) { cancelledFired += 1 }
        cancelled.cancel()
        // Waits for the second timer itself, due after the cancelled one, rather than for a length of time.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in _ = timers.after(0.05) { fired += 1; done.resume() } }
        #expect(fired == 1 && cancelledFired == 0)
    }

    @Test func configSetsTheLanguageAndTheChord() {
        let r = Rig()
        r.model.receive(.config(language: .vietnamese, chord: "\u{2318}\u{21E7}Space", synthetic: false))
        #expect(r.model.language == .vietnamese && r.model.chord == "\u{2318}\u{21E7}Space")
        #expect(r.model.languageTitle.hasPrefix("Vietnamese"))
    }

    @Test func aPreparingEventForAPressAlreadyRunningKeepsItsAnchor() {
        let r = Rig("ab", caret: 1)
        r.prepare()
        r.prepare(hands: true)
        r.say("X")
        #expect(r.box.text == "a X b" && r.model.hands)
    }
}
