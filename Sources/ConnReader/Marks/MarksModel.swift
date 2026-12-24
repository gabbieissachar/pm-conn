// The native reader's marks (slice C3): pins, hidden parts and the read-later queue. One model per reader holds the three lists as the reader's own
// stores last answered, works out the per-turn keys the text is built with (`MarksStore.keys`), and makes the changes a button or a panel asks for.
//
// A change is shown once it is saved: it is sent, and the list the store answers with replaces ours. A refused or lost write changes nothing on
// screen, says why in the notice, and is followed by a fresh read. A read that started before a write finished is dropped, since it may be older.
// Another machine's conversation (multi-machine slice X2) keeps its pins and hidden parts on that machine: a change names it, the lists hold that
// machine's items with their `machine`, and a change that machine cannot take now is refused at the click in the page's words. The queue is this
// Mac's for every conversation.
// With no backend and no writer, or with the writes switch off (slice Q1), every control says so and nothing is sent. Reads are three small GETs, on open, after
// every write of our own and every ten seconds while the column is on screen. A reader can be made without the marks (no button, no panel and no
// read), and a reader can follow another's marks (a Watch column follows the Reader column's: ROADMAP N140). Foundation and SwiftUI only: macOS and iOS.
import Combine
import SwiftUI

@MainActor public final class MarksModel: ObservableObject {
    /// One line the reader's middle layer shows for a few seconds: what was done, or why it was not, with Undo when there is one.
    public struct Notice: Equatable, Identifiable {
        public let id: Int
        public let text: String
        public let isError: Bool
        public let undoLabel: String?
    }

    @Published public private(set) var store = MarksStore()
    /// The hidden parts are drawn (muted, each with "Show again") instead of left out. In memory only, as the page's.
    @Published public private(set) var showHidden = false
    @Published public private(set) var notice: Notice?
    /// A list has been read at least once.
    @Published public private(set) var loaded = false
    /// Why the last read failed, in words; nil when it worked.
    @Published public private(set) var readProblem: String?
    /// The panel on show over the conversation, if one is, and which pins it lists.
    public enum Panel: Equatable, Sendable { case pins, queue }
    @Published public private(set) var panel: Panel?
    @Published public var pinsOfEveryConversation = false

    /// The stand-in a fixture launch, the iPhone app and the tests set; none means the real routes through the model's own source and writer.
    public var backend: MarksBackend?
    /// The writer the app lends a reader that has none of its own (a Watch column borrows the Reader column's, as its permission cards do). The Sheet
    /// panel writes with it too.
    public var writerSource: (() -> ReaderWriter?)?
    var writer: ReaderWriter? { writerSource?() ?? host?.writer }
    private var followed: AnyCancellable?
    /// A pin of another conversation goes here when set, instead of taking the place of the one on screen (a Watch column hands it to the column
    /// rule, so its conversation and the message bar's recipient stay). `conv` is the conversation's own id, `showHidden` says the pinned part is
    /// hidden. false: nothing could take it.
    public var openElsewhere: ((_ conv: String, _ uid: String, _ showHidden: Bool) -> Bool)?
    public var pollInterval: Double = 10
    public var noticeSeconds: Double = 8

    /// What every control says while writes are off: the one sentence of `WritesWords` (slice Q1).
    public static let writesOffText = WritesWords.controlOff
    /// The writes switch (`ReaderModel.setWrites`): off, every control says why and nothing is sent, whatever backend or writer is held. On unless the app turned it off.
    @Published public var writesEnabled = true

    /// Whether this reader has the marks (`ReaderModel`'s `withMarks`). Set once, when it joins.
    public private(set) var isOn = true

    private weak var host: ReaderModel?
    /// The keys of each conversation as last worked out (cleared when a list or the hidden switch changes), and as last handed to the text for the
    /// conversation on screen: a change is the difference between the two.
    private var keyCache: [String: [String: Set<String>]] = [:]
    private var handed: [String: [String: Set<String>]] = [:]
    private var inFlight = Set<String>()
    private var writeCount = 0
    private var reading = false
    private var pollTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var noticeSeq = 0
    private var undoAction: (() -> Void)?

    public init() {}

    /// Joins these marks to another reader's: the same stand-in if it has one, its writer (lent at each use) and its writes switch, followed live.
    public func follow(_ other: MarksModel, writer: @escaping () -> ReaderWriter?) {
        backend = other.backend
        writerSource = writer
        followed = other.$writesEnabled.sink { [weak self] on in MainActor.assumeIsolated { self?.writesEnabled = on } }
    }

