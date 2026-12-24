// The answer sheet's state and rules in motion (slice D4, ROADMAP N138): which sheet is open, the picks, "Write my own" boxes, Fill recommended, Clear, Copy,
// and Send through D1's sender after D1's gate. The view draws it and calls it for every change. It reads the conversation's `sheets` entry of the index and its
// `a/` object through the reader's source, takes in a rebuild (a new stamp) with the picks kept, and keeps the picks in a `DraftStore` of its own under the page's
// `tr-q:<session>:<time>` (not the bar's: see `picksStore`). Nothing is asked of the sender while there is none (the writes setting is off) or the gate refuses, never for
// an empty line, never twice at once, and the same text for the same sheet is never sent twice (`SendOnce`). A send is made once: one that did not go keeps the
// picks and turns Send back on; one that may have gone is named, keeps the picks, and keeps Send off for exactly that text. Nothing here logs a line.
//
// Another machine's sheet (multi-machine slice X2, part D) is read from that machine only and sends to that conversation only, with part B's far send and its
// kept send ids. The machine and the session are the list's, never the sheet file's, and they are fixed when Send is pressed. It has no other way out.
import SwiftUI
import Combine

/// What the sheet needs of the reader that shows it: the files, the bar (its sender, gate, drafts and clock), the conversation on screen and the pasteboard.
@MainActor public protocol AnswerSheetHost: AnyObject {
    var sheetSource: ReaderSource { get }
    /// The message bar, whose sender, gate and drafts the sheet sends and keeps with; nil where a reader has no bar (a Watch column): the sheet then reads and copies.
    var sheetBar: MessageBarModel? { get }
    var sheetEntry: LiveIndex.Entry? { get }
    func copyToPasteboard(_ text: String)
}

@MainActor public final class AnswerSheetModel: ObservableObject {
    public enum Phase: Equatable {
        case closed
        case loading
        case ready
        /// The conversation has no such sheet (its reply left the conversation, or no reply of it asks): the words say which.
        case missing(String)
        case failed(String)
    }

    /// What the dock says about the last send, as the page's `link.result`.
    public struct Notice: Equatable {
        public let ok: Bool
        public let text: String
    }

    /// The row above the cards that says what the session already holds, as the page's `.sent`.
    public struct SentBanner: Equatable {
        public let text: String
        public let line: String
        public let canReopen: Bool
    }

    public weak var host: AnswerSheetHost?

    @Published public private(set) var phase: Phase = .closed
    /// The conversation's sheets, newest first.
    @Published public private(set) var sheets: [AnswerSheet] = []
    /// The open sheet's id, and the sheet.
    @Published public private(set) var openID: String?
    @Published public private(set) var current: AnswerSheet?
    /// The open sheet's picks, by card key (already cleaned).
    @Published public private(set) var picks: [String: String] = [:]
    /// The sheets opened again after they were answered ("Answer again"), by store key.
    @Published public private(set) var reopenedKeys: Set<String> = []
    /// "Write my own" boxes that are open, and the words in them as typed (the stored pick is the cleaned copy).
    @Published public private(set) var ownOpen: Set<String> = []
    @Published private var rawOwn: [String: String] = [:]
    @Published public private(set) var result: Notice?
    /// The sheet `result` is about, so it is not said under another one.
    private var resultSheet: String?
    /// The "Original reply" panel is open, and the "What this is about" sections the person opened (kept across sheets, as the page keeps them for the tab).
    @Published public var replyOpen = false
    @Published public var contextOpen: Set<String> = []
    @Published public private(set) var copied: Bool?
    @Published private var once = SendOnce()

    private var conversation: String?
    /// The list entry of the conversation the sheet was opened for: its machine and id are where its answers go.
    private var entry: LiveIndex.Entry?
    /// The copy on screen is one the reader's node kept from before.
    @Published public private(set) var isKeptCopy = false
    private var indexSheets: [String: LiveIndex.SheetEntry] = [:]
    private var loadedStamp: String?
    /// The stamp a rebuild is being read at: a slow read of another machine's sheet is not started again at every look.
    private var readingStamp: String?
    private var generation = 0
    private var loading: Task<Void, Never>?
    private var pointerText = ""
    private var resultHandle: Int?
    private var copyHandle: Int?
    private let fallbackClock = SystemSendClock()
    private var barSubscription: AnyCancellable?
    private weak var watchedBar: MessageBarModel?
    /// Where the picks are kept: a store of their own, apart from the bar's drafts (a sheet's picks stay for a week and the bar's store keeps 50 entries, so sharing
    /// it would push an unsent message out). Memory until the app gives it a place (`useStorage`).
    private(set) var picksStore: DraftStore
    private let now: () -> Double

