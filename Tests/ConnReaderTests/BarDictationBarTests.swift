import Testing
import Foundation
import SwiftUI
import ConnDictation
@testable import ConnReader

/// What the bar gives dictation (slice D3) and how the dictation extension uses it: against a stand-in text view and a fake host, with nothing that opens a microphone.
@MainActor private final class FakeHost: DictationHost {
    var sent: [DictationPageMessage] = []
    func send(_ message: DictationPageMessage) { sent.append(message) }
}

/// A text view that keeps what it is given and what it was asked to dim.
@MainActor private final class DimmingTextView: BarTextView {
    var string = ""
    var selection = NSRange(location: 0, length: 0)
    var hasFocus = true
    var isComposing = false
    var live: Range<Int>?
    func insert(_ text: String) {}
    func caretRect() -> CGRect? { nil }
    func markLive(_ range: Range<Int>?) { live = range }
}

/// A bar with a view and a fake host: as the Mac app plugs one.
@MainActor private struct Rig {
    let bar: MessageBarModel
    let clock: ManualClock
    let view = DimmingTextView()
    let host = FakeHost()
    let sender: FixtureSender
    var ext: DictationBarExtension { bar.dictation! }
    var model: BarDictationModel { ext.model }

    /// `hold` makes this bar share another's sends, box and lock, as a Watch column's bar does.
    init(_ text: String = "", sharing other: Rig? = nil, entry: LiveIndex.Entry = BarFixtures.entry(), answering: FixtureSender? = nil) {
        let clock = other?.clock ?? ManualClock()
        let sender = answering ?? other?.sender ?? FixtureSender()
        self.clock = clock
        self.sender = sender
        bar = MessageBarModel(clock: clock, drafts: other?.bar.drafts ?? DraftStore(storage: MemoryDraftStorage(), now: { clock.time }), sender: sender, gate: OpenSendGate(),
                              hold: other?.bar.hold)
        bar.textView = view
        bar.dictation!.model.host = host
        bar.setConversation(entry)
        if !text.isEmpty { bar.text = text; view.string = text; view.selection = NSRange(location: text.utf16.count, length: 0) }
        host.sent = []
    }

    func prepare(hands: Bool = false) { model.receive(.state(.preparing, note: nil, warn: false, handsFree: hands)) }
    func listen(hands: Bool = false) { model.receive(.state(.listening, note: nil, warn: false, handsFree: hands)) }
    func say(_ settled: String, _ live: String = "") { model.receive(.text(settled: settled, live: live)) }
    func done(_ text: String) { model.receive(.done(text: text, press: 1)) }
    var sentCount: Int { get async { await sender.calls.count } }
}

@MainActor @Suite("Message bar: dictation") struct BarDictationBarTests {
    typealias F = BarFixtures

    @Test func eachBarHasItsOwnDictationAndDrawsNothingUntilAHostIsPlugged() {
        let (bar, _) = F.bar()
        let (second, _) = F.bar()
        let ext = bar.dictation!
        #expect(ext.bar === bar && second.dictation !== ext)
        #expect(ext.view(in: .afterBox, for: bar) == nil && ext.view(in: .actions, for: bar) == nil && ext.view(in: .aboveBox, for: bar) == nil)
        let host = FakeHost()  // the model holds its host weakly
        ext.model.host = host
        #expect(ext.view(in: .afterBox, for: bar) != nil && ext.view(in: .actions, for: bar) != nil && ext.view(in: .aboveBox, for: bar) != nil)
        #expect(ext.view(in: .leading, for: bar) == nil && ext.view(in: .floating, for: bar) == nil)
        withExtendedLifetime(host) {}
    }

    @Test func aPersonsEditIsToldFromAProgramsWrite() {
        let rig = Rig()
        rig.prepare(); rig.listen(); rig.say("hello"); rig.done("hello")
        rig.host.sent = []
        rig.bar.text = "hello, a program wrote this"
        rig.bar.press()
        let byProgram = rig.host.sent.compactMap { if case .settle(_, _, _, _, _, let edited) = $0 { return edited } else { return nil } }
        #expect(byProgram == [false], "a program's write is settled as not edited")
        let rig2 = Rig()
        rig2.prepare(); rig2.listen(); rig2.say("hello"); rig2.done("hello")
        rig2.host.sent = []
        rig2.bar.userEdit("hello there")
        #expect(!rig2.bar.inUserInput)
        rig2.bar.press()
        let byPerson = rig2.host.sent.compactMap { if case .settle(_, _, _, _, _, let edited) = $0 { return edited } else { return nil } }
        #expect(byPerson == [true])
    }

