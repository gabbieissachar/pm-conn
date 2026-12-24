// The message bar's state and rules (ROADMAP N108): the words in the box, the pointer chip, the Undo window, the one send in flight, what the
// bar says afterwards, and a draft per conversation. The view draws it and calls it for every change; the sender, the gate and the draft store
// are protocols, so the iPhone app and the checks plug stand-ins and no test touches a pane. Nothing is asked of the sender until the window
// ends, never while there is no sender (the writes setting is off), never when the gate refuses, never for an empty text or one over the limit,
// and never twice at once. A send is made once; a text that did not go is put back (in the box, or in the batch when the box is taken by then), a text that may have gone is shown, not put back.
// The window and the request belong to the conversation (`SendHold`, shared by the bars of a launch): a bar shows and can take back a message another
// bar of the same conversation holds (slice D2b). So does the box: the bars on a conversation show the same words, pointer and photos, and a change in
// one is in the others at once, so none has a copy to write over them or to send again (slice D2b-limits).
// With writes off (slice Q1) the box stays editable and the draft is kept; the bar says so in one line and offers Turn on (`onTurnOn`).
// A conversation of a linked machine (slice X2) takes the same box, window and results. The held message carries its machine, read once at the press,
// so nothing that happens afterwards changes where it goes. It leaves with a send id (`KeptSends`, one list for the bars of a launch), a try that
// got no answer puts the words back and offers Retry under the same id, and the far node types at most once for an id. Words that may be in the
// far pane never come back beside something written since: they are shown apart (`Result.keptApart`), and Retry there sends them alone.
import SwiftUI
import Combine

/// A passing line, shown as the bar's status.
public struct BarNotice: Equatable, Sendable {
    public var words: String
    public var isError: Bool
}

@MainActor public final class MessageBarModel: ObservableObject, SendHoldObserver {
    /// What the bar says after a message ran its course.
    public enum Result: Equatable {
        /// The message was taken back inside its window: nothing was sent.
        case undone
        /// Nothing was sent (a refusal, a problem with the text, no connection): the words say why.
        case failed(String)
        /// The request left and no answer came: the message may be in the pane. The text is shown so it can be copied.
        case uncertain(String, text: String)
        /// The reader typed it into the pane.
        case sent(SentRecord)
        /// A message for another machine that may be in its pane, or may still be on an earlier try: the words say which, and while the box holds
        /// that message Retry sends it again under the same id.
        case unconfirmed(String, sendID: String)
        /// A message for another machine that may be in its pane, or is there, and came back to a box written in since. Its text is shown apart,
        /// as an uncertain send's is, so no later message carries it. `id` is its kept send, which Dismiss lets go; `retry` whether Retry is offered.
        case keptApart(String, message: OutgoingMessage, id: String, retry: Bool)

        /// Its words are shown here and nowhere else, until Dismiss or this bar's next send.
        var holdsWords: Bool {
            switch self {
            case .uncertain, .keptApart: return true
            default: return false
            }
        }
        /// These words are what leaves with this id.
        func goesAgain(with again: String?) -> Bool {
            if case .keptApart(_, _, let id, _) = self { return id == again }
            return false
        }
    }

    /// Where the typed words and the pointer were when Send was pressed, to put them back or to clear them.
    struct Snapshot: Equatable {
        var conversation: String
        var typed: String
        var target: DraftTarget?
        var name: String
    }

    // Collaborators, plugged in by the app, the phone host or a check.
    /// The way to send; nil when the writes setting is off (the box stays editable, Send is dim and the bar says so with a Turn on button).
    @Published public var sender: ReaderSending? { didSet { if sender == nil && oldValue != nil { dropHeldMessageForOff() } } }
    /// What the bar's Turn on button does (the reader model's `setWrites(true)`). Without one there is no button.
    public var onTurnOn: (() -> Void)?
    private var senderFollow: AnyCancellable?
    public var gate: SendGate = OpenSendGate() { didSet { refresh() } }
    public let clock: SendClock
    public let drafts: DraftStore
    /// The Undo window's length (a check sets it short).
    public var holdSeconds: Double = SendHold.defaultSeconds
    /// Uploads a photo to the reader (slice D2); nil when the writes setting is off, and photos are then off too.
    public var uploader: PhotoUploading?
    /// Reads the registered sessions for the @ list (slice D2); nil when there is no reader to ask, and an @ stays an @.
    public var registered: RegisteredSessionsSource?
    public var extensions: [BarExtension] = BarExtensions.all { didSet { for e in extensions { e.attach(to: self) } } }

    // The box.
    @Published public var text = "" { didSet { if text != oldValue { if !restoring { persistDraft(); if let c = conversation { commandAsk.sync(sid: c, text: outgoing) }; putOutcomeAway() }; boxChanged() } } }
    @Published public private(set) var target: DraftTarget?
    public var result: Result? { lastHere?.what }
    /// When the result on screen was said: the status line about it leaves by itself.
    var resultAt: Double { lastHere?.at ?? 0 }
    @Published public private(set) var flight = false
    /// What an extension says about the send while it runs ("Uploading photo 1 of 2"); cleared when the send ends.
    @Published public var flightNote: String? { didSet { hold.note(flightNote, by: self) } }
    /// A passing line that is not a result (the batch took a comment, photos were added or left out), cleared after a few seconds.
    @Published public private(set) var notice: BarNotice?
    @Published public private(set) var readiness: SendReadiness = .refused("")
    /// Herdr's raw state for the agent that runs the conversation, as the gate last said it (`refresh`), for the "To X · state" line.
    @Published public private(set) var paneState: String?
    /// Counts what the view redraws for (the countdown, a question closing).
    @Published private(set) var tick = 0
    /// Counts requests to focus the box (a Reply, an Ask about this).
    @Published public private(set) var focusToken = 0
    /// Counts the person's clicks, keys, pastes and drops in the box.
    private var uses = 0
    /// How often the person has asked for or used the box.
    var claims: Int { focusToken + uses }
    public func noteUse() { uses += 1; onUse?() }
    /// The chip's long pointer is shown whole. Every new pointer folds it again (the page's `openDock`).
    @Published public var pointerOpen = false
    /// The text view the bar draws, for a slice that needs the caret or to insert text (D2's @ list, D3's dictation). Set by the view.
    public weak var textView: BarTextView?
    /// Run before the bar's own key handling, in order; a hook that returns true has taken the key (D2's @ list takes Enter and Esc while it is open).
    public var keyHooks: [(BarKey) -> Bool] = []
    /// Q11: whether a permission ask of the conversation on screen is waiting, and takes back an answer held on its card (the reader sets both).
    var permissionOpen: () -> Bool = { false }
    var permissionUndo: () -> Bool = { false }
    /// The person used the bar (a click, a key, a paste or a drop in its box, or Send): a Watch column counts it for its least-recently-used order (slice E2).
    public var onUse: (() -> Void)?
    /// The conversation on screen (its id) and its entry.
    public private(set) var conversation: String?
    public private(set) var entry: LiveIndex.Entry?