    // MARK: Joining the reader

    /// Called once from the model's setup: registers the keys the text is built with, the hidden test the jumps use and the three buttons' handlers.
    /// A reader without the marks registers none of them.
    func attach(_ model: ReaderModel, on: Bool) {
        host = model
        isOn = on
        guard on else { return }
        model.register(keyProvider: { [weak self] conv in MainActor.assumeIsolated { self?.provide(conv) ?? [:] } })
        model.isHidden = { [weak self] uid, part in MainActor.assumeIsolated { self?.isHidden(uid: uid, part: part) ?? false } }
        for name in MarkButtons.names {
            model.register(turnAction: name) { [weak self] a in self?.clicked(a) }
        }
    }

    private func clicked(_ a: TurnAction) {
        guard let kind = MarkKind(rawValue: a.name), let part = a.arg.flatMap(MarkPart.init(rawValue:)) else { return }
        Task { await self.toggle(kind, uid: a.uid, part: part) }
    }

    // MARK: The conversation on screen

    var conversation: String? { host?.entry?.id }

    /// The session ids of the conversation on screen, as the page's `session.ids || [session.id]`; a pin or a queue is kept under any of them.
    public var conversationIDs: [String] {
        guard let e = host?.entry else { return [] }
        return Self.ids(e.id, e.ids)
    }

    private static func ids(_ conv: String, _ had: [String]) -> [String] {
        var ids = had
        if !ids.contains(conv) { ids.insert(conv, at: 0) }
        return Array(ids.prefix(64))
    }

    /// The linked machine the conversation on screen runs on; nil for this Mac's.
    private var machine: String? { host?.entry?.machine }

    public var pinsHere: [Mark] { store.pins(in: conversationIDs, machine: machine) }
    public var hiddenHere: [Mark] { store.hidden(in: conversationIDs, machine: machine) }
    public var queueHere: [QueueItem] { store.queue(in: conversationIDs) }

    /// Whether a part is hidden in this conversation and not on show (the jumps from one turn to the next skip it).
    public func isHidden(uid: String, part: String) -> Bool {
        guard !showHidden, let p = MarkPart.allCases.first(where: { $0.name == part }) else { return false }
        return isHiddenHere(uid: uid, part: p)
    }

    public func isHiddenHere(uid: String, part: MarkPart) -> Bool { hiddenHere.contains { $0.key == MarksStore.key(uid, part) } }
    public func isPinnedHere(_ key: String) -> Bool { pinsHere.contains { $0.key == key } }

    // MARK: The keys the text is built with

    private func keys(forConversation conv: String) -> [String: Set<String>] {
        if let k = keyCache[conv] { return k }
        let e = host?.conversations.first { $0.id == conv } ?? (host?.entry?.id == conv ? host?.entry : nil)
        let k = store.keys(showHidden: showHidden, in: Self.ids(conv, e?.ids ?? []), machine: e?.machine)
        keyCache[conv] = k
        return k
    }

    /// What `ReaderModel.open` asks for: the keys of one conversation's turns.
    private func provide(_ conv: String) -> [String: Set<String>] {
        let k = keys(forConversation: conv)
        handed[conv] = k
        return k
    }

    public var canWrite: Bool { writesEnabled && (backend != nil || writer != nil) }
    private var resolved: MarksBackend { backend ?? LiveMarksBackend(reader: host?.source as? ReaderRouteSource, writer: writer) }

    // MARK: Reading

    /// What a panel says when its list may not be what the reader holds: why the last read failed, or that no list has been read yet. nil when
    /// the last read worked.
    public var unreadText: String? {
        if let p = readProblem { return loaded ? "Some marks could not be read (\(p)): a list may be missing or out of date." : "The marks could not be read: \(p)" }
        return loaded ? nil : "Reading the marks\u{2026}"
    }

    /// Reads the three lists. A list that fails is left as it was; the failure is kept for the panels.
    public func refresh() async {
        guard isOn, !reading else { return }
        reading = true
        defer { reading = false }
        let started = writeCount
        let b = resolved
        async let pins = Self.fetch(b, .pin), hidden = Self.fetch(b, .hide), queue = Self.fetch(b, .queue)
        let results: [(MarkKind, Result<Data, Error>)] = [(.pin, await pins), (.hide, await hidden), (.queue, await queue)]
        // A write that finished while this read was out may be newer than what came back.
        guard started == writeCount else { return }
        var next = store
        var problem: String?
        var read = 0
        for (kind, r) in results {
            switch r {
            case .failure(let e): problem = problem ?? Self.plain(e)
            case .success(let data):
                if let a = MarksStore.answer(kind, data) { next.apply(a, kind: kind); read += 1 } else { problem = problem ?? MarksError.notAList.description }
            }
        }
        readProblem = problem
        if read > 0 { loaded = true }
        adopt(next)
        // The linked machines' stars go with the marks' beat (the reader model keeps them, for the picker).
        await host?.readFarStars(b)
    }