    @Test func aCaretMoveDoesNotDropAWaitingSuggestion() {
        let rig = Rig()
        rig.prepare(); rig.listen(); rig.say("main"); rig.done("main")
        rig.model.receive(.proposal(pass: "apple", title: "Apple", cleaned: "./main.sh", diff: TextDiff.segments(from: "main", to: "./main.sh"), press: 1))
        #expect(rig.model.cards.count == 1)
        rig.bar.selectionChanged()
        #expect(rig.model.cards.count == 1, "only the words make a suggestion stale")
        rig.bar.userEdit("main ")
        #expect(rig.model.cards.isEmpty)
    }

    @Test func theBoxAdapterWritesTheBarAndTheViewTogetherAndKeepsTheCaretInRange() {
        let rig = Rig()
        let box = MessageBarBox(rig.bar)
        box.text = "hello world"
        box.selection = 5..<5
        #expect(rig.bar.text == "hello world" && rig.view.string == "hello world" && rig.view.selection == NSRange(location: 5, length: 0))
        box.selection = 3..<99
        #expect(box.selection == 3..<11, "a selection past the end is cut to the text")
        #expect(box.hasKeyboardFocus && box.isEditable)
        let before = rig.bar.focusToken
        box.focus()
        #expect(rig.bar.focusToken == before + 1)
    }

    @Test func aPressWritesLiveWordsDimmedAndTheModelsOwnWriteIsNotAnEdit() {
        let rig = Rig("Note:")
        rig.prepare()
        rig.say("check the", " build")
        #expect(rig.bar.text == "Note: check the build" && rig.view.string == rig.bar.text)
        #expect(rig.view.live == 15..<21, "the live words alone are dimmed")
        rig.done("check the build")
        #expect(rig.view.live == nil)
        rig.host.sent = []
        rig.bar.press()
        #expect(!rig.host.sent.contains { if case .settle = $0 { return true } else { return false } }, "nothing was edited, so nothing to learn from")
    }