    /// Each conversation's one message on its way, and the faded copies of those sent. Bars that can show the same conversation share one.
    public let hold: SendHold
    public let commandAsk: CommandAsk
    private var holding: Snapshot? { didSet { if holding == nil { results = results.filter { $0.value.what != .failed(Self.anotherHeld) } } } }
    private static let undoneWords = "Undone: it was never sent. Your message is still in the box."
    private static let anotherHeld = "Another message is in its Undo window. Wait a moment."
    /// Why a second message of a conversation does not leave: a press here, and the answer sheet's Send.
    static let anotherOnItsWay = "Another message is on its way to this agent. Wait a moment."
    private var flying: Snapshot?
    /// What became of a conversation's last message, and when it was said.
    private struct Said { var what: Result; var at: Double }
    /// What became of each conversation's last message here, under its id.
    @Published private var results: [String: Said] = [:] { didSet { scheduleRedraw() } }
    private var lastHere: Said? { conversation.flatMap { results[$0] } }
    private var restoring = false
    /// True while the text view reports the person's own input: the words changed by a key or the pointer, not by a program (`userEdit`).
    public private(set) var inUserInput = false
    private var lateHandle: Int?
    /// The column closed: this bar's box is on no screen any more.
    private var closed = false

    /// `hold` is the other bars' when this one can show a conversation they show; nil makes one of its own.
    public init(clock: SendClock? = nil, drafts: DraftStore? = nil, sender: ReaderSending? = nil, gate: SendGate = OpenSendGate(), hold: SendHold? = nil) {
        let clock = clock ?? SystemSendClock()
        self.clock = clock
        self.drafts = drafts ?? DraftStore(storage: MemoryDraftStorage())
        self.sender = sender
        self.gate = gate
        self.hold = hold ?? SendHold(clock: clock)
        commandAsk = CommandAsk(clock: clock)
        self.hold.add(self)
        _ = self.hold.keptSends(in: self.drafts.storage)
        commandAsk.changed = { [weak self] in self?.tick += 1 }
        for e in extensions { e.attach(to: self) }
    }

    // MARK: Which conversation

    /// The reader moved to another conversation (or to none), or its entry changed: the words typed so far are kept for the one left, and the
    /// ones kept for the new one come into the box. After a `/clear` the conversation's newest id changes (on screen, while the box was on another
    /// conversation, or before a restart): each time the box comes to a conversation, what is kept under its earlier ids (the draft, a held or
    /// in-flight message, the last result) moves to its newest id, as the page's `adopt` does.
    public func setConversation(_ e: LiveIndex.Entry?) {
        let old = conversation, new = e?.id
        if let e { hold.adopt([e.id] + e.ids) }
        if old == new {
            // The pane record of another machine's conversation is what says whether it takes a Send, so a change in it draws the bar again.
            let changed = entry?.pane != e?.pane || entry?.paneLive != e?.paneLive || entry?.paneStatus != e?.paneStatus || entry?.machine != e?.machine
            entry = e; refresh()
            if changed { redraw() }
            return
        }
        // Every change was written when it happened. The words of the box being left are written once more so that they keep for seven days from now; every
        // bar on the conversation shows the same ones, so this writes over nothing.
        if let old, !closed, !text.isEmpty || target != nil { keep(Draft(text: text, sid: old, target: target), ids: idsHere) }
        if let e {
            for id in e.ids where id != e.id {
                if holding?.conversation == id { holding?.conversation = e.id }
                if flying?.conversation == id { flying?.conversation = e.id }
                if let r = results.removeValue(forKey: id) { results[e.id] = r }
                hold.moveCopies(from: id, to: e.id)
            }
        }
        entry = e
        conversation = new
        let found = new == nil ? nil : box(of: idsHere)
        load(found)
        // After a `/clear` the box may still be kept under an earlier id: it moves to the newest.
        if let new, let found { keep(found, ids: [new] + idsHere) }
        commandAsk.close()
        scheduleRedraw()
        refresh()
        for x in extensions { x.conversationChanged(to: e, in: self) }
        boxChanged()
        offerLeftOver()
    }

    /// An extension's own state changed (the batch, the photos, the @ list): the bar draws again.
    public func redraw() { tick += 1 }

    /// Tells the extensions the box changed: its words (the text's own change), its caret (the text views call `selectionChanged`) or its owner.
    public func boxChanged() { for e in extensions { e.boxChanged(in: self) } }
    public func selectionChanged() { boxChanged() }

    // MARK: Dictation (slice D3)

    /// The text view says the person changed the words (a key, a paste, an undo in the box): the same as setting `text`, marked as the person's input,
    /// so dictation learns from the person's edits and never from a program's writes.
    public func userEdit(_ new: String) {
        inUserInput = true
        text = new
        inUserInput = false
    }

    /// Puts the keyboard in the box (a dictation press does, so its words and the caret are seen).
    public func focusBox() { focusToken += 1 }

    /// The text view lost the keyboard.
    public func textBoxLostFocus(windowIsActive: Bool) { for e in extensions { e.boxLostFocus(in: self, windowIsActive: windowIsActive) } }

    /// A dictation press is writing into this conversation's box, from this bar or another on it: nobody types, sends, adds or points meanwhile.
    public var dictating: Bool { hold.dictation.locked(idsHere) }
    public var dictatingElsewhere: Bool { hold.dictation.locked(idsHere, besides: self) }
    /// This bar's own press began or ended.
    public func setDictating(_ on: Bool) { hold.setDictating(on ? idsHere : nil, by: self) }

