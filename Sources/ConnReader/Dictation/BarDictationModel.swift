// The native bar's dictation, as pure rules (README "Dictation in the reader's message box"). This is the state machine of the web page's script
// (`Resources/dictation/page.js`) with the page's DOM replaced by a `BarTextBox` and its timers by `DictationTimers`, so the bar behaves as the page's box does and every rule
// can be tested without a view, an engine or a clock.
//
// It is driven from two sides and speaks to one:
//   - the engine's owner hands it `DictationPageEvent`s (`receive`): the state of the press, the words so far, the end of the press, a cleanup's proposal, a note;
//   - the bar hands it what the person does: the mic going down and up, Escape, Send or Enter, the EN/VI chip, an edit of the box, a click on Use it, Keep mine or Undo;
//   - it sends `DictationPageMessage`s to the `DictationHost`: start, stop (with how long the mic was down), finish, cancel, language, names, settle.
//
// It never sends the message in the box, never touches the microphone and never keeps the words anywhere but in the box. A press writes only into the box it is given.
//
// Offsets are UTF-16 units (the wire's `settle` bounds are counted that way, and so is the page's text box).
import Foundation
import Combine
#if canImport(ConnDictation)
import ConnDictation
#endif

@MainActor public final class BarDictationModel: ObservableObject {
    /// The stages of a press, as the page's script keeps them (the cleanup is a note, not a stage: the press is over by then).
    public enum Phase: Equatable, Sendable { case idle, preparing, listening, finishing }

    /// The line over the box. `hasUndo` is the "Cleaned up." line that carries one Undo.
    public struct Note: Equatable, Sendable {
        public var text: String
        public var warn: Bool
        public var hasUndo: Bool
    }

    /// One cleanup pass's suggestion, as a word diff of the dictated words. `cleaned` is the full replacement for them.
    public struct Card: Equatable, Identifiable, Sendable {
        public var pass: String
        public var title: String
        public var cleaned: String
        public var diff: [DiffSegment]
        public var id: String { pass }
    }

    /// The words a press has put in the box: the settled ones in the normal colour and the live ones dimmed, as UTF-16 ranges of the box's text. nil when no press is running.
    public struct DictatedWords: Equatable, Sendable {
        public var settled: Range<Int>
        public var live: Range<Int>
    }

    // MARK: what the bar draws

    @Published public private(set) var phase = Phase.idle
    /// A press is on in hands-free mode: it listens until a tap, a click, the menu or Escape stops it.
    @Published public private(set) var hands = false
    @Published public private(set) var language = DictationLanguage.default
    /// The chord's label (for the hint and the mic's tooltip); empty when there is no chord (the iPhone).
    @Published public private(set) var chord = ""
    @Published public private(set) var note: Note?
    /// The cleanup cards, oldest first.
    @Published public private(set) var cards: [Card] = []
    @Published public private(set) var dictated: DictatedWords?

    /// While a press runs the person's own typing into the box is refused (the page's `beforeinput` block), so the words that arrive cannot land among keystrokes.
    public var boxLocked: Bool { phase != .idle }
    public var micLabel: String { hands ? "Stop dictation" : "Dictate" }
    public var micTitle: String {
        let chordText = chord.isEmpty ? "" : " (\(chord) does the same)"
        if hands { return "Dictating hands-free. Click to stop" + (chord.isEmpty ? "" : ", or tap \(chord)") + ". Esc cancels. The words go into the box and are never sent." }
        return "Hold to dictate and let go to stop, or tap to keep listening and tap again to stop" + chordText + ". The words go into the box and are never sent."
    }
    /// The mic is lit (listening).
    public var micLit: Bool { phase == .listening }
    /// The mic is dimmed: the press is getting ready or finishing.
    public var micWaiting: Bool { phase == .preparing || phase == .finishing }
    /// The mic is a pressed toggle (any press is on).
    public var micPressed: Bool { phase != .idle }
    public var languageLabel: String { language.label }
    public var languageTitle: String { "\(language.name): click to switch the language of the next dictation" }

    // MARK: the seams

    public weak var host: (any DictationHost)?
    public weak var box: (any BarTextBox)?
    public var timers: any DictationTimers
    /// A clock that never goes back, in seconds: how long the mic was down is measured with it.
    public var clock: () -> TimeInterval