    public init(storage: DraftStorage = MemoryDraftStorage(), now: @escaping () -> Double = { Date().timeIntervalSince1970 }) {
        self.now = now
        picksStore = DraftStore(storage: storage, now: now)
    }

    /// The app (or the iPhone app) keeps the picks in its preferences (`SheetPickStorage`). Picks already made are not carried over, so this is for the start.
    public func useStorage(_ storage: DraftStorage) { picksStore = DraftStore(storage: storage, now: now) }

    // MARK: Collaborators

    private var bar: MessageBarModel? { host?.sheetBar }
    private var clock: SendClock { bar?.clock ?? fallbackClock }

    /// The dock draws Send from the bar's own state (its sender, its gate's answer, a request in flight) and from the hold it shares with the other bars
    /// (`tick` turns with each of its events): a change there redraws the sheet. The bar can be another one
    /// later (a check gives its own), so this looks again each time the sheet opens or the reader's index is read.
    private func watchBar() {
        let bar = host?.sheetBar
        guard bar !== watchedBar else { return }
        watchedBar = bar
        barSubscription = nil
        guard let bar else { return }
        barSubscription = Publishers.Merge4(bar.$sender.dropFirst().map { _ in () }, bar.$readiness.dropFirst().map { _ in () },
                                            bar.$flight.dropFirst().map { _ in () }, bar.$tick.dropFirst().map { _ in () })
            .sink { [weak self] in self?.objectWillChange.send() }
    }

    public var isOpen: Bool { phase != .closed }

    // MARK: Opening and closing

    /// Opens the sheet with this id (`<8 characters of the session>:<epoch>`, what a reply's link carries) of the conversation on screen.
    public func open(_ id: String) {
        guard let host, let e = host.sheetEntry else { return }
        watchBar()
        let sameConversation = conversation == e.id && entry?.machine == e.machine && !sheets.isEmpty
        conversation = e.id; entry = e
        openID = id
        result = nil; ownOpen = []; rawOwn = [:]
        generation += 1
        readingStamp = nil  // the read that stamp was for is dropped now
        // The sheets already read for this conversation are good while the index still names the stamp they were read at.
        if sameConversation, let found = find(id), indexSheets[e.id]?.stamp == loadedStamp { show(found); phase = .ready; return }
        if sameConversation, let found = find(id) { show(found); phase = .ready } else { current = nil; phase = .loading }
        let gen = generation
        loading = Task { await self.load(gen) }
    }

    /// The conversation's newest sheet (the header's "Answer sheet" link, which names none).
    public func openNewest() { open("") }

    /// Closes the sheet. The picks stay in the draft store; what a send recorded stays for the next time it opens.
    public func close() {
        guard phase != .closed else { return }
        generation += 1
        loading?.cancel(); loading = nil
        phase = .closed
        openID = nil; current = nil; sheets = []; conversation = nil; entry = nil; loadedStamp = nil; readingStamp = nil; isKeptCopy = false
        picks = [:]; ownOpen = []; rawOwn = [:]; result = nil; replyOpen = false
        cancelTimers()
    }

    /// The conversation on screen changed. A sheet of another machine stays only while the screen shows that machine's conversation with that id (a `/clear`
    /// there gives a new one), and a sheet of this Mac closes when its conversation is on another machine now.
    func noteEntry(_ now: LiveIndex.Entry?) {
        guard phase != .closed, let was = entry else { return }
        if let machine = was.machine { if now?.machine == machine && now?.id == was.id { return } }
        else if now?.machine == nil { return }
        close()
    }