    /// A press of Send, Enter or Add is offered to every extension before anything happens: true when one of them took it.
    func takenByExtension() -> Bool {
        var taken = false
        for e in extensions where e.takesSend(in: self) { taken = true }
        return taken
    }

    /// The linked machines the list names: what another machine's conversation can take, and its name (`ReaderModel` keeps it).
    public var machines: [MachineStatus] = [] { didSet { if machines != oldValue && farMachine != nil { redraw() } } }
    /// The linked machine the conversation on screen lives on; its messages are sent to that machine's node.
    public var farMachine: String? { entry?.machine }

    /// The agent's name, for "Message <name>".
    public var name: String { entry.map(SendNames.name(of:)) ?? "" }
    /// The agent's name, with its machine for another machine's conversation: what the "To" line, the sending line and a command's question say.
    public var toName: String { farMachine.map { "\(name) on \(FarRules.label(of: $0, in: machines))" } ?? name }

    /// The gate and its state word are this Mac's Herdr, so another machine's conversation is not asked there: its own pane record says.
    public func refresh() {
        let r: SendReadiness = entry.map { $0.machine == nil ? gate.readiness(for: $0) : .ready(SendNames.name(of: $0)) } ?? .refused("")
        if r != readiness { readiness = r }
        let state = entry.flatMap { $0.machine == nil ? gate.stateWord(for: $0) : $0.paneStatus }
        if state != paneState { paneState = state }
    }

    /// A Watch column's bar sends through the Reader column's sender: it takes the sender now and every change of it (writes turned off or on while the column is open).
    /// The link lives as long as this bar.
    public func followSender(of other: MessageBarModel) {
        uploader = other.uploader; sender = other.sender
        senderFollow = other.$sender.dropFirst().sink { [weak self] sender in self?.uploader = other.uploader; self?.sender = sender }
    }

    // MARK: Drafts

    /// The box takes what it is given and writes nothing.
    private func load(_ d: Draft?) {
        if target != d?.target { pointerOpen = false }
        restoring = true; text = d?.text ?? ""; restoring = false
        target = d?.target
    }

    /// What the conversation's box holds: as a bar on screen shows it, else as it is kept, under whichever of its ids was written last.
    private func box(of ids: [String]) -> Draft? {
        let family = hold.family(of: ids)
        return hold.box(in: family, besides: self) ?? family.compactMap { drafts.draft($0) }.max { $0.at < $1.at }
    }

    /// Keeps the box at the conversation's home and under no other of its ids: what an earlier write left there is behind it.
    private func keep(_ box: Draft, ids: [String]) {
        guard let home = hold.home(of: ids) else { return }
        drafts.put(home, Draft(text: box.text, sid: home, target: box.target))
        for id in hold.family(of: ids) where id != home { drafts.drop(id) }
    }

    /// The conversation's box changed here: it is kept, and every other bar on the conversation shows it.
    private func share(_ box: Draft, ids: [String]) {
        keep(box, ids: ids)
        hold.boxChanged(to: box, in: hold.family(of: ids), by: self)
    }

    private func persistDraft() {
        guard let conv = conversation else { return }
        share(Draft(text: text, sid: conv, target: target), ids: [conv] + idsHere)
    }

    /// This bar has the conversation on screen.
    private func onScreen(_ conv: String) -> Bool { !closed && idsHere.contains(conv) }

    public func box(in ids: [String]) -> Draft? {
        guard let c = conversation, !closed, !Set(idsHere).isDisjoint(with: ids) else { return nil }
        return Draft(text: text, sid: c, target: target)
    }

    public func boxDidChange(to box: Draft, in ids: [String]) {
        guard !closed, !Set(idsHere).isDisjoint(with: ids) else { return }
        if text != box.text || target != box.target {
            load(box)
            putOutcomeAway()  // the box changed: what was said about it goes, as when it is typed here
            if let c = conversation { commandAsk.sync(sid: c, text: outgoing) }
        }
        boxChanged()
    }

    /// The list above the box changed here: the other bars on the conversation read theirs again.
    func listChanged() { persistDraft() }

    // MARK: Reading the state

    /// Every session id the conversation on screen is known by.
    var idsHere: [String] { entry.map { [$0.id] + $0.ids } ?? [] }
    /// Where the conversation on screen keeps its batch and its photos, whichever of its ids this bar has read.
    var home: String? { conversation == nil ? nil : hold.home(of: idsHere) }
    /// The same for the conversation a message of this bar left from.
    func home(for conversation: String) -> String { hold.home(of: [conversation] + sendIds) ?? conversation }
    /// The message on its way in the conversation on screen, whichever bar Send was pressed in.
    var here: ConversationSend? { hold.send(in: idsHere) }

    /// The Undo window is open for the conversation on screen: the box is locked.
    public var heldHere: Bool { here.map { !$0.flying } ?? false }
    /// The conversation on screen has a message on its way, its window over.
    public var sendingHere: Bool { here?.flying == true }
    /// A window is open for this bar's own message or for the conversation on screen.
    public var isHeld: Bool { holding != nil || heldHere }
    /// The whole seconds left in the window of the conversation on screen.
    public var holdLeft: Int { hold.secondsLeft(in: idsHere) }
    /// Every id of the conversation this bar's own message is going to. Another bar may have seen a `/clear` first and moved what the bars share under
    /// the newer one.
    var sendIds: [String] { hold.send(by: self).map { Array($0.ids) } ?? [] }
    public var typed: String { SendRules.normalised(text) }
    /// What the box alone would send: the pointer and the words, or a command alone; nothing when there are no words (a pointer is not a message).
    private var boxMessage: String { typed.isEmpty ? "" : SendRules.outgoing(pointer: target?.pointer ?? "", typed: text) }
    /// What Send would type and carry: the box's message after every extension had its say (a batch joined, photos counted).
    public var composed: OutgoingMessage {
        var message = OutgoingMessage(text: boxMessage, machine: farMachine)
        for e in extensions { message = e.transform(message, in: self) }
        return message
    }
    /// What Send would type.
    public var outgoing: String { composed.text }
    public var outgoingLength: Int { outgoing.utf16.count }
    public var overLimit: Bool { outgoingLength > SendRules.maxLength }