    // MARK: limits (the page's own)

    /// A press nobody ends (the engine's owner gone, a stalled engine) lets go of the box after this long.
    /// A backstop behind the Mac controller's own limit (120 s), which says why it stopped: were the two equal, this one, started first, would end the press in silence.
    public static let pressLimitSeconds = 125.0
    /// A press that is finishing, or that was asked to finish at the limit, gives up only if nothing answers within this time.
    /// A backstop behind the Mac controller's own grace time (15 s), for the same reason.
    public static let finishGraceSeconds = 20.0

    // MARK: internal state (the page's `S`)

    private struct Landed: Equatable { var text: String; var start: Int; var end: Int; var raw: String }
    private struct Undo { var value: String; var landed: Landed; var selection: Range<Int> }

    private var before = "", after = "", lead = "", tail = ""
    private var start = 0
    private var edited = false
    private var cleaned = false
    private var landed: Landed?
    private var landedPress = 0
    private var undoState: Undo?
    private var undoNote = false
    private var handsHint = false
    private var cleaningNote = false
    private var held = false
    private var downAt: TimeInterval = 0
    private var writing = false
    private var watchdog: (any DictationTimer)?
    private var noteTimer: (any DictationTimer)?

    public init(host: (any DictationHost)? = nil, box: (any BarTextBox)? = nil, timers: (any DictationTimers)? = nil, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.host = host
        self.box = box
        self.timers = timers ?? SystemDictationTimers()
        self.clock = clock
    }

    // MARK: text helpers (UTF-16)

    private static func length(_ s: String) -> Int { s.utf16.count }

    /// An offset inside a surrogate pair moves back to the pair's start: half a pair would be written back as U+FFFD.
    private static func aligned(_ offset: Int, in s: String) -> Int {
        String.Index(utf16Offset: offset, in: s).samePosition(in: s.unicodeScalars) == nil ? offset - 1 : offset
    }

    private static func slice(_ s: String, _ r: Range<Int>) -> String {
        let n = length(s)
        let lo = aligned(min(max(0, r.lowerBound), n), in: s)
        let hi = max(lo, aligned(min(max(0, r.upperBound), n), in: s))
        return (s as NSString).substring(with: NSRange(location: lo, length: hi - lo))
    }

    private static func isWhitespaceEnd(_ s: String) -> Bool { s.last?.isWhitespace == true }
    private static func isWhitespaceStart(_ s: String) -> Bool { s.first?.isWhitespace == true }

    /// A write to the box that is the model's own: the box's delegate must not count it as the person's edit.
    private func write(_ text: String, caret: Range<Int>) {
        guard let box = box else { return }
        writing = true
        box.text = text
        // A box that kept less than it was given has no place past its end for the caret.
        let kept = Self.length(box.text)
        box.selection = min(caret.lowerBound, kept)..<min(caret.upperBound, kept)
        writing = false
    }

    private func caret(at offset: Int) -> Range<Int> { offset..<offset }

    // MARK: events from the engine's owner

    /// What the engine's owner says: the page protocol's events, one by one.
    public func receive(_ event: DictationPageEvent) {
        switch event {
        case let .config(language, chord, _):
            self.language = language
            self.chord = chord
        // The last value asks for an "Open System Settings" button (the microphone is off for Conn). This bar shows the note and has no such button yet.
        case let .state(state, note, warn, handsFree, _):
            receiveState(state, note: note, warn: warn, handsFree: handsFree)
        case let .text(settled, live):
            guard phase != .idle else { return }
            render(settled, live)
        case let .done(text, press):
            guard phase != .idle else { return }
            land(text, press: press)
        case let .proposal(pass, title, cleaned, diff, press):
            propose(Card(pass: pass, title: title, cleaned: cleaned, diff: diff), press: press)
        case let .note(text, warn):
            setNote(text, warn: warn, seconds: warn ? 6 : 4)
        }
    }

