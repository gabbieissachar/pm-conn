// The Undo window (a port of `makeSendHold`, `undosend.js`) and the request that follows it: Send holds the message here for a few seconds and nothing is
// asked of any server or pane until the window ends, so Undo inside it can say the message was never sent. The hold belongs to the conversation, not to
// a bar (slice D2b): the bars of a launch share one `SendHold` (the Reader column's and each Watch column's), a conversation has at most one message
// on its way from the press to the end of its request, and every bar on that conversation sees it. A conversation also has one box: the bars on it
// show the same words, pointer and photos, and a change in one is passed to the others through here (slice D2b-limits). The faded copies of the
// messages the reader took are kept here for the same reason. Foundation only.
import Foundation

/// What goes out: the words and, from slice D2 on, the ids of uploaded photos. `photoCount` is how many photos wait to be uploaded when the Undo
/// window ends (their ids exist only after the upload, so a message of photos alone is known by the count).
public struct OutgoingMessage: Equatable, Sendable {
    public var text: String
    public var images: [String]
    public var photoCount: Int
    /// The linked machine the message goes to, read once when Send was pressed; nil for this Mac. Nothing read later changes it.
    public var machine: String?
    /// The waiting photos by name and size, in order: how a message for another machine is known again.
    public var photoNames: [KeptSends.PhotoName] = []
    /// The ids an earlier try of this message saved its photos under on that machine, so they are not uploaded again.
    public var keptImages: [String] = []
    public init(text: String, images: [String] = [], photoCount: Int = 0, machine: String? = nil) {
        self.text = text; self.images = images; self.photoCount = photoCount; self.machine = machine
    }
    /// The message carries photos, uploaded or still to be.
    public var hasImages: Bool { !images.isEmpty || photoCount > 0 }
}

/// A message in its window: the conversation it was typed in, what goes out, and when Send was pressed.
public struct HeldMessage: Equatable, Sendable {
    public var sid: String
    public var message: OutgoingMessage
    public var at: Double
    /// The send id this message carries again, when Retry was pressed.
    public var retry: String?
    /// A Retry of words kept apart from the box: nothing of the box, the batch or the photos goes with it or is cleared for it.
    public var apart = false
    /// These words may already be in the far pane with other photos: the window's line says so.
    public var otherPhotos = false
    public init(sid: String, message: OutgoingMessage, at: Double, retry: String? = nil) { self.sid = sid; self.message = message; self.at = at; self.retry = retry }
}

/// A conversation's one message on its way: in its Undo window, then being sent.
public struct ConversationSend: Equatable {
    /// Every session id the conversation is known by (a `/clear` adds one), so each bar finds it under the ids its own entry has.
    public var ids: Set<String>
    public var meta: HeldMessage
    /// The bar Send was pressed in (nil for a caller with none): it runs the request.
    public var from: ObjectIdentifier?
    /// The agent's name, and the words and pointer in that bar's box, when Send was pressed.
    public var name: String
    public var typed: String
    public var target: DraftTarget?
    /// The window has ended and the request is on its way.
    public var flying = false
    /// What the send says while it runs ("Uploading photo 1 of 2").
    public var note: String?
    /// The bars lay a faded copy of it. False for a message no bar typed (the answer sheet's).
    public var hasCopy = true
}

public enum SendHoldEvent {
    /// A window began or counted down, or the note or the stage of a send changed: draw again.
    case changed
    /// The window ended and the words left the box of the bar that sends them.
    case departed(ConversationSend)
    /// Taken back inside the window: nothing was sent. The result is what the bars say: `.undone`, or why it was taken back.
    case undone(ConversationSend, MessageBarModel.Result)
    /// The request ended.
    case ended(ConversationSend, MessageBarModel.Result)
}

@MainActor public protocol SendHoldObserver: AnyObject {
    func sendHold(_ hold: SendHold, did event: SendHoldEvent)
    /// The words and pointer in the observer's box when it is on screen on the conversation known by any of `ids`, else nil.
    func box(in ids: [String]) -> Draft?
    /// Another bar changed that conversation's box: this one shows the same.
    func boxDidChange(to box: Draft, in ids: [String])
}

public extension SendHoldObserver {
    func box(in ids: [String]) -> Draft? { nil }
    func boxDidChange(to box: Draft, in ids: [String]) {}
}

@MainActor public final class SendHold {
    public nonisolated static let defaultSeconds: Double = 5

    private struct Slot {
        var send: ConversationSend
        let number: Int
        weak var owner: AnyObject?
        let job: @MainActor () -> Void
        let deadline: Double
        var timer: Int?
        var tick: Int?
    }

    private struct Watcher { weak var observer: SendHoldObserver? }