    /// Why Send is off for now, in the page's words, or nil. The box itself is locked only while the window is open here.
    public var disabledReason: String? {
        guard let entry else { return "Pick an agent to message." }
        if sender == nil { return WritesWords.barOff }
        if let farMachine {
            if let why = FarRules.sendReason(farMachine, in: machines) ?? FarRules.paneReason(entry, machine: farMachine, in: machines, askOpen: permissionOpen()) { return why }
        } else if case .refused(let why) = readiness {
            // A blocked agent gets the bar's own words: at a prompt that can be answered on the card above, they point there instead of at Herdr.
            if why == SendNames.refusal(state: "blocked", name: name) { return SendNames.askBlockedReason(name, open: permissionOpen()) }
            return why
        }
        if !heldHere, let why = extensions.lazy.compactMap({ $0.blockReason(in: self) }).first { return why }
        if !heldHere, let n = holding?.name { return "Send is back when \(n)'s Undo window ends." }
        return nil
    }

    /// Why Send is off, as the status line may say it: none while the message is in its window here, where Send is Undo.
    public var visibleReason: String? { heldHere ? nil : disabledReason }

    /// Whether the box takes typing: not while there is nothing to send to, and not while its message is in the window. It takes typing with writes off too (slice Q1):
    /// the draft is kept per conversation, so nothing typed is lost, and Send comes back when writes are on.
    public var boxEnabled: Bool { entry != nil && !heldHere }

    /// Sending is switched off in the reader (no sender), as opposed to a refusal for this conversation.
    public var writesOff: Bool { sender == nil }
    /// The Turn on button is drawn: writes are off and something can turn them on.
    public var canTurnOn: Bool { writesOff && onTurnOn != nil && entry != nil }
    public func turnOn() { onTurnOn?() }

    /// Turn on was pressed and the launch does not allow writes (`WritesWords.cannotTurnOn`): the bar says so, as it says a refusal.
    public func noteWritesRefused() {
        if let c = conversation { fail(WritesWords.cannotTurnOn, conversation: c) } else { notify(WritesWords.cannotTurnOn, isError: true) }
    }

    /// Writes went off while this bar's message was in its Undo window: the window ends at once, nothing leaves, the words stay in the box, and every bar
    /// on the conversation says why (not a countdown to the same).
    private func dropHeldMessageForOff() {
        guard let s = hold.send(by: self) else { return }
        hold.undo(in: Array(s.ids), saying: .failed(WritesWords.heldAndOff))
    }

    /// The page's line above the box when nothing else is said: `To <name> · working`. nil while a reason, a result, a held message or a command's question takes its place.
    public var toLine: String? {
        guard entry != nil, here == nil, disabledReason == nil else { return nil }
        return BarLine.to(name: toName, state: StateWords.line(paneState))
    }

    /// The page's words for the two moments the dock line differs from `statusLine()`: in the Undo window ("Sending in 5 s · Undo takes it back") and while the request is on its
    /// way ("To <name> · working · sending…"). `statusLine()` keeps the words of the faded copy of a sent message (slice Q7, ROADMAP N174).
    public func dockSay() -> String? {
        guard let s = here else { return nil }
        return s.flying ? BarLine.to(name: s.name, state: StateWords.line(paneState), sending: true) : heldWords
    }

    /// The line of the Undo window.
    var heldWords: String { BarLine.held(left: holdLeft, otherPhotos: warnsOtherPhotos) }
    /// The Undo line carries a warning, so it may take more than one line.
    var warnsOtherPhotos: Bool { heldHere && (here?.meta.otherPhotos ?? false) }

    public var canSend: Bool {
        guard disabledReason == nil, !flight, holding == nil, here == nil else { return false }
        return !typed.isEmpty || extensions.contains { $0.carriesContent(in: self) }
    }

    /// The question a command asks, when it is open for the words in the box.
    public var commandQuestion: String {
        guard let c = conversation, !commandAsk.open(sid: c, text: outgoing).isEmpty else { return "" }
        return CommandAsk.words(name: toName, text: outgoing)
    }
    public var commandOpen: String { conversation.map { commandAsk.open(sid: $0, text: outgoing) } ?? "" }

    /// The window's count for the conversation on screen, as the faded copy of the held message says it (`pendingCopies`); the status line has its
    /// own words (`dockStatus`).
    public func statusLine(now: Double? = nil) -> SendStatusLine? {
        guard heldHere, let s = here else { return nil }
        return SendStatus.describe(SentRecord(at: s.meta.at, label: s.name), hold: holdLeft, now: now ?? clock.now(), time: { BarPointer.time($0) })
    }

    /// The words of a result that is not a sent message, for the conversation on screen.
    public var resultText: String? {
        switch result {
        case .undone?: return Self.undoneWords
        case .failed(let w)?, .unconfirmed(let w, _)?: return w
        case .uncertain(let w, _)?: return w + " Your message is below: copy it before you try again."
        case .keptApart(let w, _, _, _)?: return w + " Your message is below until your next Send."
        default: return nil
        }
    }

    /// The words shown apart from the box: they may be in the pane.
    public var uncertainText: String? {
        switch result {
        case .uncertain(_, let t)?: return t
        case .keptApart(_, let message, _, _)?: return PendingCopy.words(of: message)
        default: return nil
        }
    }

    /// What Copy takes from them.
    public var uncertainCopy: String? {
        if case .keptApart(_, let message, _, _)? = result { return message.text }
        return uncertainText
    }

    // MARK: Retry

    private var keptSends: KeptSends { hold.keptSends(in: drafts.storage) }

    /// The message Retry would send again: the result on screen is an unconfirmed send and the conversation still has the session id it left for.
    /// Words back in the box must still be exactly what it composes: anything else hides Retry, and a Send of the same words still carries the id.
    /// Words kept apart go as they were, while the ids of their saved photos are known.
    var retryOffer: KeptSends.Entry? {
        let id: String, apart: Bool
        switch result {
        case .unconfirmed(_, let i)?: (id, apart) = (i, false)
        case .keptApart(_, _, let i, true)?: (id, apart) = (i, true)
        default: return nil
        }
        guard sender is FarReaderSending, let entry, let machine = farMachine, here == nil, holding == nil, !flight, !dictating,
              let kept = keptSends.entry(id), kept.finished != true, kept.session == entry.id, kept.machine == machine else { return nil }
        if apart { return keptSends.images(id) == nil ? nil : kept }
        let message = composed
        return message.text == kept.text && message.photoNames == kept.photos ? kept : nil
    }
    public var canRetry: Bool { retryOffer != nil }