    private func receiveState(_ state: DictationPageState, note text: String?, warn: Bool, handsFree: Bool) {
        switch state {
        case .preparing:
            if phase == .idle, !begin() { host?.send(.cancel); return }
            phase = .preparing
            setHands(handsFree)
        case .listening:
            if phase != .idle { phase = .listening; setHands(handsFree) }
        case .finishing:
            if phase != .idle { phase = .finishing; setHands(false); watch(for: Self.finishGraceSeconds) { $0.abandon() } }
        case .cleaning:
            setNote(text ?? "Cleaning up\u{2026}", warn: false, seconds: 0)
            cleaningNote = true
        case .idle:
            // The end of everything: a press that never landed its words (cancelled, failed) gives the box back as it was.
            if phase != .idle { finishPress(cancelled: true) }
            if let text = text, !text.isEmpty { setNote(text, warn: warn, seconds: warn ? 8 : 4) }
            else if cleaningNote { setNote(nil, warn: false, seconds: 0) }  // the cleanup is over; unlike the page's script, which keeps the line
        }
    }

    // MARK: a press

    private func begin() -> Bool {
        guard phase == .idle, let box = box else { return false }
        // Marked text belongs to the input method (Vietnamese Telex): a press that wrote over it would lose it.
        guard box.isEditable, !box.isComposing else { setNote(Self.busy, warn: true, seconds: 4); return false }
        // The last press's line goes first: what settling its edit says ("Learned …") comes back at once on the Mac, and must stay.
        setNote(nil, warn: false, seconds: 0)
        settle()
        closeCards()
        undoState = nil; cleaned = false; landed = nil
        anchor(box)
        #if os(macOS)
        // A click on the mic leaves the keyboard where it was, and Escape reaches the press only through the box. Not on the iPhone: it has no Escape, and this would raise its keyboard.
        box.focus()
        #endif
        phase = .preparing
        watch(for: Self.pressLimitSeconds) { $0.giveUp() }
        dictated = DictatedWords(settled: start..<start, live: start..<start)
        return true
    }

    /// Where the words go: the selection of the box when it has the keyboard, else the end of what it holds.
    private func anchor(_ box: any BarTextBox) {
        let v = box.text, n = Self.length(v)
        let focused = box.hasKeyboardFocus
        let sel = box.selection
        let s = focused ? min(max(0, sel.lowerBound), n) : n
        let e = focused ? min(max(s, sel.upperBound), n) : n
        before = Self.slice(v, 0..<s)
        after = Self.slice(v, e..<n)
        lead = ""; tail = ""
        start = Self.length(before)
    }

    private func render(_ settled: String, _ live: String) {
        guard box != nil else { return }
        let text = settled + live
        lead = !before.isEmpty && !text.isEmpty && !Self.isWhitespaceEnd(before) && !Self.isWhitespaceStart(text) ? " " : ""
        tail = !after.isEmpty && !text.isEmpty && !Self.isWhitespaceStart(after) && !Self.isWhitespaceEnd(text) ? " " : ""
        start = Self.length(before) + Self.length(lead)
        let end = start + Self.length(text)
        write(before + lead + text + tail + after, caret: caret(at: end + Self.length(tail)))
        let settledEnd = start + Self.length(settled)
        // A box that keeps less than it is given (a length cap) has no characters past its end to dim.
        let kept = Self.length(box?.text ?? "")
        dictated = phase == .idle ? nil : DictatedWords(settled: min(start, kept)..<min(settledEnd, kept), live: min(settledEnd, kept)..<min(end, kept))
    }

    /// The one timer of a press: each stage's limit replaces the one before it.
    private func watch(for seconds: Double, _ action: @escaping @MainActor (BarDictationModel) -> Void) {
        watchdog?.cancel()
        watchdog = timers.after(seconds) { [weak self] in
            guard let self = self else { return }
            action(self)
        }
    }

    /// A press that never ends lets go of the box after the limit. Hands-free keeps its words: it asks to finish and only gives up if nothing answers.
    private func giveUp() {
        guard hands else { abandon(); return }
        watch(for: Self.finishGraceSeconds) { $0.abandon() }
        host?.send(.finish)
    }

    private func abandon() {
        guard phase != .idle else { return }
        host?.send(.cancel)
        finishPress(cancelled: true)
    }

    /// The press is over. A cancelled one gives the box back as it was; one that landed leaves the box to `land`.
    private func finishPress(cancelled: Bool) {
        watchdog?.cancel(); watchdog = nil
        dictated = nil
        if cancelled, box != nil {
            write(before + after, caret: caret(at: Self.length(before)))
        }
        phase = .idle
        setHands(false)
    }