    #if os(macOS)
    /// The app's own text view, in a box shorter than its text: the newest words are in sight while they come in and when they land, at the end of the text and in its middle.
    @Test(arguments: [false, true]) func theNewestWordsStayInSightInAFullBox(textFollows: Bool) throws {
        let lines = (1...30).map { "line \($0)" }.joined(separator: "\n")
        let rig = Rig(lines)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 80))
        let view = BarNSTextView(frame: scroll.bounds)
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.string = lines
        scroll.documentView = view
        rig.bar.textView = view
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = scroll
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: textFollows ? (lines as NSString).range(of: "line 16").location : (lines as NSString).length, length: 0))
        view.scroll(.zero)
        /// Where the last dictated character is drawn, against what the box shows.
        func inSight(_ word: String) throws -> Bool {
            let r = (view.string as NSString).range(of: word)
            try #require(r.location != NSNotFound)
            let drawn = window.convertFromScreen(view.firstRect(forCharacterRange: NSRange(location: r.location + r.length - 1, length: 1), actualRange: nil))
            return drawn.height > 0 && scroll.convert(scroll.bounds, to: nil).insetBy(dx: 0, dy: -1).contains(drawn)
        }
        rig.prepare(); rig.listen()
        rig.say("some settled words", " and livewords")
        #expect(try inSight("livewords"), "while the person speaks")
        view.scroll(.zero)
        rig.done("some settled words and landedwords")
        #expect(try inSight("landedwords"), "when the words land")
    }
    #endif

    @Test func aPressDoesNotBeginOverAnInputMethodsMarkedText() {
        let rig = Rig("xin chao")
        rig.view.isComposing = true
        rig.prepare()
        #expect(rig.model.phase == .idle && rig.bar.text == "xin chao" && rig.host.sent == [.cancel])
        #expect(!rig.bar.dictating)
    }

    @Test func enterWhileHandsFreeStopsDictationKeepsTheWordsAndSendsNothing() async {
        let rig = Rig()
        rig.prepare(hands: true); rig.listen(hands: true); rig.say("some words")
        #expect(rig.bar.handle(.enter), "Enter is taken")
        #expect(rig.host.sent.contains(.finish))
        #expect(!rig.bar.isHeld && rig.bar.text == "some words")
        #expect(await rig.sentCount == 0)
    }

    @Test func nothingIsSentWhileTheWordsAreStillBeingFinished() async throws {
        let rig = Rig()
        rig.prepare(); rig.listen(); rig.say("half")
        rig.model.receive(.state(.finishing, note: nil, warn: false))
        rig.bar.press()
        #expect(!rig.bar.isHeld && rig.bar.text == "half")
        #expect(await rig.sentCount == 0)
        rig.done("half a sentence")
        rig.bar.press()
        #expect(rig.bar.isHeld)
        rig.clock.advance(60)
        try await F.settle(rig.bar)
        #expect(await rig.sentCount == 1)
    }

    @Test func escapeEndsAPressAndGivesTheBoxBackAndOtherwiseIsTheBarsOwn() {
        let rig = Rig("keep")
        #expect(!rig.bar.handle(.escape), "no press and nothing to take back: left to the text view")
        rig.prepare(); rig.say("gone")
        #expect(rig.bar.handle(.escape))
        #expect(rig.host.sent.contains(.cancel) && rig.bar.text == "keep" && !rig.bar.dictating)
    }

    // MARK: one box, several bars

    @Test func aPressLocksEveryBarOnTheConversation() async {
        let rig = Rig("hi")
        let other = Rig(sharing: rig)
        #expect(!other.bar.dictating && other.bar.canSend && other.bar.text == "hi", "the other bar shows the same box")
        rig.prepare(); rig.listen(); rig.say("there")
        #expect(rig.bar.dictating && other.bar.dictating && other.bar.dictatingElsewhere && !rig.bar.dictatingElsewhere)
        #expect(other.bar.text == "hi there", "the words show in the other bar too")
        #expect(!other.bar.canSend && other.bar.disabledReason == "Dictation is busy with another message box.")
        other.bar.press()
        #expect(!other.bar.isHeld && !rig.bar.isHeld)
        #expect(await rig.sentCount == 0)
        #expect(!other.bar.point(DraftTarget(title: "Reply to Atlas", pointer: "Re your reply: ")) && other.bar.target == nil)
        #expect(!rig.bar.point(DraftTarget(title: "Reply to Atlas", pointer: "Re your reply: ")), "nor in the bar that is dictating")
        #expect(!MessageBarBox(other.bar).isEditable, "and a press cannot begin there")
        rig.done("there")
        #expect(!rig.bar.dictating && !other.bar.dictating && other.bar.canSend && other.bar.disabledReason == nil)
    }

    @Test func aBarOnAnotherConversationIsNotLocked() {
        let rig = Rig()
        let other = Rig(sharing: rig, entry: F.entry(F.other))
        rig.prepare()
        #expect(rig.bar.dictating && !other.bar.dictating)
    }

    @Test func theLockEndsWhenThePressDoesWhateverEndsIt() {
        for end in ["escape", "failed", "switch"] {
            let rig = Rig("keep")
            let other = Rig(sharing: rig)
            rig.prepare(); rig.say("words")
            #expect(other.bar.dictating, "\(end)")
            switch end {
            case "escape": rig.model.escape()
            case "failed": rig.model.receive(.state(.idle, note: "No.", warn: true))
            default: rig.bar.setConversation(F.entry(F.other))
            }
            #expect(!other.bar.dictating && rig.model.phase == .idle, "\(end)")
        }
    }

    @Test func aConversationSwitchEndsAPressWithoutTouchingTheNewConversationsBox() {
        let rig = Rig()
        rig.prepare(); rig.say("words")
        rig.host.sent = []
        rig.bar.setConversation(F.entry(F.other))
        #expect(rig.host.sent.contains(.cancel) && rig.model.phase == .idle && rig.bar.text.isEmpty)
        rig.bar.setConversation(F.entry())
        #expect(rig.bar.text == "words", "what was said stays in the conversation it was said in")
    }

    @Test func aClearKeepsThePressGoingAndTheLockOn() {
        let rig = Rig()
        let other = Rig(sharing: rig)
        rig.prepare(); rig.say("one")
        rig.host.sent = []
        let newID = "cccccccc-0000-4000-8000-000000000003"
        rig.bar.setConversation(F.entry(newID, ids: [newID, F.conv]))
        #expect(rig.model.phase != .idle && !rig.host.sent.contains(.cancel) && rig.bar.text == "one")
        #expect(rig.bar.dictating && other.bar.dictating, "the other bar has not read the new id yet and is still locked")
        rig.say("one two")
        rig.done("one two")
        #expect(rig.bar.text == "one two")
    }

    @Test func addToTheBatchWaitsForThePressAndStopsHandsFree() {
        let rig = Rig("first")
        let batch = rig.bar.extensions.compactMap { $0 as? BatchExtension }.first!
        rig.prepare(hands: true); rig.listen(hands: true); rig.say("and more")
        rig.host.sent = []
        #expect(!batch.add() && batch.items.isEmpty)
        #expect(rig.host.sent == [.finish], "Add stops hands-free as Send does, and adds nothing")
        rig.done("and more")
        #expect(batch.add() && batch.items.map(\.typed) == ["first and more"])
    }

    @Test func wordsThatDidNotGoAreNotPutInABoxDictationIsWritingInto() async throws {
        let rig = Rig("lost words", answering: FixtureSender(answer: { _ in .notSent("Not sent: no connection.") }))
        rig.bar.press()
        rig.clock.advance(rig.bar.holdSeconds)
        rig.prepare(); rig.say("new words")
        try await F.settle(rig.bar)
        rig.done("new words")
        let batch = rig.bar.extensions.compactMap { $0 as? BatchExtension }.first!
        #expect(rig.bar.text == "new words", "the box keeps what is being said")
        #expect(batch.items.map(\.typed) == ["lost words"], "and what did not go waits in the batch")
    }

    // MARK: on and off the screen

    @Test func aRebuiltColumnKeepsItsBarHeardWhicheverOfTheOldAndNewMicComesFirst() {
        let rig = Rig()
        var heard: [Bool] = []
        rig.ext.onShown = { heard.append($0) }
        let first = UUID(), second = UUID(), third = UUID()
        rig.ext.shown(true, mic: first)
        rig.ext.shown(true, mic: second)
        rig.ext.shown(false, mic: first)
        #expect(heard == [true], "the new mic came before the old one went")
        rig.ext.shown(false, mic: second)
        rig.ext.shown(true, mic: third)
        #expect(heard == [true, false, true], "the old one went first")
    }

    @Test func aPressCountsAsUsingItsColumn() {
        let rig = Rig()
        var used = 0
        rig.bar.onUse = { used += 1 }
        rig.prepare(); rig.listen(); rig.say("hello"); rig.done("hello")
        #expect(used == 1, "a Watch column that was just dictated into is not the one to give away")
    }

    @Test func aColumnThatClosesEndsItsPress() {
        let rig = Rig()
        rig.prepare(); rig.listen()
        rig.bar.withdraw()
        #expect(rig.host.sent.last == .cancel && rig.model.phase == .idle)
    }

    @Test func aCoveredBarEndsItsPressAndKeepsTheWords() {
        let rig = Rig()
        rig.prepare(); rig.listen(); rig.say("hello")
        rig.ext.covered = true
        #expect(rig.host.sent.last == .cancel && rig.model.phase == .idle && rig.bar.text == "hello")
    }

    // MARK: names

    @Test func theRegisteredNamesReachTheHostThroughTheBarsOwnSource() async throws {
        let rig = Rig()
        let source = FixtureRegisteredSessions([MentionSession(name: "leader"), MentionSession(name: "base-worker")])
        rig.bar.registered = source
        rig.ext.shown(true, mic: UUID())
        try await waitOnMain({ rig.host.sent.contains(.names(["leader", "base-worker"])) }, sourceLocation: #_sourceLocation)
        rig.ext.refreshNames()
        #expect(await source.reads == 1, "a list is read at most once a minute")
        rig.clock.advance(DictationBarExtension.namesSeconds)
        rig.ext.refreshNames()
        try await waitOnMain({ rig.host.sent.filter { $0 == .names(["leader", "base-worker"]) }.count == 2 }, sourceLocation: #_sourceLocation)
    }
}