    /// Retry: the same message with the same send id, sent at once (no second Undo window: it was already sent once, by the person).
    public func retry() {
        onUse?()
        refresh()
        if takenByExtension() { return }
        guard let kept = retryOffer, let c = conversation else { return }
        if case .keptApart? = result { sendKept(kept, conversation: c) }
        else if holdMessage(composed, retry: kept.sendID, conversation: c, seconds: holdSeconds) { hold.release(in: idsHere) }
    }

    /// Retry of words kept apart: the kept message goes again as it was. The box holds something else by now, so nothing of it is read or cleared.
    private func sendKept(_ kept: KeptSends.Entry, conversation c: String) {
        guard let entry, let images = keptSends.images(kept.sendID) else { return }
        var message = OutgoingMessage(text: kept.text, images: images, machine: kept.machine)
        message.photoNames = kept.photos
        var held = HeldMessage(sid: entry.id, message: message, at: clock.now(), retry: kept.sendID)
        held.apart = true
        if begin(held, Snapshot(conversation: c, typed: "", target: nil, name: toName), seconds: holdSeconds) { hold.release(in: idsHere) }
    }

    /// A message an earlier launch left for this conversation. Words no box ever had back (the app closed before the answer did, or before the
    /// message left) come back now, as a failed send's do; Retry is offered while the box holds a message that may have been sent.
    private func offerLeftOver() {
        guard let entry, let machine = entry.machine, let c = conversation, results[c] == nil, here == nil,
              let kept = keptSends.leftOver(sessions: [entry.id] + entry.ids, machine: machine) else { return }
        let photos = !kept.photos.isEmpty
        let message = OutgoingMessage(text: kept.text, photoCount: kept.photos.count, machine: machine)
        // Words that may be in the pane are shown apart, as in the launch that sent them: those of a finished id, and those no box has had back
        // while this one holds something else. They stay kept until Dismiss.
        if kept.finished == true || (kept.unreturned == true && kept.unanswered && composed.text != kept.text && holdsMore(than: message, in: c)) {
            keptSends.offered(kept.sendID)
            let words = photos ? FarSendRules.leftOverPhotos : kept.finished == true ? FarSendRules.lookFirst : FarSendRules.leftOver
            say(.keptApart(words, message: message, id: kept.sendID, retry: !photos && kept.finished != true), for: c)
            return
        }
        if kept.unreturned == true {
            if composed.text != kept.text { putBack(Snapshot(conversation: c, typed: kept.text, target: nil, name: toName)) }
            keptSends.returned(kept.sendID)
        } else if composed.text != kept.text {
            return
        }
        if !kept.unanswered { say(.failed(photos ? FarSendRules.neverLeftPhotos : FarSendRules.neverLeft), for: c); return }
        if kept.text.isEmpty { keptSends.offered(kept.sendID) }
        say(photos ? .failed(FarSendRules.leftOverPhotos) : .unconfirmed(FarSendRules.leftOver, sendID: kept.sendID), for: c)
    }

    // MARK: Actions

    /// Typing, a new pointer, a passing line or a removed photo puts the page's one line away: a passing notice, and what became of the last message
    /// here, but not one whose words are only shown there (an uncertain send).
    func putOutcomeAway() {
        notice = nil
        guard let c = conversation else { return }
        switch result {
        case .undone?, .failed?, .sent?, .unconfirmed?: results[c] = nil
        default: break
        }
    }

    /// A key in the box, before the text view's own handling: true when the bar took it (Enter sends, Escape takes back or closes).
    public func handle(_ key: BarKey) -> Bool {
        // While the message is in its window, Enter (with Cmd or Ctrl too) sends it now, ahead of what an extension does with the key (the page's).
        if heldHere && (key == .enter || key == .addEnter) { sendNow(); return true }
        for hook in keyHooks where hook(key) { return true }
        switch key {
        case .enter: press(); return true
        case .shiftEnter, .up, .down, .tab, .controlN, .controlP: return false
        case .addEnter: return false
        case .escape:
            guard heldHere || !commandOpen.isEmpty || target != nil else { return permissionUndo() }
            // The page's box lets an Esc that only drops the pointer travel on, so the same press takes a held permission answer back (Q11).
            if !heldHere && commandOpen.isEmpty { _ = permissionUndo() }
            escape(); return true
        }
    }

    /// Send, or Enter: asks first for a command that ends the session, holds the message for the window, then sends it once.
    public func press() {
        onUse?()
        refresh()
        if takenByExtension() { return }
        guard entry != nil, canSend, let c = conversation else { return }
        let message = composed
        if let p = SendRules.problem(message.text, hasImages: message.hasImages) { fail(p.plain, conversation: c); return }
        if SendRules.isCommand(message.text) && message.hasImages { fail(SendRefusal.words(code: "command_with_photos", message: ""), conversation: c); return }
        if commandAsk.press(sid: c, text: message.text) == .ask { tick += 1; return }
        _ = holdMessage(message, retry: nil, conversation: c, seconds: holdSeconds)
    }

    /// Holds what the box composes for its window, or says why it cannot be held. `retry` is the send id it carries again.
    private func holdMessage(_ message: OutgoingMessage, retry: String?, conversation c: String, seconds: Double) -> Bool {
        guard let entry else { return false }
        var held = HeldMessage(sid: entry.id, message: message, at: clock.now(), retry: retry)
        if let machine = message.machine, retry == nil, keptSends.find(session: entry.id, machine: machine, text: message.text, photos: message.photoNames) == nil {
            held.otherPhotos = keptSends.otherPhotos(session: entry.id, machine: machine, text: message.text, photos: message.photoNames)
        }
        return begin(held, Snapshot(conversation: c, typed: text, target: target, name: toName), seconds: seconds)
    }