    private func land(_ text: String, press: Int) {
        finishPress(cancelled: false)
        guard let box = box else { return }
        guard !text.isEmpty else {
            write(before + after, caret: caret(at: Self.length(before)))
            setNote("Nothing heard.", warn: false, seconds: 3)
            return
        }
        render(text, "")
        let kept = Self.length(box.text)
        landed = Landed(text: box.text, start: min(start, kept), end: min(start + Self.length(text), kept), raw: text)
        landedPress = press
        edited = false
    }

    // MARK: notes and hands-free

    private func setNote(_ text: String?, warn: Bool, seconds: Double) {
        undoNote = false
        handsHint = false
        cleaningNote = false
        noteTimer?.cancel(); noteTimer = nil
        guard let text = text, !text.isEmpty else { note = nil; return }
        note = Note(text: text, warn: warn, hasUndo: false)
        // A timed note that ends while hands-free is on gives the hint back: the hint says how to stop, so it stays for as long as the mic is open.
        if seconds > 0 {
            noteTimer = timers.after(seconds) { [weak self] in
                guard let self = self else { return }
                self.note = nil
                if self.hands { self.showHint() }
            }
        }
    }

    private func showHint() {
        setNote("Listening, hands-free. Click the mic" + (chord.isEmpty ? "" : " or tap \(chord)") + " to stop. Esc cancels.", warn: false, seconds: 0)
        handsHint = true
    }

    private func setHands(_ on: Bool) {
        guard hands != on else { return }
        hands = on
        if on { showHint() } else if handsHint { setNote(nil, warn: false, seconds: 0) }
    }

    // MARK: the cleanup card and its undo

    private func closeCards() { if !cards.isEmpty { cards = [] } }

    private func stillThere() -> Bool {
        guard let box = box, let landed = landed else { return false }
        // Compared by UTF-16 units, as the page compares strings: canonical equivalence would call a precomposed and a decomposed spelling the same text with another length.
        // A box that stores less than was written (a length cap) leaves the landing's end past its text: that is not the words it landed either.
        return box.text.utf16.elementsEqual(landed.text.utf16) && landed.end <= Self.length(box.text)
    }

    private func propose(_ card: Card, press: Int) {
        // An answer for an older press (the next one has landed since) would sit over the new words.
        guard press == landedPress, stillThere() else { return }
        cards.removeAll { $0.pass == card.pass }
        cards.append(card)
    }

    private static let busy = "The message box is busy right now."

    /// The Use it button of the card for `pass`: the dictated words are replaced by the cleaned ones, everything else in the box stays, and one Undo is offered.
    public func useProposal(pass: String) {
        guard let card = cards.first(where: { $0.pass == pass }) else { return }
        // A box that takes no words (another bar's press, a message in its Undo window) keeps the card for later and says why.
        guard box?.isEditable != false else { setNote(Self.busy, warn: true, seconds: 4); return }
        guard let box = box, stillThere(), let l = landed else { closeCards(); return }
        undoState = Undo(value: box.text, landed: l, selection: box.selection)
        let n = Self.length(box.text)
        let value = Self.slice(box.text, 0..<l.start) + card.cleaned + Self.slice(box.text, l.end..<n)
        let end = l.start + Self.length(card.cleaned)
        write(value, caret: caret(at: end))
        let stored = box.text
        landed = Landed(text: stored, start: min(l.start, Self.length(stored)), end: min(end, Self.length(stored)), raw: l.raw)
        cleaned = true
        closeCards()
        box.focus()
        setNote(nil, warn: false, seconds: 0)
        note = Note(text: "Cleaned up.", warn: false, hasUndo: true)
        undoNote = true
    }

    /// The Keep mine button: every card goes, the words stay as they were said.
    public func keepMine() { closeCards() }

    /// Undo gives the dictated words back only while the box is as the cleanup left it; after any other change it is off, so it never writes over what was typed or sent since.
    public func undo() {
        guard let box = box, box.isEditable, let u = undoState else { return }
        guard stillThere() else {
            clearUndo()
            setNote("The box changed, so Undo is off.", warn: false, seconds: 4)
            return
        }
        write(u.value, caret: u.selection)
        landed = u.landed
        undoState = nil; cleaned = false
        setNote("Back to what you said.", warn: false, seconds: 3)
        box.focus()
    }