    /// Where a conversation's sheet is read from: another machine's only from its own `m/<machine>/a/<id>.json`, this Mac's never from under `m/`.
    static func isPlace(_ object: String, of e: LiveIndex.Entry) -> Bool {
        if let machine = e.machine { return object == "m/\(machine)/a/\(e.id).json" }
        return !object.hasPrefix("m/")
    }

    /// Another of the conversation's sheets (the picker).
    public func select(_ id: String) {
        guard let found = find(id) else { return }
        openID = id
        result = nil; ownOpen = []; rawOwn = [:]
        show(found)
    }

    /// The sheet could not be read: try again.
    public func retry() { if let id = openID { open(id) } }

    /// For a test: waits for the read that `open` started.
    func opened() async { await loading?.value }

    private func find(_ id: String) -> AnswerSheet? {
        if let q = sheets.first(where: { $0.id == id }) { return q }
        // The id rounds the time as the page does; a builder that rounds a half the other way names a second more or less.
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let epoch = Int(parts[1]) else { return nil }
        return sheets.first { $0.session.hasPrefix(parts[0]) && parts[0].count == min(8, $0.session.count) && abs(AnswerSheet.jsRound($0.at) - epoch) <= 1 }
    }

    /// Makes a sheet the open one: its picks come from the draft store, and what only that sheet's moment needs is worked out once.
    private func show(_ q: AnswerSheet) {
        openID = q.id
        current = q
        picks = Self.decodePicks(picksStore.draft(Self.draftKey(q))?.text ?? "")
        pointerText = SheetRules.pointer(q, now: Date(clockTime: clock.now()))
    }

    // MARK: Reading the files

    /// The reader's index was read again: a sheet that is open takes in a newer object, at once and with its picks kept.
    func noteIndex(_ index: LiveIndex) {
        indexSheets = index.sheets
        // The page draws Send again on every pane poll: the agent's state is not published by anything here, so the index poll is the beat that redraws it.
        if phase != .closed { watchBar(); objectWillChange.send() }
        guard phase != .closed, phase != .loading, let c = conversation else { return }
        let stamp = index.sheets[c]?.stamp
        // A copy the reader's node kept can carry the stamp of its machine's newest list: it is read again while that machine answers, as the page does.
        let again = isKeptCopy && FarRules.isUp(entry?.machine, in: index.machines)
        guard stamp != loadedStamp || again, stamp == nil || stamp != readingStamp else { return }
        readingStamp = stamp
        generation += 1
        let gen = generation
        loading = Task { await self.load(gen) }
    }

    private func load(_ gen: Int) async {
        guard let host, let c = conversation, let of = entry, openID != nil else { return }
        defer { if gen == generation { readingStamp = nil } }
        let source = host.sheetSource
        var listed = indexSheets[c]
        if listed.map({ !Self.isPlace($0.object, of: of) }) ?? true {
            // No index has been read since the sheet was asked for (a fixture, a test), or the one held is from before the conversation moved: read it now.
            if let index = try? await source.index() { indexSheets = index.sheets; listed = index.sheets[c] }
        }
        guard gen == generation, phase != .closed else { return }
        guard let listed else {
            sheets = []; current = nil; loadedStamp = nil
            phase = .missing(of.machine.map { "\(machineName($0)) lists no answer sheet for this conversation. If its copy of the node is older than this one, copy it again." }
                             ?? "This conversation has no answer sheet: no reply of it asks for keyed answers.")
            return
        }
        guard Self.isPlace(listed.object, of: of) else {
            sheets = []; current = nil; loadedStamp = nil
            phase = .missing("The list names this conversation's answer sheet in another place, so it is not opened.")
            return
        }
        let loaded: [AnswerSheet]
        let kept: Bool
        do {
            let read = try await source.object(noting: listed.object)
            let data = read.data
            kept = read.keptCopy
            loaded = try await Task.detached(priority: .userInitiated) { try AnswerSheet.decodeAll(data) }.value
        } catch {
            guard gen == generation, phase != .closed else { return }
            // A sheet already on screen stays; the next index with a new stamp reads again.
            if current == nil { phase = .failed(unreadWords(of, error)) }
            return
        }
        guard gen == generation, phase != .closed, let id = openID else { return }   // the sheet that is open now: the picker may have moved on while this was read
        loadedStamp = listed.stamp
        isKeptCopy = kept
        // Another machine's answers go to the conversation the sheet was read for, on that machine, whatever the file says.
        sheets = loaded.map { q in
            guard let machine = of.machine else { return q }
            var q = q; q.machine = machine; q.session = of.id
            return q
        }.sorted { ($0.at, $0.id) > ($1.at, $1.id) }
        guard let found = id.isEmpty ? sheets.first : find(id) else {
            current = nil
            phase = .missing("This answer sheet is not in its conversation's copy any more.")
            return
        }
        // A rebuild of the sheet on screen keeps what is in the boxes and the picks.
        if current?.storeKey == found.storeKey { current = found; pointerText = SheetRules.pointer(found, now: Date(clockTime: clock.now())); openID = found.id } else { show(found) }
        phase = .ready
    }