    private func begin(_ held: HeldMessage, _ snap: Snapshot, seconds: Double) -> Bool {
        if case .keptApart? = results[snap.conversation]?.what {} else { results[snap.conversation] = nil }
        guard hold.begin(held, ids: hold.family(of: idsHere), owner: self, name: snap.name, typed: snap.typed, target: snap.target, seconds: seconds,
                         job: { [weak self] in self?.start(snap, held) }) else {
            fail(Self.anotherOnItsWay, conversation: snap.conversation); return false
        }
        holding = snap
        if !held.apart { for e in extensions { e.messageHeld(held.message, conversation: snap.conversation, in: self) } }
        return true
    }

    /// Takes a message back inside its window: it was never sent. The one on screen, whichever bar it was typed in; else this bar's own.
    public func undo() { if let ids = windowIDs { hold.undo(in: ids) } }

    /// "Send now": that window ends at once.
    public func sendNow() { if let ids = windowIDs { hold.release(in: ids) } }

    /// This bar is going (its column closes): its own message still in its window is taken back. Another bar's, only shown here, stays.
    public func withdraw() {
        closed = true
        // Its press too, now: the mic's own leaving can come after the bar is gone.
        dictation?.model.reset()
        if let s = hold.send(by: self) { hold.undo(in: Array(s.ids)) }
    }

    private var windowIDs: [String]? { heldHere ? idsHere : hold.send(by: self).map { Array($0.ids) } }

    /// Keep: closes the question a command asked, and sends nothing.
    public func keepCommand() { if commandAsk.close() { tick += 1 } }

    public func dismissResult() {
        guard let c = conversation else { return }
        // Dismissed words are let go: a later launch does not offer them again.
        if case .keptApart(_, _, let id, _)? = result { keptSends.returned(id) }
        results[c] = nil
    }

    /// Escape: takes back a held message, else closes a question, else drops the pointer.
    public func escape() {
        if heldHere { undo() } else if commandAsk.close() { tick += 1 } else if target != nil { dropPointer() }
    }

    public func dropPointer() { target = nil; persistDraft() }

    /// "remove" on the chip's passage: the pointer names the reply, the step or the file alone. Not while the message is in its window.
    public func dropPassage() {
        guard !heldHere, var t = target, !t.passage.isEmpty else { return }
        t.passage = ""
        if let bare = t.bare { t.pointer = bare }
        target = t
        persistDraft()
        boxChanged()
    }

    /// A batched comment back in the box to be changed (the batch's Edit), with its pointer.
    public func fillBox(_ words: String, target t: DraftTarget?) {
        target = t
        text = words
        persistDraft()
        boxChanged()
        focusToken += 1
    }

    /// The words and the pointer leave the box without being sent (Add moves them into the batch). Not while a message is held.
    public func emptyBox() {
        load(nil)
        persistDraft()
        boxChanged()
    }

    /// Asks the extensions to take pictures from the pasteboard (the text view calls this when the box has no words to paste).
    public func paste(images: [PickedFile]) -> Bool { !images.isEmpty && extensions.contains { $0.paste(images: images, in: self) } }

    /// Items dropped on the bar.
    public func drop(_ providers: [NSItemProvider]) -> Bool { extensions.contains { $0.drop(providers, in: self) } }

    /// Says something passing on the bar's line: `isError` words are shown in red and stay longer.
    public func notify(_ words: String, isError: Bool = false) {
        guard !words.isEmpty else { return }
        // A notice covers Retry's line for a moment; only a change of the box puts that line away.
        if case .unconfirmed? = result {} else { putOutcomeAway() }
        noticeCounter += 1
        let mine = noticeCounter
        notice = BarNotice(words: words, isError: isError)
        _ = clock.after(isError ? 10 : 4) { [weak self] in if self?.noticeCounter == mine { self?.notice = nil } }
    }
    private var noticeCounter = 0

    /// A Reply or an "Ask about this" puts a pointer on the bar and keeps what is typed. False while a message is in its window, and for
    /// another machine's conversation, whose turns have no Reply yet (slice X2, part C).
    @discardableResult public func point(_ t: DraftTarget) -> Bool {
        if farMachine != nil { return false }
        if isHeld {
            if let c = conversation { fail(heldHere ? "The message is in its Undo window. Undo it first, or wait a moment." : Self.anotherHeld, conversation: c) }
            return false
        }
        if dictating {
            notify("Stop dictation first.", isError: true)
            return false
        }
        putOutcomeAway()
        for e in extensions { e.willPoint(in: self) }
        target = t
        pointerOpen = false
        persistDraft()
        focusToken += 1
        return true
    }

    /// Reply to a turn's reply, with the passage selected in it when there is one.
    @discardableResult public func pointAtReply(turn: Turn, passage: String = "") -> Bool {
        let at = turn.replyAt ?? turn.at
        let when = at.map { " \u{00B7} " + BarPointer.when($0) } ?? ""
        let clipped = BarPointer.clip(passage, 100)
        return point(DraftTarget(title: "Reply to \(name)\(when)", pointer: BarPointer.reply(at: at, reply: turn.reply, passage: passage), passage: clipped,
                                 bare: BarPointer.reply(at: at, reply: turn.reply)))
    }

    /// "Ask about this" on a step's sheet.
    @discardableResult public func pointAtStep(turn: Turn, index: Int) -> Bool {
        guard turn.steps.indices.contains(index) else { return false }
        let step = turn.steps[index]
        let at = step.at ?? turn.replyAt ?? turn.at
        let when = at.map { " \u{00B7} " + BarPointer.when($0) } ?? ""
        let pointer = BarPointer.step(at: at, kind: StepsView.label(step.kind), summary: step.summary)
        return point(DraftTarget(title: "About a step \u{00B7} \(name)\(when)", pointer: pointer, bare: pointer))
    }

    // MARK: Sending

    /// What becomes of a conversation's send is said under its id.
    private func say(_ what: Result, for c: String) { results[c] = Said(what: what, at: clock.now()) }

    /// A refusal before anything left. Words that may have gone keep their line, and the refusal is said beside it.
    private func fail(_ words: String, conversation c: String) {
        if results[c]?.what.holdsWords == true { notify(words, isError: true); return }
        if c == conversation { notice = nil }
        say(.failed(words), for: c)
    }