    private let clock: SendClock
    private var slots: [Slot] = []
    private var watchers: [Watcher] = []
    private var counter = 0
    /// Every session id each conversation has been known by here (a `/clear` adds one), and its home: the newest of them, under which the draft, the
    /// batch and the photos are kept, so a bar that has not read the new id yet reads and writes the same ones.
    private var families: [(home: String, ids: Set<String>)] = []
    /// The photos waiting to go: part of a conversation's box, so every bar on it shows them and no bar sends its words without them.
    public let photos = PhotoStore()
    /// The conversations a bar is dictating into (slice D3): every bar on one is locked while the words arrive.
    let dictation = DictationLocks()
    /// Each batch comment taken into the box by Edit goes back to this place, by conversation (the page keeps it with the draft).
    var editing: [String: Int] = [:]
    /// Messages the reader took that their conversation does not hold yet (the faded copies, ROADMAP N174): every bar on the conversation shows
    /// them, and a Dismiss takes one from all of them.
    var sentCopies: [SentCopy] = []
    private var copyCounter = 0
    private var kept: KeptSends?

    public init(clock: SendClock) { self.clock = clock }

    /// The send ids of messages for other machines that no answer has settled: one list for every bar of a launch, kept in the first bar's storage.
    func keptSends(in storage: DraftStorage) -> KeptSends {
        if let kept { return kept }
        let made = KeptSends(storage: storage, now: { [clock] in clock.now() })
        kept = made
        return made
    }

    /// Tells `observer` what happens to every conversation's send, for as long as it lives (it is held weakly).
    public func add(_ observer: SendHoldObserver) {
        watchers.removeAll { $0.observer == nil }
        watchers.append(Watcher(observer: observer))
    }

    /// Holds `job` for `seconds`, then runs it once. False when the conversation already has a message on its way. The send stays until `finish`, or `drop`.
    /// `owner` is the bar (or other caller) that runs the request: a window whose owner is gone ends as undone, and its job never runs.
    public func begin(_ meta: HeldMessage, ids: [String] = [], owner: AnyObject? = nil, name: String = "", typed: String = "", target: DraftTarget? = nil,
                      seconds: Double = SendHold.defaultSeconds, job: @escaping @MainActor () -> Void) -> Bool {
        let all = Set(ids).union([meta.sid])
        guard index(in: Array(all)) == nil else { return false }
        counter += 1
        let number = counter
        let send = ConversationSend(ids: all, meta: meta, from: owner.map { ObjectIdentifier($0) }, name: name, typed: typed, target: target)
        let timer = clock.after(seconds) { [weak self] in _ = self?.release(number: number) }
        slots.append(Slot(send: send, number: number, owner: owner, job: job, deadline: clock.now() + seconds, timer: timer))
        countDown(number)
        tell(.changed)
        return true
    }

    /// A send with no Undo window (the answer sheet's, whose page has none): the conversation is taken for as long as its request runs. Nil when it
    /// already has a message on its way. Give the number back to `end(claim:)`.
    public func claim(_ meta: HeldMessage, ids: [String], name: String) -> Int? {
        let all = Set(ids).union([meta.sid])
        guard index(in: Array(all)) == nil else { return nil }
        counter += 1
        var send = ConversationSend(ids: all, meta: meta, from: nil, name: name, typed: "", target: nil)
        send.flying = true
        send.hasCopy = false
        slots.append(Slot(send: send, number: counter, owner: nil, job: {}, deadline: clock.now(), timer: nil))
        tell(.changed)
        return counter
    }

    public func end(claim: Int) {
        guard let i = index(number: claim) else { return }
        slots.remove(at: i)
        tell(.changed)
    }

    // MARK: Dictation

    /// `owner` began a dictation press in the conversation known by `ids`, or ended it (nil): every bar draws again.
    func setDictating(_ ids: [String]?, by owner: AnyObject) {
        if dictation.set(ids.map { family(of: $0) }, by: owner) { tell(.changed) }
    }

    // MARK: Reading

    // MARK: One box per conversation

    /// Every id the conversation known by any of `ids` has had, `ids` among them.
    public func family(of ids: [String]) -> [String] { Array(families.filter { !$0.ids.isDisjoint(with: ids) }.reduce(into: Set(ids)) { $0.formUnion($1.ids) }) }

    /// Where the conversation known by any of `ids` (newest first) is kept.
    public func home(of ids: [String]) -> String? { families.first { !$0.ids.isDisjoint(with: ids) }?.home ?? ids.first }

    /// The conversation's box as another bar on screen shows it.
    func box(in ids: [String], besides asker: SendHoldObserver) -> Draft? {
        watchers.lazy.compactMap { w in w.observer === asker ? nil : w.observer?.box(in: ids) }.first
    }

    func boxChanged(to box: Draft, in ids: [String], by writer: SendHoldObserver) {
        for w in watchers where w.observer !== writer { w.observer?.boxDidChange(to: box, in: ids) }
    }

    /// The message on its way in the conversation known by any of `ids`.
    public func send(in ids: [String]) -> ConversationSend? { index(in: ids).map { slots[$0].send } }
    /// The message `owner` took Send for, wherever that bar has moved since.
    public func send(by owner: AnyObject) -> ConversationSend? { index(by: owner).map { slots[$0].send } }