    private func machineName(_ machine: String) -> String { FarRules.label(of: machine, in: bar?.machines ?? []) }

    private func unreadWords(_ of: LiveIndex.Entry, _ error: Error) -> String {
        if let machine = of.machine, let why = FarRules.trouble(machine, in: bar?.machines ?? []) { return "\(why). The answer sheet cannot be read until it answers." }
        return "The answer sheet could not be read (\(error is AnswerSheet.DecodeError ? "not an answer sheet file" : ReaderModel.describe(error)))."
    }

    // MARK: What the sheet knows

    private var reopened: Bool { current.map { reopenedKeys.contains($0.storeKey) } ?? false }

    /// What the session already holds for this sheet (empty after "Answer again").
    public var sent: [String: String] { current.map { SheetRules.sentOf($0, reopened: reopened) } ?? [:] }

    public var openCards: [AnswerCard] { current.map { SheetRules.openCards($0, reopened: reopened) } ?? [] }
    /// Every card is answered in the session: nothing is left to send, and the dock goes.
    public var isFinished: Bool { current.map { SheetRules.isAnswered($0, reopened: reopened) } ?? false }

    /// The line Send types, exactly (pointer, answers); empty with nothing picked.
    public var message: String {
        guard let q = current else { return "" }
        return keptTry(q)?.text ?? SheetRules.messageOf(q, picks, pointer: pointerText, reopened: reopened)
    }
    /// The part of it before the answers, for the dock to dim.
    public var pointer: String {
        let line = message, answers = answers
        if line.isEmpty { return "" }
        return line.hasSuffix(answers) ? String(line.dropLast(answers.count)) : pointerText
    }

    /// What a sheet's kept send is found by: the sheet (its machine, its conversation and the reply's time) and the answers. None of it is worded, so it
    /// stays when the line's opening reads another way: on a later day, in another time zone, or after that machine compacted the session.
    private func sheetKey(_ q: AnswerSheet) -> String { "\(q.storeKey)\n\(SheetRules.answerLine(q, picks, reopened: reopened))" }

    /// A try of these answers to another machine's conversation that may be in the far pane. Its words go again as they went, under its id.
    private func keptTry(_ q: AnswerSheet) -> KeptSends.Entry? {
        guard q.machine != nil, let bar else { return nil }
        return bar.hold.keptSends(in: bar.drafts.storage).find(sheet: sheetKey(q))
    }
    public var answers: String { current.map { SheetRules.answerLine($0, picks, reopened: reopened) } ?? "" }
    public var countText: String { current.map { SheetRules.countText($0, picks, reopened: reopened) } ?? "" }

    /// The cards "Fill recommended" would fill, and what the button's help says.
    public var fillKeys: [String] { current.map { SheetRules.fillPlan($0, picks, reopened: reopened).map(\.key) } ?? [] }
    public var fillHelp: String {
        let keys = fillKeys
        return keys.isEmpty ? "No open card with a recommended choice is left to fill" : "Fill \(SheetRules.listKeys(keys)) with the recommended choice"
    }

    /// Whose sheet it is: the agent's name, after its machine's when that is not this Mac.
    private func who(_ q: AnswerSheet) -> String {
        let pane = entry?.pane ?? String(q.session.prefix(8))
        return q.machine.map { "\(machineName($0)) \u{00B7} \(pane)" } ?? pane
    }