    /// The window ended (or Send now): the message leaves, once. The box is cleared here, not before, so Undo had everything to give back.
    private func start(_ captured: Snapshot, _ held: HeldMessage) {
        let snap = holding ?? captured   // the conversation's id may have moved on (a `/clear`) during the window
        holding = nil
        // Writes turned off inside the window win: nothing leaves, the box and the pointer are left as they were, and the line says so.
        guard let sender else {
            fail(WritesWords.heldAndOff, conversation: snap.conversation)
            hold.finish(by: self, .failed(WritesWords.heldAndOff))
            return
        }
        // What the message names is made ready after this (photos are uploaded), and an upload for another machine can take minutes.
        var message = held.message
        // For another machine: the id an earlier try of this message left with and the photo ids it saved there. The words are kept under the id
        // before they leave the box.
        var kept: KeptSends.Entry?, sendID = ""
        if let machine = message.machine {
            kept = held.retry.flatMap { keptSends.entry($0) } ?? keptSends.find(session: held.sid, machine: machine, text: message.text, photos: message.photoNames)
            sendID = held.retry ?? kept?.sendID ?? FarSend.newID()
            message.keptImages = kept.flatMap { keptSends.images($0.sendID) } ?? []
            keptSends.leaving(sendID, session: held.sid, machine: machine, text: message.text, photos: message.photoNames, retry: held.retry != nil)
        }
        if !held.apart { clear(snap) }
        flight = true; flying = snap
        results[snap.conversation] = nil; notice = nil; flightNote = nil
        // The time the message leaves, as the page takes it: the log stamps it when the pane receives it, and the copy is matched from here.
        let leftAt = clock.now()
        if !held.apart { for e in extensions { e.sendStarted(conversation: snap.conversation, in: self) } }
        hold.departed(by: self)
        Task { [weak self, message, kept, sendID] in
            guard let self else { return }
            // What the message names is made ready first (photos are uploaded); one that cannot be stops the send before anything is typed anywhere.
            var message = message
            // The conversation's id may move on during an upload (a `/clear`): each extension is told the id as it is when its turn comes.
            do { for e in self.extensions { message = try await e.prepare(message, conversation: self.flying?.conversation ?? snap.conversation, in: self) } }
            catch {
                self.stopUnsent((error as? BarSendStop)?.words ?? "Not sent: the message could not be made ready.", sendID: sendID, kept: kept, snap, held, at: leftAt)
                return
            }
            // Writes turned off while photos uploaded (minutes, for another machine) win: nothing has been typed yet. A message with no photos had
            // nothing to wait for, and is a request already on its way, which the switch does not touch.
            if self.sender == nil && !message.images.isEmpty { self.stopUnsent(WritesWords.heldAndOff, sendID: sendID, kept: kept, snap, held, at: leftAt); return }
            guard let machine = message.machine else {
                let outcome = await sender.send(session: held.sid, text: message.text, images: message.images)
                self.finish(outcome, snap, held, at: leftAt)
                return
            }
            guard let far = sender as? FarReaderSending else {
                self.finish(FarVerdict(.back(words: "Not sent: this reader cannot send to another machine.", retry: false), .kept), sendID: sendID, snap, held, at: leftAt)
                return
            }
            let verdict = await self.keptSends.deliver(FarSend(session: held.sid, machine: machine, sendID: sendID, text: message.text, images: message.images),
                                                       photos: message.photoNames, retry: held.retry != nil, machine: self.label(of: machine), using: far)
            self.finish(verdict, sendID: sendID, snap, held, at: leftAt)
        }
    }

    private func label(of machine: String) -> String { FarRules.label(of: machine, in: machines) }

    /// The message could not leave: nothing was asked of the pane, though an earlier try of the same message may still be in it.
    private func stopUnsent(_ why: String, sendID: String, kept: KeptSends.Entry?, _ snap: Snapshot, _ held: HeldMessage, at: Double) {
        guard let machine = held.message.machine else { finish(.notSent(why), snap, held, at: at); return }
        let verdict = FarSendRules.verdict(.notSent(why), machine: label(of: machine), retry: held.retry != nil, unanswered: kept?.unanswered ?? false, now: clock.now())
        finish(verdict, sendID: sendID, snap, held, at: at)
    }

    /// The request is over, or was never made: the bar is free for the next one.
    private func landed(_ captured: Snapshot) -> Snapshot {
        let snap = flying ?? captured
        flight = false; flying = nil; flightNote = nil
        if snap.conversation == conversation { notice = nil }
        return snap
    }

    /// A message for this Mac.
    private func finish(_ outcome: SendOutcome, _ captured: Snapshot, _ held: HeldMessage, at: Double) {
        let snap = landed(captured)
        var restored = false
        let said: Result
        switch outcome {
        case .sent(let info):
            if info.delivery == .notDelivered {
                putBack(snap); restored = true
                said = .failed(SendRefusal.notTaken(info.label))
            } else {
                said = .sent(keepSent(info, snap, held, at: at))
            }
        case .refused(_, let message): putBack(snap); restored = true; said = .failed(message)
        case .notSent(let message): putBack(snap); restored = true; said = .failed(message)
        case .mayHaveRun(let message): said = .uncertain(message, text: held.message.text)
        }
        tellEnd(outcome, putBack: restored, said, snap)
    }

    /// A message for another machine: every answer that is not a success puts the words back.
    private func finish(_ verdict: FarVerdict, sendID: String, _ captured: Snapshot, _ held: HeldMessage, at: Double) {
        let snap = landed(captured)
        switch verdict.bar {
        case .sent(let info, let note):
            tellEnd(.sent(info), putBack: false, .sent(keepSent(info, snap, held, at: at, note: note)), snap)
        case .back(let words, let retry):
            // The extensions read one thing from the code: a photo the machine no longer has is uploaded again.
            let code = verdict.photosGone ? "image_gone" : ""
            // Words that may be in the far pane, or are there, do not go back beside what was written since: the next message would carry them and
            // they would be typed a second time. Kept words that were tried again were never in the box.
            if held.apart || (verdict.mayBeThere && holdsMore(than: held.message, in: snap.conversation)) {
                // The words stay kept (`unreturned`): a later launch offers them again, until Dismiss.
                let why = FarSendRules.apartFromBox(words)
                tellEnd(.refused(code: code, message: why), putBack: false, .keptApart(why, message: held.message, id: sendID, retry: retry), snap)
                return
            }
            putBack(snap)
            keptSends.returned(sendID)
            tellEnd(.refused(code: code, message: words), putBack: true, retry ? .unconfirmed(words, sendID: sendID) : .failed(words), snap)
        }
    }