    private static func fetch(_ b: MarksBackend, _ kind: MarkKind) async -> Result<Data, Error> {
        do { return .success(try await b.read(kind)) } catch { return .failure(error) }
    }

    /// Reads now without waiting (a conversation opened).
    func refreshSoon() { Task { await self.refresh() } }

    /// What else is read on the marks' beat (the Sheet button's marked replies, slice Q9).
    var alsoPoll: (@MainActor () async -> Void)?

    /// The column is on screen (or not): only a column on screen asks the reader every few seconds.
    func setVisible(_ v: Bool) {
        pollTask?.cancel(); pollTask = nil
        guard v, isOn else { return }
        let interval = pollInterval
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                await self?.alsoPoll?()
                try? await Task.sleep(nanoseconds: UInt64(max(0.01, interval) * 1_000_000_000))
                if self == nil { return }
            }
        }
    }

    /// Takes a new state in: the published lists, the keys, and a rebuild of the loaded turns whose keys changed.
    private func adopt(_ next: MarksStore) {
        if next != store { store = next }
        updateKeys()
    }

    private func updateKeys() {
        keyCache = [:]
        guard let conv = conversation else { return }
        let old = handed[conv] ?? [:]
        let new = keys(forConversation: conv)
        handed[conv] = new
        guard new != old else { return }
        var changed = Set<String>()
        for uid in Set(new.keys).union(old.keys) where new[uid] != old[uid] { changed.insert(uid) }
        host?.marksChanged(changed)
    }

    public func setShowHidden(_ on: Bool) {
        guard on != showHidden else { return }
        showHidden = on
        updateKeys()
    }

    // MARK: Changing

    /// What a person reads when a change did not happen.
    static func plain(_ e: Error) -> String {
        if let w = e as? ReaderWriteError { return w.plain }
        if let m = e as? MarksError { return m.description }
        return ReaderModel.describe(e)
    }

    private func notify(_ text: String, error: Bool = false, undoLabel: String? = nil, undo: (() -> Void)? = nil) {
        noticeSeq += 1
        let id = noticeSeq
        notice = Notice(id: id, text: text, isError: error, undoLabel: undo == nil ? nil : (undoLabel ?? "Undo"))
        undoAction = undo
        noticeTask?.cancel()
        let seconds = noticeSeconds
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self, self.notice?.id == id else { return }
            self.dismissNotice()
        }
    }

    public func dismissNotice() { noticeTask?.cancel(); noticeTask = nil; notice = nil; undoAction = nil }

    /// The notice's Undo button.
    public func undoNotice() { let a = undoAction; dismissNotice(); a?() }

    /// Sends one change and takes the list it answers with. nil, with the reason in the notice, when it was not saved.
    @discardableResult
    private func send(_ kind: MarkKind, _ body: [String: Any], failure: String) async -> Data? {
        guard canWrite else { notify(Self.writesOffText, error: true); return nil }
        do {
            let data = try await resolved.write(kind, body)
            guard let a = MarksStore.answer(kind, data) else {
                notify("\(failure): \(MarksError.notAList.description)", error: true)
                await refresh()
                return nil
            }
            // Counted before the list is taken in, so a read that is out now is dropped when it comes back.
            writeCount += 1
            var next = store
            next.apply(a, kind: kind)
            loaded = true
            adopt(next)
            return data
        } catch {
            if case .mayHaveRun(let why)? = error as? ReaderWriteError {
                notify("\(failure): no answer from the reader (\(why)). It may not have been saved: reading it again.", error: true)
            } else {
                notify("\(failure): \(Self.plain(error))", error: true)
            }
            await refresh()
            return nil
        }
    }

    private func at(of turn: Turn, _ part: MarkPart) -> Double { (part == .message ? turn.at : (turn.replyAt ?? turn.at)) ?? 0 }

    /// The turn a button was on, its conversation, the key of the part and the conversation's machine; nil (with a notice) when a mark cannot be
    /// kept for it.
    private func target(_ uid: String, _ part: MarkPart) -> (turn: Turn, conv: String, key: String, machine: String?)? {
        guard let host, let e = host.entry, let turn = host.turn(uid) else { return nil }
        guard MarksStore.validUID(uid), MarksStore.validConv(e.id) else { notify("The reader cannot keep a mark for this turn: its id is not one the reader accepts.", error: true); return nil }
        return (turn, e.id, MarksStore.key(uid, part), e.machine)
    }

    /// Whether a mark of `kind` kept on `machine` can change now; says why when it cannot (the page's words). This Mac's always can.
    private func canKeep(_ kind: MarkKind, on machine: String?) -> Bool {
        let why = FarRules.keptReason(kind.keptOn(machine), kind == .pin ? "a pin" : "what is hidden", cap: kind == .pin ? "kept" : "hidden", in: host?.machines ?? [])
        if let why { notify(why, error: true) }
        return why == nil
    }

    /// A click on a turn's Pin, Hide or Queue (Unpin, Show again, Done) button.
    public func toggle(_ kind: MarkKind, uid: String, part: MarkPart) async {
        guard canWrite else { notify(Self.writesOffText, error: true); return }
        guard let t = target(uid, part) else { return }
        let tag = kind.rawValue + t.key
        guard inFlight.insert(tag).inserted else { return }
        defer { inFlight.remove(tag) }
        // A pin or a hidden part is taken off where it is kept, which a mark says; a new one goes to the conversation's machine, whose own count
        // is the one its store caps.
        switch kind {
        case .pin:
            if let pin = pinsHere.first(where: { $0.key == t.key }) { await unpin(pin) }
            else if !canKeep(.pin, on: t.machine) { return }
            else if store.pins.filter({ $0.machine == t.machine }).count >= MarksStore.maxPins { notify("There are \(MarksStore.maxPins) pins already: unpin some first.", error: true) }
            else { await send(.pin, MarksStore.pinBody(key: t.key, conv: t.conv, at: at(of: t.turn, part), machine: t.machine), failure: "Could not change the pin") }
        case .hide:
            if isHiddenHere(uid: uid, part: part) {
                // Show again takes off every copy that counts here: this Mac's and the conversation's machine's.
                for mark in hiddenHere where mark.key == t.key { guard await unhide(mark.key, on: mark.machine) else { return } }
            }
            else if !canKeep(.hide, on: t.machine) { return }
            else if store.hidden.filter({ $0.machine == t.machine }).count >= MarksStore.maxHidden { notify("There are \(MarksStore.maxHidden) hidden messages already: show some again first.", error: true) }
            else if await send(.hide, MarksStore.hideBody(key: t.key, conv: t.conv, at: at(of: t.turn, part), machine: t.machine), failure: "Could not hide the \(part.name)") != nil {
                // The Undo may be pressed on another conversation: it keeps the machine this went to.
                notify("Hid the \(part.name).", undoLabel: "Undo") { [weak self] in Task { await self?.unhide(t.key, on: t.machine) } }
            }
        case .queue:
            guard part == .reply else { return }
            if queueHere.contains(where: { $0.key == t.key }) { await done(t.key) }
            else if queueHere.count >= MarksStore.maxQueued { notify("The queue holds \(MarksStore.maxQueued) replies already: mark some Done first.", error: true) }
            else { await send(.queue, MarksStore.queueAddBody(conv: t.conv, ids: conversationIDs, key: t.key, at: at(of: t.turn, .reply)), failure: "Could not queue the reply") }
        }
    }

    /// Takes a pin off where it is kept.
    public func unpin(_ pin: Mark) async {
        guard canWrite else { notify(Self.writesOffText, error: true); return }
        guard canKeep(.pin, on: pin.machine) else { return }
        await send(.pin, MarksStore.unpinBody(key: pin.key, machine: pin.machine), failure: "Could not unpin")
    }

    /// A pin's short label: one line, at most 80 characters (what is typed is made so). An empty one takes the label off.
    public func describe(_ pin: Mark, _ text: String) async -> Bool {
        guard canWrite else { notify(Self.writesOffText, error: true); return false }
        guard canKeep(.pin, on: pin.machine) else { return false }
        return await send(.pin, MarksStore.describeBody(key: pin.key, description: text, machine: pin.machine), failure: "Could not save the pin description") != nil
    }

    /// Shows one hidden part again, on the machine that keeps it (nil: this Mac). False when it was not saved.
    @discardableResult func unhide(_ key: String, on machine: String?) async -> Bool {
        guard canWrite else { notify(Self.writesOffText, error: true); return false }
        guard canKeep(.hide, on: machine) else { return false }
        return await send(.hide, MarksStore.unhideBody(key: key, machine: machine), failure: "Could not show it again") != nil
    }

    /// Done: the reply is off the queue. Undo puts it back as it was (the store's own stamp); nothing else is taken with it. Undo goes to the
    /// conversation the reply was in, whatever is on screen by then.
    public func done(_ key: String) async {
        guard canWrite else { notify(Self.writesOffText, error: true); return }
        guard let conv = conversation else { return }
        let ids = conversationIDs
        guard let data = await send(.queue, MarksStore.queueRemoveBody(conv: conv, ids: ids, key: key), failure: "Could not mark the reply done") else { return }
        let removed = MarksStore.queueItems(data, field: "removed")
        let left = store.queue(in: ids).count
        notify(left > 0 ? "Done \u{00B7} \(left) left" : "Done \u{00B7} queue empty", undoLabel: removed.isEmpty ? nil : "Undo", undo: removed.isEmpty ? nil : { [weak self] in Task { await self?.putBack(removed, conv: conv, ids: ids) } })
    }

    public func clearQueue() async {
        guard canWrite else { notify(Self.writesOffText, error: true); return }
        guard let conv = conversation else { return }
        let ids = conversationIDs
        guard let data = await send(.queue, MarksStore.queueClearBody(conv: conv, ids: ids), failure: "Could not clear the queue") else { return }
        let cleared = MarksStore.queueItems(data, field: "cleared")
        if !cleared.isEmpty { notify("Cleared \(cleared.count)", undo: { [weak self] in Task { await self?.putBack(cleared, conv: conv, ids: ids) } }) }
    }

    /// Restores replies to the queue they came from, a few at a time so a long queue stays within the reader's body cap (16 KB).
    func putBack(_ items: [QueueItem], conv: String, ids: [String]) async {
        var from = 0
        while from < items.count {
            let chunk = Array(items[from..<min(items.count, from + MarksStore.restoreChunk)])
            guard await send(.queue, MarksStore.queueRestoreBody(conv: conv, ids: ids, items: chunk), failure: "Could not put the reply back") != nil else { return }
            from += MarksStore.restoreChunk
        }
    }

    // MARK: The panels

    /// A header button: its panel opens, or closes when it is the one on show. One panel at a time, as the page's.
    public func togglePanel(_ p: Panel) { panel = panel == p ? nil : p }
    public func closePanel() { panel = nil }

    // MARK: Going to a mark

    /// Goes to the turn a pin names: in this conversation by id, in another by opening it at the turn (or by handing it to `openElsewhere`). A
    /// hidden part is shown first, in whichever conversation it is hidden (a hidden turn is one line otherwise).
    public func open(_ m: Mark) { go(uid: m.uid, conv: m.conv, hiddenPart: m.part) }

    /// A queued reply is gone to at its "Reply" line, as the page lands on the reply card (`openQueued`).
    public func open(_ q: QueueItem) { go(uid: q.uid, conv: conversation ?? "", hiddenPart: .reply, atReply: true) }

    /// The page's `q` (`queueNext`): the first of the queue (oldest reply first) that the conversation still holds, hidden or not. It stays queued: only
    /// Done takes it off. A queue that could not be read is not called empty. With only the newest turns built it waits for the rest: an older queued
    /// reply may be among them.
    public func openNextQueued() {
        guard let host, host.phase == .ready else { return }
        guard host.whole else { host.runWhenWhole { [weak self] in self?.openNextQueued() }; return }
        if let q = queueHere.first(where: { host.turn($0.uid)?.reply.isEmpty == false }) { open(q) }
        else if queueHere.isEmpty, let why = unreadText { notify(why, error: true) }
        else { notify(queueHere.isEmpty ? "The queue is empty" : "None of the queue is on the page") }
    }

    private func go(uid: String, conv: String, hiddenPart: MarkPart, atReply: Bool = false) {
        guard let host, !uid.isEmpty else { return }
        let here = conversationIDs.contains(conv), hidden = store.isHidden(uid: uid, part: hiddenPart)
        if !here, let openElsewhere {
            closePanel()
            // A mark is kept under the session id it was made under; an older one of the conversation's ids is opened as the conversation.
            let id = host.conversations.first { $0.id == conv || $0.ids.contains(conv) }?.id ?? conv
            if !openElsewhere(id, uid, hidden) { notify("That conversation cannot be opened from here.", error: true) }
            return
        }
        if !showHidden, hidden { setShowHidden(true) }
        closePanel()
        if !here { host.show(session: conv, message: uid) }
        else if atReply { host.goToReply(uid) }
        else { host.go(to: uid) }
    }
}