    /// The line under the title: the agent's name and when the reply was asked.
    public var meta: String {
        guard let q = current else { return "" }
        return "\(who(q)) \u{00B7} asked \(BarPointer.when(q.at))" + (isKeptCopy ? " \u{00B7} a kept copy" : "")
    }

    /// One line of the picker: the agent, when it was asked, and how many cards are open.
    public func choiceLabel(_ q: AnswerSheet) -> String {
        let open = SheetRules.openCards(q, reopened: reopenedKeys.contains(q.storeKey)).count
        return "\(who(q)) \u{00B7} \(BarPointer.when(q.at)) \u{00B7} \(open > 0 ? "\(open) open" : "answered")"
    }

    public var banner: SentBanner? {
        guard let q = current, !q.sent.isEmpty else { return nil }
        let order = q.cards.map(\.key) + q.sent.keys.filter { k in !q.cards.contains { $0.key == k } }.sorted()
        var seen = Set<String>()
        let line = order.filter { q.sent[$0] != nil && seen.insert($0).inserted }.map { "\($0)=\(q.sent[$0] ?? "")" }.joined(separator: ";")
        let when = q.sentAt.map { " " + BarPointer.when($0) } ?? ""
        let head = reopened ? "You answered this\(when): " : SheetRules.isAnswered(q, reopened: false) ? "Answered\(when): " : "Part answered\(when): "
        return SentBanner(text: head, line: line, canReopen: !reopened && !SheetRules.settledKeys(q, reopened: false).isEmpty)
    }

    // MARK: A card

    public func isSent(_ card: AnswerCard) -> Bool { sent[card.key] != nil }

    /// What a card shows picked: what the session holds when it holds an answer, else the draft.
    public func shown(_ card: AnswerCard) -> String? {
        if isSent(card) { return current?.sent[card.key] }
        let v = picks[card.key]
        return (v ?? "").isEmpty ? nil : v
    }

    public func isAnswered(_ card: AnswerCard) -> Bool { isSent(card) || !(picks[card.key] ?? "").isEmpty }

    /// An answer that is none of the choices (`custom`).
    public func isCustom(_ card: AnswerCard) -> Bool { shown(card).map { v in !card.options.contains { $0.value == v } } ?? false }

    /// "Write my own": its button is shown (not on a card the session answered with a choice), its box is open, and what is in it.
    public func showsOwnButton(_ card: AnswerCard) -> Bool { !isSent(card) || isCustom(card) }
    public func ownBoxOpen(_ card: AnswerCard) -> Bool { isCustom(card) || (ownOpen.contains(card.key) && !isSent(card)) }
    public func ownText(_ card: AnswerCard) -> String { isSent(card) ? (current?.sent[card.key] ?? "") : (rawOwn[card.key] ?? picks[card.key] ?? "") }

    public func missingDependencies(_ card: AnswerCard) -> [String] { SheetRules.missingDependencies(card, picks: picks, sent: sent) }

    /// The choices that carry a note of their own (the recommended one is already said above the choices).
    public func notes(_ card: AnswerCard) -> [SheetOption] { isSent(card) ? [] : card.options.filter { !$0.note.isEmpty && $0.note != card.recommended } }

    public struct CorrectionRow: Equatable, Identifiable {
        public let key: String
        public let resolved: ResolvedCall?
        public let readOnly: Bool
        public var id: String { key }
    }

    /// The correction cards: one shows once it was sent too when every card is answered, and is not changeable then.
    public var corrections: [CorrectionRow] {
        guard let q = current else { return [] }
        let finished = isFinished
        return q.corrections.filter { !finished || sent[$0] != nil }.map { k in CorrectionRow(key: k, resolved: q.resolved.first { $0.key == k }, readOnly: finished) }
    }

    /// The words in a correction's box: what was sent when every card is answered, else what is typed.
    public func correctionValue(_ key: String) -> String { isFinished ? (current?.sent[key] ?? "") : (rawOwn[key] ?? picks[key] ?? "") }

    // MARK: Picking

    /// A card the session answered cannot be changed until "Answer again", and a correction not once every card is answered.
    private func isLocked(_ key: String) -> Bool {
        guard let q = current else { return true }
        return q.cards.contains { $0.key == key } ? sent[key] != nil : isFinished
    }