    /// The record of a message the reader typed, and its faded copy. With a `note` (a Retry found the first try had landed) there is no copy: it
    /// would be matched by a time after that try.
    private func keepSent(_ info: SentInfo, _ snap: Snapshot, _ held: HeldMessage, at: Double, note: String? = nil) -> SentRecord {
        let record = SentRecord(at: at, label: info.label, agent: info.agent, delivered: info.delivery?.rawValue, note: note)
        if note == nil { hold.keepCopy(in: snap.conversation, text: info.text ?? held.message.text, pointed: snap.target != nil, record: record) }
        return record
    }

    private func tellEnd(_ outcome: SendOutcome, putBack: Bool, _ said: Result, _ snap: Snapshot) {
        say(said, for: snap.conversation)
        for e in extensions { e.sendFinished(outcome, putBack: putBack, conversation: snap.conversation, in: self) }
        // The other bars hear last, once what the extensions took is back where they read it.
        hold.finish(by: self, said)
    }

    /// The words left the box with the message: the box, the pointer and the kept draft are cleared, in every bar on the conversation.
    private func clear(_ snap: Snapshot) {
        if onScreen(snap.conversation) { load(nil) }
        share(Draft(text: "", sid: snap.conversation), ids: [snap.conversation] + sendIds)
    }

    /// The conversation holds something that was not part of `sent`: words, a pointer, words dictation is writing, a comment or a photo. Words
    /// brought back beside it would leave with it.
    private func holdsMore(than sent: OutgoingMessage, in conversation: String) -> Bool {
        let ids = [conversation] + sendIds
        let now = onScreen(conversation) ? Draft(text: text, sid: conversation, target: target) : box(of: ids)
        if let now, !SendRules.normalised(now.text).isEmpty || now.target != nil { return true }
        if hold.dictation.locked(ids) { return true }
        return extensions.contains { $0.holdsMore(than: sent, conversation: conversation, in: self) }
    }

    /// What did not go comes back to the conversation's box. A box that holds words or a pointer by now is left as it is when an extension takes the sent
    /// words (the batch, as a comment); with none to take them they go above what was typed meanwhile.
    private func putBack(_ snap: Snapshot) {
        let ids = [snap.conversation] + sendIds, here = onScreen(snap.conversation)
        let now = here ? Draft(text: text, sid: snap.conversation, target: target) : box(of: ids) ?? Draft(text: "", sid: snap.conversation)
        let empty = SendRules.normalised(now.text).isEmpty
        // A box that dictation is writing into is taken too: words put in it would be written over.
        if !empty || now.target != nil || hold.dictation.locked(ids), extensions.contains(where: { $0.keepUnsent(SendRules.normalised(snap.typed), conversation: snap.conversation, in: self) }) { return }
        // A message of photos or a batch alone had no words in the box: what was typed meanwhile stays as it is.
        let words = snap.typed.isEmpty ? now.text : empty ? snap.typed : snap.typed + "\n\n" + now.text
        guard here else { share(Draft(text: words, sid: snap.conversation, target: now.target ?? snap.target), ids: ids); return }
        // The pointer first: a change of the words writes the box, which must have both.
        if target == nil { target = snap.target }
        text = words
        persistDraft()
    }

    // MARK: The conversation's send, as this bar or another one changes it

    public func sendHold(_ hold: SendHold, did event: SendHoldEvent) {
        let me = ObjectIdentifier(self)
        switch event {
        case .changed:
            // Another bar's message is in this conversation now: a question this bar asked would sit beside Undo and Now buttons that act on that one.
            if let s = here, s.from != me { commandAsk.close() }
        case .departed(let s):
            if s.from != me {
                for id in s.ids {
                    if let what = results[id]?.what, what.holdsWords, !what.goesAgain(with: s.meta.retry) { continue }
                    results[id] = nil
                }
                if shows(s) { boxChanged() }
            }
        case .undone(let s, let said):
            var c = shows(s) ? conversation : nil
            if s.from == me, let mine = holding { c = mine.conversation; holding = nil }
            if let c {
                if c == conversation { notice = nil }
                switch said {
                case .failed(let why) where c == conversation: fail(why, conversation: c)
                case .undone where c == conversation && result?.holdsWords == true: notify(Self.undoneWords)
                default: show(said, for: c)
                }
            }
        case .ended(let s, let outcome):
            if s.from != me, shows(s), let c = conversation {
                show(outcome, for: c)
                boxChanged()
            }
            // The sent copy is new here too, and its line changes at the minute.
            scheduleRedraw()
        }
        tick += 1
    }

    /// What became of a send, as the hold tells it. It never replaces words of an earlier message of that conversation that may have gone: their line
    /// holds the only copy here, until Dismiss or this bar's next send.
    private func show(_ outcome: Result, for c: String) {
        if results[c]?.what.holdsWords == true { return }
        say(outcome, for: c)
    }

    /// The send is the conversation's on screen.
    private func shows(_ s: ConversationSend) -> Bool { !s.ids.isDisjoint(with: idsHere) }

    /// The lines change by themselves: the status about the last message leaves, and a sent message's hint and Dismiss change at the minute. One timer is
    /// set for the next such moment; a new result, a dismiss or a move to another conversation sets it again.
    func scheduleRedraw() {
        if let h = lateHandle { clock.cancel(h); lateHandle = nil }
        let now = clock.now()
        var moments = hold.sentCopies.map { $0.record.at + SendStatus.lateAfter + 0.1 }
        switch result {
        case .sent?: moments.append(resultAt + Self.sentSeconds + 0.05)
        case .undone?: moments.append(resultAt + Self.undoneSeconds + 0.05)
        default: break
        }
        guard let next = moments.filter({ $0 > now }).min() else { return }
        lateHandle = clock.after(next - now) { [weak self] in
            guard let self else { return }
            self.lateHandle = nil
            self.tick += 1
            self.scheduleRedraw()
        }
    }
}