    private func clearUndo() {
        undoState = nil
        if undoNote { setNote(nil, warn: false, seconds: 0) }
    }

    // MARK: what the person edited, for the replacement table

    /// An edit of dictated text settles (Send, Enter, leaving the box, the next press): the engine's owner learns from the difference. Only a changed box says anything.
    public func settle() {
        clearUndo()
        guard let box = box, let l = landed else { return }
        landed = nil
        let final = box.text
        guard !final.utf16.elementsEqual(l.text.utf16), l.start <= l.end else { return }
        guard Self.length(l.text) <= DictationPageMessage.maxText, Self.length(final) <= DictationPageMessage.maxText else { return }
        host?.send(.settle(landed: l.text, final: final, start: l.start, end: l.end, cleaned: cleaned, edited: edited))
    }

    /// The box changed. `byUser` is true only for real keyboard or pointer input (the text view's delegate says so); a program's own write is not an edit and never teaches the
    /// table. Any change makes a waiting suggestion stale and turns Undo off.
    public func boxChanged(byUser: Bool) {
        guard !writing else { return }
        clearUndo()
        if byUser { edited = true }
        closeCards()
    }

    /// The keyboard left the box and the window is still the active one.
    public func boxLostFocus(windowIsActive: Bool = true) {
        if windowIsActive { settle() }
    }

    // MARK: what the person does in the bar

    /// The mic went down. While hands-free is on, the same click is what stops it. A press on the mic while another stage runs is ignored.
    public func micDown() {
        guard phase == .idle || hands else { return }
        held = true
        downAt = clock()
        host?.send(.start)
    }

    /// The mic went up. How long it was down tells a tap from a hold; an `interrupted` pointer (taken away) has no honest length, which the engine's owner takes as a hold.
    /// `heldFor` is the length by the pointer events' own times, where the view has them: a main thread that was busy between the two would turn a tap into a hold, or a hold into a tap.
    public func micUp(interrupted: Bool = false, heldFor: TimeInterval? = nil) {
        guard held else { return }
        held = false
        host?.send(.stop(heldFor: interrupted ? nil : max(0, heldFor ?? clock() - downAt)))
    }

    /// The EN/VI chip. Only between presses.
    public func toggleLanguage() {
        guard phase == .idle else { return }
        language = language.other
        host?.send(.language(language))
    }

    /// Escape. Taken (true) only while a press is getting ready or listening: it ends the press and throws its words away.
    /// While an input method has marked text the Escape is its own, as Enter is.
    @discardableResult public func escape() -> Bool {
        guard box?.isComposing != true, phase == .preparing || phase == .listening else { return false }
        host?.send(.cancel)
        finishPress(cancelled: true)
        return true
    }

    /// Enter or Send (or Add) in the bar. While a press is on the send must not happen (true: swallow it), so half-recognised words never go out: hands-free stops and keeps its words,
    /// a press that is finishing is let finish. Otherwise the edit of the dictated words settles and the send goes ahead (false).
    /// `isComposing` is true while an input method has marked text in the box (Vietnamese Telex, for one): the Enter then belongs to the input method, as the page's `isComposing` test
    /// says, so nothing happens and the send is not swallowed.
    public func sendRequested(isComposing: Bool = false) -> Bool {
        if isComposing { return false }
        if phase != .idle {
            if hands { host?.send(.finish) }
            return true
        }
        settle()
        return false
    }

    /// The registered session names the bar read from the reader (names only; the wire's cap applies).
    public func updateNames(_ names: [String]) {
        host?.send(.names(Array(names.prefix(DictationPageMessage.maxNames))))
    }

    /// The bar moved to another conversation (or went away): a press it started has no box to land in. It is cancelled without writing into the box, which now holds
    /// something else, and nothing about the old words is kept.
    public func reset() {
        let wasRunning = phase != .idle
        watchdog?.cancel(); watchdog = nil
        phase = .idle
        hands = false
        held = false
        dictated = nil
        closeCards()
        undoState = nil; cleaned = false; landed = nil; edited = false
        setNote(nil, warn: false, seconds: 0)
        // Last, and after the state is clear: a host answers a cancel at once with an idle state, which must find nothing to give back (the box holds another conversation's text now).
        if wasRunning { host?.send(.cancel) }
    }
}