    /// Picks a choice, or takes the pick back when it is the one that is picked.
    public func pick(_ key: String, _ value: String) {
        guard current != nil, !isLocked(key) else { return }
        setAnswer(key, picks[key] == value ? "" : value)
        ownOpen.remove(key); rawOwn[key] = nil
    }

    /// "Write my own": opens its box.
    public func openOwn(_ key: String) {
        guard current != nil, !isLocked(key) else { return }
        ownOpen.insert(key)
    }

    /// The words in a "Write my own" box or a correction's box changed: the pick is the cleaned copy, empty when there is nothing in them.
    public func setOwn(_ key: String, _ raw: String) {
        guard current != nil, !isLocked(key) else { return }
        // Someone is typing in this box: it stays open, whether its words came back from a draft or became one of the choices.
        ownOpen.insert(key)
        rawOwn[key] = raw
        setAnswer(key, raw)
    }

    private func setAnswer(_ key: String, _ value: String) {
        let cleaned = SheetRules.clean(value)
        if !value.isEmpty, !cleaned.isEmpty { picks[key] = cleaned } else { picks[key] = nil }
        result = nil
        persist()
    }

    /// "Fill recommended": the open cards with no answer yet whose choices name a recommended one.
    public func fill() {
        guard let q = current else { return }
        for f in SheetRules.fillPlan(q, picks, reopened: reopened) {
            let cleaned = SheetRules.clean(f.value)
            if !cleaned.isEmpty { picks[f.key] = cleaned }
            ownOpen.remove(f.key); rawOwn[f.key] = nil
        }
        result = nil
        persist()
    }

    /// Clear: every pick, the corrections too.
    public func clear() {
        guard current != nil else { return }
        picks = [:]; ownOpen = []; rawOwn = [:]
        result = nil
        persist()
    }

    /// "Answer again": the cards the session answered open for new answers, until the sheet is closed with the app.
    public func answerAgain() {
        guard let q = current, banner?.canReopen == true else { return }
        reopenedKeys.insert(q.storeKey)
        result = nil
    }

    // MARK: The picks in the draft store

    static func draftKey(_ q: AnswerSheet) -> String { q.storeKey }

    static func encodePicks(_ picks: [String: String]) -> String {
        guard !picks.isEmpty, let data = try? JSONSerialization.data(withJSONObject: picks, options: [.sortedKeys]), let s = String(data: data, encoding: .utf8) else { return "" }
        return s
    }