    /// Whole seconds left in the window, rounded up, so the last second reads 1 and never 0 while the message is still held. 0 with no window.
    public func secondsLeft(in ids: [String]) -> Int {
        guard let i = index(in: ids), !slots[i].send.flying else { return 0 }
        return max(1, Int(ceil(slots[i].deadline - clock.now())))
    }

    // MARK: The window

    /// Takes the conversation's message back before it left: the job never runs. False when it already left, or there is none.
    @discardableResult public func undo(in ids: [String], saying result: MessageBarModel.Result = .undone) -> Bool {
        guard let i = index(in: ids), !slots[i].send.flying else { return false }
        takeBack(i, result)
        return true
    }

    /// "Send now": runs the job at once instead of at the end of the window.
    @discardableResult public func release(in ids: [String]) -> Bool {
        guard let i = index(in: ids) else { return false }
        return release(number: slots[i].number)
    }

    // MARK: The request

    /// A `/clear` gave the conversation a new id: its box and its message are known by that one too. `ids` is a bar's list, its newest id first.
    public func adopt(_ ids: [String]) {
        if let i = index(in: ids) { slots[i].send.ids.formUnion(ids) }
        guard ids.count > 1, let newest = ids.first else { return }
        let seen = families.filter { !$0.ids.isDisjoint(with: ids) }
        // A bar that has not read the newest id yet hands in an older list: it does not move the conversation back.
        let home = seen.first { $0.ids.contains(newest) }?.home ?? newest
        let all = seen.reduce(into: Set(ids)) { $0.formUnion($1.ids) }
        families.removeAll { !$0.ids.isDisjoint(with: all) }
        families.append((home, all))
    }

    /// The sending bar has cleared its box: the words are on their way.
    public func departed(by owner: AnyObject) {
        if let i = index(by: owner) { tell(.departed(slots[i].send)) }
    }

    public func note(_ words: String?, by owner: AnyObject) {
        guard let i = index(by: owner), slots[i].send.note != words else { return }
        slots[i].send.note = words
        tell(.changed)
    }

    /// The request ended: the conversation can take another message.
    public func finish(by owner: AnyObject, _ result: MessageBarModel.Result) {
        guard let i = index(by: owner), slots[i].send.flying else { return }
        let send = slots.remove(at: i).send
        tell(.ended(send, result))
    }

    // MARK: The faded copies

    func keepCopy(in conversation: String, text: String, pointed: Bool, record: SentRecord) {
        copyCounter += 1
        sentCopies.append(SentCopy(id: copyCounter, conversation: conversation, text: text, pointed: pointed, record: record))
    }

    /// A `/clear` gave the conversation a new id: its copies move to it.
    func moveCopies(from old: String, to new: String) {
        for i in sentCopies.indices where sentCopies[i].conversation == old { sentCopies[i].conversation = new }
    }

    func dismissCopy(_ id: Int) {
        sentCopies.removeAll { $0.id == id }
        tell(.changed)
    }

    /// Frees the slot of a send that has left, for a caller that follows the request itself and has no bar to tell (a permission answer, slice Q11).
    public func drop(by owner: AnyObject) {
        if let i = index(by: owner), slots[i].send.flying { slots.remove(at: i) }
    }

    // MARK: Inside

    private func index(in ids: [String]) -> Int? { slots.firstIndex { !$0.send.ids.isDisjoint(with: ids) } }
    private func index(by owner: AnyObject) -> Int? { slots.firstIndex { $0.owner === owner } }
    private func index(number: Int) -> Int? { slots.firstIndex { $0.number == number } }

    private func tell(_ event: SendHoldEvent) {
        for w in watchers { w.observer?.sendHold(self, did: event) }
    }

    private func stopTimers(_ i: Int) {
        if let t = slots[i].timer { clock.cancel(t) }
        if let t = slots[i].tick { clock.cancel(t) }
        slots[i].tick = nil
    }

    private func takeBack(_ i: Int, _ result: MessageBarModel.Result = .undone) {
        stopTimers(i)
        let send = slots.remove(at: i).send
        tell(.undone(send, result))
    }

    @discardableResult private func release(number: Int) -> Bool {
        guard let i = index(number: number), !slots[i].send.flying else { return false }
        // The bar that holds the words is gone (its column closed without taking the message back): nothing is sent.
        if slots[i].send.from != nil && slots[i].owner == nil { takeBack(i); return false }
        stopTimers(i)
        slots[i].send.flying = true
        let job = slots[i].job
        job()
        tell(.changed)
        return true
    }

    /// A redraw each second while the window is open, on a timer of the message's own, so its seconds fall where its window began.
    private func countDown(_ number: Int) {
        guard let i = index(number: number), !slots[i].send.flying else { return }
        slots[i].tick = clock.after(1) { [weak self] in
            guard let self, self.index(number: number) != nil else { return }
            self.tell(.changed)
            self.countDown(number)
        }
    }
}