    static func decodePicks(_ text: String) -> [String: String] {
        guard !text.isEmpty, let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return [:] }
        return o.compactMapValues { $0 as? String }.filter { !$0.value.isEmpty }
    }

    private func persist() {
        guard let q = current else { return }
        picksStore.put(Self.draftKey(q), Draft(text: Self.encodePicks(picks), sid: q.session))
    }

    // MARK: Copy

    /// Copy puts the exact line on the pasteboard.
    public func copy() {
        let text = message
        guard !text.isEmpty, let host else { return }
        host.copyToPasteboard(text)
        copied = true
        if let h = copyHandle { clock.cancel(h) }
        copyHandle = clock.after(1.5) { [weak self] in self?.copied = nil; self?.copyHandle = nil }
    }

    // MARK: Sending

    /// The time a send is shown by, as the page's `clock`.
    private func time() -> String { BarPointer.time(clock.now()) }

    /// Why Send is off for now, in the page's words, or nil. Copy works whatever this says.
    public var sendReason: String? {
        guard let bar else { return "This reader has no way to send, so Send is off. Copy still works." }
        if let machine = entry?.machine {
            if let why = farReason(machine, bar) { return why }
        } else {
            guard bar.sender != nil else { return WritesWords.controlOff }
            // A sheet of this Mac is not sent once the conversation on screen is another machine's.
            if host?.sheetEntry?.machine != nil { return Self.moved }
            if let e = host?.sheetEntry ?? entry, case .refused(let why) = bar.gate.readiness(for: e) { return why }
        }
        if bar.flight { return SendRefusal.words(code: "busy", message: "") }
        // One message of a conversation is on its way at a time, wherever it was sent from. The sheet's own shows as Sending.
        if !once.busy, bar.hold.send(in: conversationIDs) != nil { return MessageBarModel.anotherOnItsWay }
        return nil
    }

    static let moved = "The conversation on screen is not this sheet's any more, so Send is off. Copy still works."

    /// Why another machine's sheet cannot be sent now. The screen must still show the conversation the sheet was opened for, and the list must still name the
    /// sheet there; then the far message bar's own rules: the machine's state, then its pane as that machine last listed it. This Mac's Herdr is not asked.
    private func farReason(_ machine: String, _ bar: MessageBarModel) -> String? {
        guard bar.sender != nil else { return WritesWords.controlOff }
        guard bar.sender is FarReaderSending else { return "This reader has no way to send to another machine, so Send is off. Copy still works." }
        guard let was = entry, let now = host?.sheetEntry, now.machine == machine, now.id == was.id else { return Self.moved }
        guard indexSheets[was.id].map({ Self.isPlace($0.object, of: was) }) ?? false else {
            return "\(machineName(machine)) lists no answer sheet for this conversation now, so Send is off. Copy still works."
        }
        return FarRules.sendReason(machine, in: bar.machines) ?? FarRules.paneReason(now, machine: machine, in: bar.machines, askOpen: bar.permissionOpen())
    }

    /// Every id the sheet's conversation is known by, with the session its Send types into.
    private var conversationIDs: [String] {
        ((host?.sheetEntry ?? entry).map { [$0.id] + $0.ids } ?? []) + (current.map { [$0.session] } ?? [])
    }

    /// What a send is remembered by: the line it typed. Another machine's sheet goes by the answers alone, since a kept try may type the same answers under
    /// the pointer of another day.
    private var onceLine: String { current?.machine == nil ? message : answers }

    /// What Send last sent for exactly these answers, when it did: Send is off for them until an answer changes.
    var sentRecord: SendOnce.Record? { current.flatMap { once.sentFor($0.storeKey, onceLine) } }

    public var isSending: Bool { once.busy }
    public var canSend: Bool { current != nil && sendReason == nil && !once.busy && !message.isEmpty && sentRecord == nil }
    public var sendLabel: String { once.busy ? "Sending\u{2026}" : sentRecord?.word ?? "Send" }

    /// The line under the buttons: the result of the last send, else why Send is off, else what the sent answers stand for, else an earlier try with no answer,
    /// else where Send goes.
    public var why: (text: String, bad: Bool)? {
        if let r = result, resultSheet == nil || resultSheet == current?.storeKey { return (r.text, !r.ok) }
        if let reason = sendReason { return (reason, false) }
        if let r = sentRecord { return ("\(r.word) at \(r.at). \(r.word == Self.uncertainWord ? "Check the pane; change an answer to send again." : "Change an answer to send again.")", false) }
        if !once.busy, let q = current, keptTry(q) != nil { return (Self.earlierTry, true) }
        let name = (host?.sheetEntry ?? entry).map(SendNames.name(of:)) ?? ""
        if name.isEmpty { return nil }
        if let machine = entry?.machine { return ("Send goes straight to \(name) in Herdr on \(machineName(machine)).", false) }
        return ("Send goes straight to \(name) in Herdr.", false)
    }

    static let uncertainWord = "May have gone"
    static let earlierTry = "Not confirmed: an earlier try of these answers may have been sent. Send again cannot type them twice."

    /// Send: the exact line, to the sheet's session, once. Everything is decided before anything is awaited, so a second tap sends nothing.
    public func send() {
        guard let q = current else { return }
        // A tap on a Send that the bar's state turned off since it was drawn says why for a moment instead of doing nothing.
        if let reason = sendReason, !message.isEmpty, !once.busy, sentRecord == nil { setResult(ok: false, reason, clearAfter: 6); return }
        guard canSend, let bar, let sender = bar.sender else { return }
        let text = message, line = onceLine, key = q.storeKey
        guard once.begin(key, line) else { return }
        result = nil
        if let problem = SendRules.problem(text) { once.failed(); setResult(ok: false, problem.plain, clearAfter: nil); return }
        let session = q.session
        // No Undo window (the page's sheet has none), and the conversation's one place in the hold while the request runs, so no bar sends beside it.
        let hold = bar.hold
        let claim = hold.claim(HeldMessage(sid: session, message: OutgoingMessage(text: text, machine: q.machine), at: clock.now()), ids: conversationIDs,
                               name: (host?.sheetEntry ?? entry).map(SendNames.name(of:)) ?? "")
        // Another machine's sheet has this way out and no other: this Mac's route would type into a pane of this Mac. Where it goes and what it says are
        // fixed here, before anything is awaited.
        if let machine = q.machine {
            guard let far = sender as? FarReaderSending else { once.failed(); if let claim { hold.end(claim: claim) }; return }
            let kept = hold.keptSends(in: bar.drafts.storage)
            let had = keptTry(q), sheet = sheetKey(q)
            let out = FarSend(session: session, machine: machine, sendID: had?.sendID ?? FarSend.newID(), text: text)
            let name = machineName(machine)
            Task { [weak self] in
                let verdict = await kept.deliver(out, photos: [], retry: had != nil, machine: name, using: far, sheet: sheet)
                // The picks stay on the sheet, so its words are back: the message bar does not put them in its box after a restart.
                kept.returned(out.sendID)
                if let claim { hold.end(claim: claim) }  // whether or not the sheet is still here
                self?.finish(verdict, key: key, line: line, machine: name)
            }
            return
        }
        Task { [weak self] in
            let outcome = await sender.send(session: session, text: text, images: [])
            if let claim { hold.end(claim: claim) }  // whether or not the sheet is still here
            self?.finish(outcome, key: key, text: text)
        }
    }

    private func finish(_ outcome: SendOutcome, key: String, text: String) {
        switch outcome {
        case .sent(let info):
            if info.delivery == .notDelivered {
                once.failed()
                setResult(ok: false, "\(info.label) did not take those answers. Your picks are kept: check the pane before you send again.", clearAfter: nil, sheet: key)
            } else {
                let at = time()
                once.done(key, text, word: "Sent", at: at)
                setResult(ok: true, "Sent to \(info.label) at \(at).", clearAfter: 6, sheet: key)
            }
        case .refused(_, let message): once.failed(); setResult(ok: false, message, clearAfter: nil, sheet: key)
        case .notSent(let message): once.failed(); setResult(ok: false, message, clearAfter: nil, sheet: key)
        case .mayHaveRun(let message):
            once.done(key, text, word: Self.uncertainWord, at: time())
            setResult(ok: false, message, clearAfter: nil, sheet: key)
        }
    }

    /// What became of a send to another machine, in the far bar's words without the ones about its box.
    private func finish(_ verdict: FarVerdict, key: String, line: String, machine name: String) {
        switch verdict.bar {
        case .sent(let info, let note):
            let at = time()
            once.done(key, line, word: "Sent", at: at)
            setResult(ok: true, note ?? "Sent to \(info.label) on \(name) at \(at).", clearAfter: 6, sheet: key)
        case .back(let words, _):
            // A try that may have typed and whose id is done is not made again for these answers. One the agent never took is, as for a pane of this Mac.
            if verdict.fate == .settled && verdict.mayBeThere && !verdict.notTaken { once.done(key, line, word: Self.uncertainWord, at: time()) } else { once.failed() }
            setResult(ok: false, FarSendRules.apartFromBox(words), clearAfter: nil, sheet: key)
        }
    }

    private func setResult(ok: Bool, _ text: String, clearAfter: Double?, sheet: String? = nil) {
        if let h = resultHandle { clock.cancel(h); resultHandle = nil }
        let r = Notice(ok: ok, text: text)
        result = r
        resultSheet = sheet ?? current?.storeKey
        if let s = clearAfter { resultHandle = clock.after(s) { [weak self] in if self?.result == r { self?.result = nil }; self?.resultHandle = nil } }
    }

    public func dismissResult() { result = nil }

    private func cancelTimers() {
        if let h = resultHandle { clock.cancel(h); resultHandle = nil }
        if let h = copyHandle { clock.cancel(h); copyHandle = nil }
        copied = nil
    }
}

private extension Date {
    /// A moment on a send clock (seconds since the epoch).
    init(clockTime t: Double) { self.init(timeIntervalSince1970: t) }
}
