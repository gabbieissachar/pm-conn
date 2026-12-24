// One conversation in the native reader: opening it (decision NR9: the newest turns at once, every turn in the background, built
// turns taken from the build cache), following it live (a new turn is appended at the end: no jump while you read above it, and the
// end followed while you are at it), and going to a turn a pin names. The text itself is the controller's.
import SwiftUI
import Combine

/// What the writes switch builds when it turns on (slice Q1): a writer on the connection the reads use, and the bar's sender on that writer. The app and the phone host supply a
/// maker; a fixture launch's holds the stand-ins that send nothing.
public struct WritesKit {
    public let writer: ReaderWriter
    public let sender: ReaderSending
    /// Photos upload through the writer (slice D2), so the bar's uploader comes and goes with the switch.
    public let uploader: PhotoUploading?
    public init(writer: ReaderWriter, sender: ReaderSending, uploader: PhotoUploading? = nil) { self.writer = writer; self.sender = sender; self.uploader = uploader }
}

@MainActor public final class ReaderModel: ObservableObject {
    public enum Phase: Equatable {
        case idle
        case loading
        case ready
        /// The reader lists no conversation for the session (none yet, or not in its list).
        case missing
        case failed(String)
    }

    /// How the last open went, for the header and for checks. Times are seconds since the open began.
    public struct OpenStats: Equatable {
        public var firstPaint: Double?
        public var wholePaint: Double?
        public var cached = 0
        public var built = 0
        public var turns = 0
    }

    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var title = ""
    @Published public private(set) var turnCount = 0
    /// Every turn is in the text (false while the newest turns are shown and the rest is being built).
    @Published public private(set) var whole = true
    @Published public private(set) var stats = OpenStats()
    /// The turn a pin named was not found in this conversation.
    @Published public private(set) var pinMissed = false
    /// How many times this reader wrote the build cache (for a check that waits for the file).
    @Published public private(set) var cacheWrites = 0
    /// The reader's index as last read, every conversation it lists (set from each read in `open` and `pollOnce`): the header's picker and the
    /// links to other sessions read it.
    @Published public private(set) var conversations: [LiveIndex.Entry] = []
    /// The reader's list has been read at least once, so a wait is no longer for the server and an empty list is known to be empty.
    @Published public private(set) var indexRead = false
    /// What the column says instead of, or over, the text (`Text/NoticeWords.swift`).
    public var notice: ReaderNotice? { ReaderNotice.of(phase: phase, indexRead: indexRead, turns: turnCount, whole: whole) }
    /// The picker's one line when it has no rows: that nothing is listed once the list was read, and before that what the column says.
    public var pickerEmptyLine: String { indexRead ? NoticeWords.pickerEmpty : notice?.lines.first ?? NoticeWords.pickerEmpty }
    /// Whether a part of a turn is hidden (the turn's id and the part, `message` or `reply`): none is until a slice that hides turns sets it, and
    /// the jumps from one turn to the next read it.
    public var isHidden: (String, String) -> Bool = { _, _ in false }

    public let controller = ReaderController()
    public var source: ReaderSource
    /// The way to write through the reader's own routes (ROADMAP N132); nil while writes are off (a fixture launch and the iPhone app hold one that sends nothing). A feature asks this and shows its control disabled when it is nil.
    /// `setWrites` builds and drops it with the bar's sender, so the switch is live (slice Q1).
    @Published public var writer: ReaderWriter?
    /// How the writes switch builds a writer and a sender; nil where a model cannot turn writes on by itself (a Watch column follows the Reader column's bar).
    public var writesMaker: (() -> WritesKit?)?
    /// The writes switch changed because a person asked (the menu, Settings, the bar's Turn on): the app saves the setting and tells Settings. Not called for the launch's own first state.
    public var onWritesChanged: ((Bool) -> Void)?
    /// Whether the reader's bar holds a sender (a column's follows the Reader column's), for the badge: a model with a bar and no writer of its own still sends.
    @Published private(set) var barSends = false
    private var barSenderWatch: AnyCancellable?
    /// The reader can write: its writer or its bar's sender is there. What the header's badge calls `live` and `read-only`.
    public var canWrite: Bool { writer != nil || barSends }
    /// The badge's other two inputs (`ReaderBadge`): no read of the reader's index has answered yet, and `badgeOffline`.
    @Published public private(set) var connecting = true
    /// The badge says `offline`: the Synced line warns (`syncFailing`, the page's 8 s of failed reads), or a read failed before any read answered.
    public var badgeOffline: Bool { syncFailing || (connecting && header.failedSince != nil) }
    /// Where the built turns are kept. A reader without the marks keeps them in a folder of its own in the one it was given: its turns have no mark
    /// buttons, so they are not the turns of a reader with the marks.
    public let cacheDir: URL?
    /// The buttons each turn's text carries: every slice's, less the marks' in a reader without them, and less Sheet for another machine's conversation
    /// (the page's rule: a mark is kept here and Re-render builds this machine's pages only).
    var buttons: [TurnButton] { ReaderModel.turnButtons(withMarks: withMarks, far: entry?.machine != nil) }
    private let withMarks: Bool
    public var pollInterval: Double = 2
    /// How many of the newest turns paint first.
    public var newestCount = 40
    public private(set) var entry: LiveIndex.Entry? {
        didSet {
            if farMachine != entry?.machine { farMachine = entry?.machine }
            bar?.setConversation(entry); noteHeaderEntry(entry); search.conversationChanged(to: entry?.id); paintRuns()
            answerSheet.noteEntry(entry)  // X2: a sheet of another machine stays only while its own conversation is on screen
        }
    }
    /// The linked machine the conversation on screen lives on, nil for this machine's own. What acts there is in README "The native reader", *Other machines' conversations*.
    @Published public private(set) var farMachine: String?
    /// The next look reads the conversation on screen again though its stamp has not moved: its machine did not answer meanwhile, or what
    /// was read was a copy the node kept from before, so what is on screen may be behind it.
    private var farReadWhileAway = false
    public private(set) var session: String?
    /// Called after a live update is applied: how many turns were new or changed, and whether the end was followed.
    public var onLiveApplied: ((Int, Bool) -> Void)?
    /// A click on a file path in a reply (the app opens it in the Editor after checking it); none on a device with no Editor.
    public var onOpenFile: ((String) -> Void)? { didSet { controller.onOpenFile = onOpenFile == nil ? nil : { [weak self] path in self?.openPath(inText: path) } } }

    // MARK: The step sheet

    /// Which step's sheet is open: the turn, the step, and the two "show all" buttons.
    public struct StepSheetState: Equatable {
        public var uid: String
        public var index: Int
        public var allDiff = false
        public var allOutput = false
    }
    @Published public private(set) var sheet: StepSheetState?
    /// The conversation's step outputs as fetched for the sheet (the conversation on screen only).
    @Published public private(set) var stepOutputs: StepOutputs = .idle
    /// Format: the command laid out one statement per line. Kept while the app runs (the page keeps it in the browser's storage).
    @Published public var stepFormat = false
    private var outputsConversation: String?
    private var outputsStamp: String?
    private var outputsTask: Task<Void, Never>?

    /// What the sheet shows now, worked out from the turn's data and what has been fetched.
    public var sheetContent: StepSheetContent? {
        guard let s = sheet, let t = turnsByUID[s.uid] else { return nil }
        return StepSheetLogic.make(turn: t, index: s.index, formatted: stepFormat, allDiff: s.allDiff, allOutput: s.allOutput, outputs: stepOutputs)
    }

    /// The decoded turns of the conversation on screen, by id: a fold that opens builds its turn again from them. Dropped with the conversation.
    private var turnsByUID: [String: Turn] = [:]
    /// What a reader has unfolded, by conversation and turn id (`reply`, `run:3`, `run:3:all`, `note:1`, `earlier`): kept across a live update, a
    /// reload and a switch away and back, so a live turn never folds again what was opened. With an `OpenStateStore` it is also kept between
    /// launches (read once at a conversation's first open, written at most once a second after a change).
    private var openByConversation: [String: [String: Set<String>]] = [:]
    /// The turns with parts open in each conversation, the one changed longest ago first (what the store keeps the newest 200 of).
    private var openOrder: [String: [String]] = [:]
    private let openStore: OpenStateStore?
    private var loadedOpen: Set<String> = []
    private var openDirty: Set<String> = []
    private var openSaveTask: Task<Void, Never>?
    /// How long after a change the store is written (a change within it is part of the same write).
    public var openSaveDelay: Double = 1
    /// What is open in the conversation on screen, by turn id: the folds, and the per-turn keys of every registered key provider (a slice's own
    /// state, such as a pin or a task mark, that its buttons' labels read). With no provider registered, only the folds.
    public var open: [String: Set<String>] {
        guard let id = entry?.id, let foldKey = entry?.cacheKey else { return [:] }
        var out = openByConversation[foldKey] ?? [:]
        for provider in keyProviders { for (uid, keys) in provider(id) where !keys.isEmpty { out[uid, default: []].formUnion(keys) } }
        // Q6: while the wake-ups are shown, each one that is folded is built as its line and card; the key is no fold the reader opened, so it is never kept.
        if showWakes { for (uid, t) in turnsByUID where t.folded && t.source == "wake" { out[uid, default: []].insert("wakes") } }
        return out
    }

    // MARK: Seams for the slices (slice P0)

    /// A source of per-turn keys: given a conversation's id, the keys by turn id that the turns' text is built with (`pinned:*`, `hidden:*`,
    /// `queued:*`, `task:*`). A turn with any key is built fresh and never cached, as one with a fold open.
    public typealias KeyProvider = (String) -> [String: Set<String>]
    private var keyProviders: [KeyProvider] = []
    public func register(keyProvider: @escaping KeyProvider) { keyProviders.append(keyProvider) }

    /// What a click on a per-turn button does, by the button's name (`TurnButtons`). A click on a name nobody registered does nothing.
    public typealias TurnActionHandler = @MainActor (TurnAction) -> Void
    private var turnHandlers: [String: TurnActionHandler] = [:]
    public func register(turnAction name: String, _ handler: @escaping TurnActionHandler) { turnHandlers[name] = handler }

    // MARK: Slice properties
    // One stored property per slice, one line each, in the slice map's order. A slice adds its lines inside this block.

    /// C2 (`ReaderModel+Navigation.swift`): the header's navigation state (the counts, the note that shows for a moment, the stars, a star request
    /// that is out); whether the header has a conversation picker and a star (a Watch column has neither: its conversation is chosen in the Watch bar
    /// and its model has no writer); the agent's state word for a conversation the picker lists (the app sets it; the iPhone app has none).
    @Published var navigation = ReaderNavigation()
    @Published public var hasPicker = true { didSet { paintRuns() } }
    /// The header says a line for each linked machine. Off where the window already says them (Conn's title bar).
    @Published public var showsMachineLines = true
    /// A reply landed while the window was away from the end (`NewReplyRules`).
    @Published public internal(set) var newReply = false
    public var statusText: (LiveIndex.Entry) -> String? = { _ in nil }
    let navigationWork = NavigationWork()

    /// C3: pins, hidden parts and the read-later queue (`Marks/`).
    public let marks = MarksModel()

    /// Q5 part B (`ReaderModel+Search.swift`, `SearchModel.swift`): the search panel's state, and the conversations it may look in. Its `host` is this model, set in `setUpSearch()`.
    public let search = SearchModel()

    /// D4 (`ReaderModel+Sheet.swift`): the answer sheet's state. Its `host` is this model, set in `setUpAnswerSheet()`.
    public let answerSheet = AnswerSheetModel()

    /// C5: a click on a link to another session (the conversation's id): the app shows that conversation (the Mac in the Reader column, the iPhone app in
    /// its list). With none set no session link is drawn (`sessionIndex()`).
    public var onOpenSession: ((String) -> Void)? { didSet { if (oldValue == nil) != (onOpenSession == nil) { refreshSessionRefs() } } }
    /// E2: a Cmd-click on a link to another session (a Watch column): the app leaves its columns for the Reader column on that conversation. With none set a
    /// Cmd-click is a plain click. `commandHeld` says whether Cmd is down at the click (the Mac reads the current event; a check replaces it).
    public var onOpenSessionInReader: ((String) -> Void)?
    public var commandHeld: () -> Bool = ReaderModel.systemCommandHeld
    /// C5: copy on select (Mac): the toggle, the wait and the note; the app keeps the toggle in its preferences (`onEnabledChanged`).
    public let copyOnSelect = CopyOnSelect()

    /// D1: the message bar's state (`Send/MessageBarModel.swift`); nil where a reader has no bar, and the bar is not drawn (a Watch column's bar is drawn by the column, outside its cover, slice E2).
    @Published public var bar: MessageBarModel? { didSet { if let bar { wirePermissions(bar); wireDictation(bar) }; bar?.machines = machines; bar?.setConversation(entry); watchBar(); watchBarSender(); paintRuns() } }
    /// The bar's changes, which move the faded copies at the end of the text (ROADMAP N174, `ReaderModel+Pending.swift`).
    var barWatch: AnyCancellable?
    /// The conversation whose turns are in the text now: a faded copy is laid under its own conversation and no other.
    var textConversation: String?
    /// The bar changed: the badge and the permission cards follow its sender (a column's follows the Reader column's; with none, a held answer is taken back), and its Turn on button turns this reader's writes on unless the app set another.
    private func watchBarSender() {
        barSenderWatch = bar?.$sender.sink { [weak self] sender in
            guard let self, self.barSends != (sender != nil) else { return }
            self.barSends = sender != nil
            if sender == nil { self.permissions.undo() }
            self.permissionsChanged()
        }
        if let b = bar, b.onTurnOn == nil { b.onTurnOn = { [weak self] in self?.setWrites(true) } }
    }

    /// The decoded turn a button or a pointer names, for the conversation on screen.
    func turn(_ uid: String) -> Turn? { turnsByUID[uid] }

    /// Q9 (`Sheet/SheetFixModel.swift`): the marked replies and the Sheet button's panel.
    public let sheetFix = SheetFixModel()

    // D5 (documents): what opens an HTML page or a picture.
    public var onOpenExternal: ((String, DocKind) -> Void)?

    // Q11 (`ReaderModel+Permissions.swift`): the permission asks, and the cards drawn on the turns now, by turn id.
    public let permissions = PermissionsModel()
    var drawnCards: [String: PermissionPlacedCards] = [:]

    // Q10 (the Documents view; `ReaderModel+Documents.swift`): the files listed, the view's and the folder's state, the file on screen with its own text
    // view and headings, the machines the index names, and the choices the app keeps.
    @Published public internal(set) var documentList = DocumentList()
    @Published public var documentsView = DocumentsState()
    @Published public internal(set) var folderView = FolderState()
    @Published public internal(set) var documentContent: DocumentContent = .empty
    @Published var documentHeadings: [DocRender.Heading] = []
    @Published var documentHeading: Int?
    @Published public internal(set) var machines: [MachineStatus] = []
    public let documentController = ReaderController()
    public var documentsChoice = DocumentsChoice() { didSet { watchDocumentsChoice() } }
    let documentWork = DocumentWork()

    // Q4 (`ReaderModel+Header.swift`): the open header's state; the chevron's choice; Follow Herdr, which the app sets and changes (nil: no such switch);
    // the reader's own page and what opens one of its addresses, for the tabs that link to it.
    @Published var header = ReaderHeaderState()
    public var headerChoice = HeaderChoice()
    @Published public var follows: Bool?
    public var onSetFollows: ((Bool) -> Void)?
    public var readerPage: URL?
    public var onOpenPage: ((URL) -> Void)?

    /// Q6 (`ReaderModel+Wakes.swift`): the wake-ups that added nothing are drawn in full (the page's `state.showWakes`: the key `w` and the Wake-ups pill). Kept for this reader while it
    /// runs, not between launches, as on the page.
    @Published public internal(set) var showWakes = false
    var rebuildTask: Task<Void, Never>?

    /// Row 83 (`ReaderModel+Runs.swift`): the config folder of each session with a live pane, as `state` last listed them; nil until it answered.
    var paneFolders: [String: String]? { didSet { paintRuns() } }
    var readingPanes = false

    // MARK: Slice setup
    // One line per slice, in the same order, in `setUpSlices()` (called at the end of `init`).
    private func setUpSlices() {
        setUpNavigation()  // C2
        marks.attach(self, on: withMarks)
        setUpLinks()  // C5
        registerBarActions()
        setUpDocuments()  // Q10
        setUpAnswerSheet()  // D4 (the `sheet` button of slice C4)
        sheetFix.attach(self, on: withMarks)  // Q9
        setUpPermissions()  // Q11
        setUpWakes()  // Q6
        setUpSearch()  // Q5 part B
    }

    /// For a test: runs between the end of a background build and the moment its text is put in place, where a click can arrive.
    var afterBuild: (@MainActor () async -> Void)?

    /// The newest turns are on screen and the read of the whole conversation failed: nothing more of it is on the way.
    @Published private(set) var wholeReadFailed = false
    var loadingEarlier: Bool { phase == .ready && !whole && !wholeReadFailed }
    var earlierFailedLine: String? { phase == .ready && wholeReadFailed ? "Earlier turns could not be loaded. Sync tries again." : nil }

    var generation = 0
    private var openTask: Task<Void, Never>?
    /// The read of the whole object runs off the main thread, out of `openTask`'s reach: it is cancelled with it, so that leaving a
    /// conversation of a machine that fell silent frees its connection.
    private var wholeTask: Task<LiveConversation, Error>?
    private var pollTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var visible = false
    private var pendingMessage: String?
    private var openStart = Date()

    /// Where a reader with or without the marks keeps its built turns in the cache folder it is given, and the buttons they carry: the warmer
    /// builds the same.
    nonisolated static func cacheFolder(in dir: URL, withMarks: Bool) -> URL { withMarks ? dir : dir.appendingPathComponent("without-marks", isDirectory: true) }
    nonisolated static func turnButtons(withMarks: Bool, far: Bool = false) -> [TurnButton] {
        let without = (withMarks ? [] : MarkButtons.names) + (withMarks && !far ? [] : [SheetFix.action])
        return without.isEmpty ? TurnButtons.all : TurnButtons.all.filter { !without.contains($0.name) }
    }

    /// `withMarks` false makes a reader without the marks (slice C3): no Pin, Hide or Queue on its turns, no marks header buttons and no reads of
    /// the marks. Conn's Watch columns had none until ROADMAP N140; they now have the marks and share the Reader column's cache.
    public init(source: ReaderSource, cacheDir: URL?, openStore: OpenStateStore? = nil, withMarks: Bool = true) {
        self.source = source
        self.cacheDir = cacheDir.map { ReaderModel.cacheFolder(in: $0, withMarks: withMarks) }
        self.withMarks = withMarks
        self.openStore = openStore
        controller.onToggle = { [weak self] key, index in self?.toggle(key, atTurn: index) }
        controller.onStep = { [weak self] step, index in self?.openStep(step, atTurn: index) }
        controller.onTurnAction = { [weak self] action in self?.turnHandlers[action.name]?(action) }
        controller.onFind = { [weak self] on in if on { self?.beginFoldFind() } else { self?.endFoldFind() } }
        controller.onReveal = { [weak self] uid, keys in self?.revealFold(uid, keys: keys) }
        controller.onWidth = { [weak self] in self?.recut() }
        // On screen is "the reader's view is in a window", whichever host put it there (ROADMAP N213).
        controller.onInstalledChange = { [weak self] installed in self?.setVisible(installed) }
        setUpSlices()
    }

    // MARK: Opening

    /// Shows a session's conversation, at a turn when `message` names one. Asking again for the conversation on screen only moves to the turn.
    public func show(session s: String?, message: String? = nil) {
        guard let s, !s.isEmpty else {
            generation += 1; openTask?.cancel(); wholeTask?.cancel(); pollTask?.cancel()
            session = nil; entry = nil; phase = .missing; newReply = false
            ClipMemory.shared.clear()
            resetDocuments()
            resetAnswerSheet()
            sheetFix.closePanel()
            // No conversation to open: one look at the reader's index all the same, so the badge says what is true (connecting until it answers, offline when it cannot) and the picker has its list.
            Task { [weak self] in if let self, let index = await self.readIndex(self.generation) { self.noteIndex(index); self.noteSynced() } }
            return
        }
        if let e = entry, e.matches(session: s), phase == .ready || phase == .loading {
            session = s
            // While it loads, the turn is gone to once the text is in (not judged against a text that is on its way out).
            if let m = message { if phase == .loading { pendingMessage = m } else { go(to: m) } }
            return
        }
        session = s
        // The conversation shown so far no longer answers for this one: a quick switch back to it must open it again. Nor do the layouts of
        // its folded texts, which the cut kept for the find bar (`ClipMemory`).
        entry = nil
        turnsByUID = [:]
        ClipMemory.shared.clear()
        newReply = false
        resetSheet()
        resetDocuments()
        resetAnswerSheet()
        sheetFix.closePanel()
        resetHeader()
        pendingMessage = message
        wholeReadFailed = false
        // Loading from this moment: a caller that waits for `ready` never sees the conversation shown before.
        phase = .loading
        stats = OpenStats()
        generation += 1
        let gen = generation
        openTask?.cancel(); wholeTask?.cancel(); pollTask?.cancel()
        marks.refreshSoon()
        sheetFix.refreshSoon()
        openTask = Task { await self.open(gen, session: s) }
    }

    /// Opens again from the reader's files (the header's reload).
    public func reload() {
        guard let s = session else { return }
        takeBackHeldAnswer()  // Q11: a web page that loads again drops what it was holding
        entry = nil
        show(session: s, message: nil)
    }

    /// The reader's index, or nil with the failure noted for the Synced line and the badge. A read for a conversation that has been left, or one
    /// cut short because the reader left the screen (which cancels the poll's task), is no failure and is not noted.
    private func readIndex(_ gen: Int) async -> LiveIndex? {
        do { return try await source.index() } catch {
            if gen == generation && !Task.isCancelled { noteSyncFailure(Self.describe(error)) }
            return nil
        }
    }

    /// A conversation's object could not be read, the index just having been. A machine that does not answer is said by the notice, the chip and
    /// the bar's line, not by the Synced line and the badge. A far read that fails while its machine answers is said there, with its name.
    private func noteUnread(_ e: LiveIndex.Entry, _ error: Error) {
        guard let machine = e.machine else { noteSyncFailure(Self.describe(error)); return }
        if FarRules.trouble(machine, in: machines) != nil { noteSynced() }
        else { noteSyncFailure("\(FarRules.label(of: machine, in: machines)): \(Self.describe(error))") }
    }

    /// The notice for a conversation that could not be had. Another machine that does not answer is named, not its request's HTTP code.
    private func failedPhase(_ e: LiveIndex.Entry, _ error: Error) -> Phase {
        .failed(NoticeWords.conversationFailed(e.machine.flatMap { FarRules.trouble($0, in: machines) } ?? Self.describe(error)))
    }

    /// What the link ladder holds against the reader's hop: the notice of a conversation that could not be had. Another machine's is that
    /// machine's trouble, not this Mac's reader's: only what the Synced line says is held against the hop, in that line's words.
    public var readerFault: String? {
        guard case .failed(let why) = phase else { return nil }
        guard farMachine != nil else { return why }
        return syncFailing ? header.failure : nil
    }

    private func noteIndex(_ index: LiveIndex) {
        if connecting { connecting = false }
        if conversations != index.conversations { conversations = index.conversations }
        if !indexRead { indexRead = true }
        if let e = entry, let fresh = index.conversations.first(where: { $0.id == e.id }) { noteHeaderEntry(fresh) }
        if header.builtAt != index.asOf { header.builtAt = index.asOf }
        noteHeaderSheets(index)
        noteMachines(index.machines)
        paintRuns()  // row 83: a machine that stopped or started answering
        answerSheet.noteIndex(index)  // D4: a sheet that is open takes in a rebuild
        permissions.noteMachines(index.machines)  // Q11
    }

    private func now() -> Double { Date().timeIntervalSince(openStart) }

    private func open(_ gen: Int, session s: String) async {
        phase = .loading
        pinMissed = false
        openStart = Date()
        stats = OpenStats()
        let index: LiveIndex
        do { index = try await source.index() } catch {
            guard gen == generation else { return }
            noteSyncFailure(Self.describe(error))
            phase = .failed(NoticeWords.listFailed(Self.describe(error)))
            startPolling()
            return
        }
        guard gen == generation else { return }
        noteIndex(index)
        // A session the reader does not list: the notice shows, and the text of the conversation before it goes (it would stay in memory behind the notice).
        guard let e = index.entry(forSession: s) else { noteSynced(); entry = nil; title = ""; controller.install([]); phase = .missing; startPolling(); return }
        entry = e
        farReadWhileAway = !FarRules.isUp(e.machine, in: index.machines)
        rememberedOpen(e.cacheKey)
        moveOpenState(to: e)
        title = e.pane ?? String(e.id.prefix(8))
        turnCount = e.turns
        let source = self.source, dir = cacheDir, newestCount = self.newestCount, buttons = self.buttons
        let cachedTask = Task.detached(priority: .userInitiated) { BuildCache.load(dir, id: e.cacheKey) }
        let reading = Task.detached(priority: .userInitiated) { () throws -> LiveConversation in try await source.conversation(of: e) }
        wholeTask = reading
        let cached = await cachedTask.value
        guard gen == generation else { return }

        // The newest turns first: from the newest object when the reader wrote one, else from the whole object below.
        var shownNewest = false
        if let n = e.newest, let conv = try? await source.conversation(of: e, object: n.object), gen == generation {
            await paintNewest(Array(conv.turns.suffix(newestCount)), cached: cached, gen: gen)
            shownNewest = true
        }
        let conv: LiveConversation
        do { conv = try await reading.value } catch {
            guard gen == generation else { return }
            noteUnread(e, error)
            if shownNewest { wholeReadFailed = true } else { controller.install([]); phase = failedPhase(e, error) }
            startPolling()
            return
        }
        guard gen == generation else { return }
        if conv.isKeptCopy { farReadWhileAway = true }
        noteSynced()
        noteHeaderAgent(conv.agent)
        forgetGone(e.cacheKey, live: Set(conv.turns.map(\.uid)))
        let hits = conv.turns.reduce(0) { $0 + (cached[$1.uid]?.hash == $1.hash ? 1 : 0) }
        if !shownNewest && conv.turns.count > newestCount * 2 && hits < conv.turns.count {
            await paintNewest(Array(conv.turns.suffix(newestCount)), cached: cached, gen: gen)
            shownNewest = true
        }
        guard gen == generation else { return }

        // Every turn, built off the main thread, then swapped in where the reader is.
        let turns = conv.turns
        let keys = wakeKeys(open, turns: turns)
        let sessions = sessionIndex()
        let width = controller.clipWidth
        let wakes = showWakes
        var (built, shown, assembled, buildStats) = await Task.detached(priority: .userInitiated) { () -> ([TurnText], [TurnText], Assembled, TurnBuild.Stats) in
            let (b, st) = TurnBuild.build(turns, cached: cached, open: keys, buttons: buttons)
            let shown = Self.shownTexts(b, turns: turns, showWakes: wakes, open: keys)
            return (b, shown, Assembler.assemble(shown, sessions: sessions, width: width), st)
        }.value
        guard gen == generation else { return }
        turnsByUID = Dictionary(turns.map { ($0.uid, $0) }, uniquingKeysWith: { _, b in b })
        search.learn(conversation: e.id, turns: turns)  // Q5 part B: every turn is in hand
        await noteDocuments(conv)
        guard gen == generation else { return }
        noteCounts(turns, complete: true)
        if let hook = afterBuild { await hook() }
        guard gen == generation else { return }
        // A fold clicked while this was built is in the model and on the screen's old text, not in what was built: build those turns again.
        if let fixed = rebuilt(built, from: turns, used: keys) {
            built = fixed
            let now = wakeKeys(open, turns: turns), wakesNow = showWakes
            (shown, assembled) = await Task.detached(priority: .userInitiated) { () -> ([TurnText], Assembled) in
                let shown = Self.shownTexts(fixed, turns: turns, showWakes: wakesNow, open: now)
                return (shown, Assembler.assemble(shown, sessions: sessions, width: width))
            }.value
            guard gen == generation else { return }
        }
        let atBottom = !shownNewest || controller.followsEnd
        let anchor = shownNewest && !atBottom ? controller.anchor() : nil
        controller.install(assembled, uids: shown.map(\.uid), hashes: shown.map(\.hash))
        textConversation = entry?.id
        showSent(follow: false)
        whole = true
        drawnCards = [:]
        drawPermissions()  // before the window is placed, so it is placed on text that has the cards
        if let m = pendingMessage { pendingMessage = nil; go(to: m) }
        else if let a = anchor { controller.restore(a) }
        else { controller.scrollToBottom() }
        turnCount = built.count
        stats.cached = buildStats.cached; stats.built = buildStats.built; stats.turns = built.count
        if stats.firstPaint == nil { stats.firstPaint = now() }
        stats.wholePaint = now()
        phase = .ready
        if buildStats.built > 0 {
            let id = e.cacheKey
            Task { [weak self] in
                await Task.detached(priority: .utility) { _ = BuildCache.save(built, dir: dir, id: id) }.value
                self?.cacheWrites += 1
            }
        }
        startPolling()
    }

    private func paintNewest(_ tail: [Turn], cached: [String: TurnText], gen: Int) async {
        let keys = wakeKeys(open, turns: tail), buttons = self.buttons, wakes = showWakes
        let sessions = sessionIndex()
        let width = controller.clipWidth
        let (shown, assembled) = await Task.detached(priority: .userInitiated) { () -> ([TurnText], Assembled) in
            let (b, _) = TurnBuild.build(tail, cached: cached, open: keys, buttons: buttons)
            let shown = Self.shownTexts(b, turns: tail, showWakes: wakes, open: keys)
            return (shown, Assembler.assemble(shown, sessions: sessions, width: width))
        }.value
        guard gen == generation else { return }
        for t in tail { turnsByUID[t.uid] = t }
        noteDocuments(newest: tail)
        noteCounts(tail, complete: false)
        controller.install(assembled, uids: shown.map(\.uid), hashes: shown.map(\.hash))
        textConversation = entry?.id
        showSent(follow: false)
        drawnCards = [:]
        whole = false
        drawPermissions()
        if let m = pendingMessage, controller.uids.contains(m) { pendingMessage = nil; go(to: m) } else { controller.scrollToBottom() }
        stats.firstPaint = now()
        phase = .ready
    }

    /// Puts the window at the newest turn (a Watch column shown again after a turn ended while it was hidden).
    public func scrollToNewest() {
        closeDocuments()  // a turn is on the Conversation
        controller.scrollToBottom()
    }

    /// The conversation is no longer wanted (a Watch column closed): what is being built or polled stops, and the decoded turns go.
    public func release() {
        generation += 1
        openTask?.cancel(); wholeTask?.cancel(); pollTask?.cancel(); saveTask?.cancel(); outputsTask?.cancel()
        openTask = nil; wholeTask = nil; pollTask = nil; saveTask = nil; outputsTask = nil
        documentWork.listRequest += 1  // a list of files being made for this column is not taken
        setVisible(false)  // the marks' and the permission asks' reads stop too
        controller.onInstalledChange = nil  // a closed column's view may still move: nothing of it starts again
        turnsByUID = [:]
        unsaved = [:]
        textConversation = nil
        flushOpenState()  // while the search still says what it holds open
        search.reset()  // Q5 part B
        controller.install([])
        // Q11: a let-go reader sends nothing it was still holding.
        drawnCards = [:]
        takeBackHeldAnswer()
    }

    /// Goes to a turn by its id; when it is not in the text yet (the rest is still building) it is gone to once it is.
    public func go(to uid: String) {
        closeDocuments()  // a turn is on the Conversation
        reveal(uid: uid)  // a turn in a closed run of wake-ups opens the run first (slice Q6)
        if controller.scrollToTurn(uid: uid) { pinMissed = false; return }
        if !whole { pendingMessage = uid; return }
        pinMissed = true
    }

    /// `go(to:)` for a queued reply: its "Reply" line comes to the top, not the turn's.
    func goToReply(_ uid: String) {
        closeDocuments()  // a turn is on the Conversation
        reveal(uid: uid)
        if controller.scrollToReply(uid: uid) { pinMissed = false; return }
        if !whole { runWhenWhole { [weak self] in self?.goToReply(uid) }; return }
        pinMissed = true
    }

    // MARK: The step sheet's actions

    private func resetSheet() {
        sheet = nil
        outputsTask?.cancel(); outputsTask = nil
        stepOutputs = .idle; outputsConversation = nil; outputsStamp = nil
    }

    /// A click on a step row: open that step's sheet. A failed ask for the outputs is not remembered: each sheet that opens asks again.
    public func openStep(_ step: Int, atTurn index: Int) {
        guard index >= 0, index < controller.uids.count else { return }
        let uid = controller.uids[index]
        guard let t = turnsByUID[uid], step >= 0, step < t.steps.count else { return }
        if case .failed = stepOutputs { stepOutputs = .idle }
        stopSayingRetry()
        sheet = StepSheetState(uid: uid, index: step)
        ensureOutputs()
    }

    public func closeStep() { sheet = nil }

    public func moveStep(by d: Int) {
        guard var s = sheet, let t = turnsByUID[s.uid] else { return }
        let at = s.index + d
        guard at >= 0, at < t.steps.count else { return }
        s.index = at; s.allDiff = false; s.allOutput = false
        sheet = s
        stopSayingRetry()
        ensureOutputs()
    }

    public func toggleFormat() { stepFormat.toggle() }
    public func showAllDiff() { sheet?.allDiff = true }
    public func showAllOutput() { sheet?.allOutput = true }
    public func retryOutputs() {
        guard case .failed(let why) = stepOutputs else { return }
        stepOutputs = .idle
        ensureOutputs()
        if case .loading = stepOutputs { stepOutputs = .retrying(why) }
    }

    /// "Downloading…" is the pressed button's own word: a sheet drawn again for another step says the output is loading, as the page does.
    private func stopSayingRetry() {
        if case .retrying = stepOutputs { stepOutputs = .loading }
    }

    /// Copy puts the command as it was, whether or not Format is on, where a code box's Copy puts its code.
    public func copyStepCommand() { if let c = sheetContent?.command { controller.copyText(toPasteboard: c.original) } }

    /// Asks the reader for the conversation's outputs when the open step has some and they are not in hand: once per conversation, again when
    /// the conversation changed and the step's output is not in what was fetched (a live step).
    private func ensureOutputs() {
        guard let s = sheet, let t = turnsByUID[s.uid], s.index < t.steps.count, let conversation = entry?.id else { return }
        guard StepOutputPlan.of(t.steps[s.index], loaded: false) == .fetch else { return }
        if outputsConversation != conversation { outputsTask?.cancel(); outputsTask = nil; stepOutputs = .idle; outputsConversation = conversation }
        if case .ready(let map) = stepOutputs {
            guard map[StepSheetLogic.key(s.uid, s.index)] == nil, outputsStamp != entry?.stamp else { return }
            stepOutputs = .idle
        }
        guard case .idle = stepOutputs else { return }
        stepOutputs = .loading
        let source = self.source, gen = generation, machine = entry?.machine
        outputsTask = Task { [weak self] in
            do {
                let map = try await source.stepOutputs(conversation: conversation, machine: machine)
                guard let self, !Task.isCancelled, gen == self.generation, self.outputsConversation == conversation else { return }
                self.outputsStamp = self.entry?.stamp
                self.stepOutputs = .ready(map)
            } catch {
                guard let self, !Task.isCancelled, gen == self.generation, self.outputsConversation == conversation else { return }
                self.stepOutputs = .failed(Self.describe(error))
            }
        }
    }

    // MARK: Folds

    /// Turns that were built before a fold was clicked: any turn whose open parts are no longer the ones it was built with is built again
    /// with what is open now. An install or an apply that was under way while the click came would otherwise put the old text back.
    func rebuilt(_ built: [TurnText], from turns: [Turn], used: [String: Set<String>]) -> [TurnText]? {
        let now = wakeKeys(open, turns: turns)
        var out = built
        var changed = false
        for (i, t) in turns.enumerated() where (now[t.uid] ?? []) != (used[t.uid] ?? []) {
            out[i] = TurnTextMaker.make(t, open: now[t.uid] ?? [], buttons: buttons)
            changed = true
        }
        return changed ? out : nil
    }

    private var recutTask: Task<Void, Never>?

    /// The column has a new width: the turns are built again, so each folded text is cut at the clip's height for it, and put in the view that
    /// is there, the window's top line kept. After a moment, so that a drag of the column's edge cuts once.
    private func recut() {
        recutTask?.cancel()
        recutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let self, !Task.isCancelled else { return }
            let uids = self.controller.uids, hashes = self.controller.hashes
            let turns = uids.compactMap { self.turnsByUID[$0] }
            let long = turns.contains { $0.replyWords > Clip.limitWords || Clip.words($0.message) > Clip.messageLimit || $0.notes.contains { Clip.words($0) > Clip.limitWords } }
            guard long, turns.count == uids.count else { return }
            let keys = self.open, buttons = self.buttons, sessions = self.sessionIndex(), width = self.controller.cutWidth
            let wakeOpen = self.wakeKeys(keys, turns: turns), wakes = self.showWakes
            let assembled = await Task.detached(priority: .userInitiated) {
                // The slots hold the wake-up rows and runs (slice Q6), so the texts go through `shownTexts` as every other build of the whole text does.
                let shown = Self.shownTexts(TurnBuild.build(turns, cached: [:], open: wakeOpen, buttons: buttons).0, turns: turns, showWakes: wakes, open: wakeOpen)
                return Assembler.assemble(shown, sessions: sessions, width: width)
            }.value
            guard !Task.isCancelled else { return }
            // The text, or what is open in it, changed while this was put together: again, against it as it is now.
            guard self.controller.uids == uids, self.controller.hashes == hashes, self.open == keys else { self.recut(); return }
            let atBottom = self.controller.followsEnd
            let anchor = atBottom ? nil : self.controller.anchor()
            self.controller.replaceText(with: assembled)
            // The turns built here hold no permission card (the build never does): draw them again, before the window is put back.
            self.drawnCards = [:]
            self.drawPermissions()
            if self.foldFindState != .off { self.startFoldBuild() }
            if atBottom { self.controller.scrollToBottom() } else if let a = anchor { self.controller.restore(a); self.reanchorSoon(a) }
        }
    }

    /// A click on a fold's line (or its "Show less"): the part named by `key` of the turn at `index` is opened or closed, that one turn is
    /// built again and put in place, and the window's top line stays where it was.
    public func toggle(_ key: String, atTurn index: Int) {
        guard index >= 0, index < controller.uids.count else { return }
        let uid = controller.uids[index]
        guard let turn = turnsByUID[uid] else { return }
        guard let conversation = entry?.cacheKey else { return }
        setOpenKey(key, on: !(openByConversation[conversation]?[uid] ?? []).contains(key), uid: uid, conversation: conversation)
        let anchor = controller.anchor()
        controller.replaceTurn(at: index, with: slotText(turn, at: index, open: open[uid] ?? []))
        if foldFindState != .off && !revealing { controller.setFolds([(index, foldSegments(uid))]) }
        // As the marks and the wake-up rows do: a height TextKit only estimated can move at the next layout, so the top line is put back until it stays.
        if let a = anchor { keepAnchor(a); reanchorSoon(a) }
    }

    /// Opens or closes one part of a turn in what the reader remembers (and keeps between launches), without touching the text.
    func setOpenKey(_ key: String, on: Bool, uid: String, conversation: String) {
        var keys = openByConversation[conversation]?[uid] ?? []
        if on {
            keys.insert(key)
        } else {
            keys.remove(key)
            // Closing a run closes the rest of its steps with it.
            if key.hasPrefix("run:") && !key.hasSuffix(":all") { keys.remove(key + ":all") }
        }
        openByConversation[conversation, default: [:]][uid] = keys.isEmpty ? nil : keys
        openOrder[conversation, default: []].removeAll { $0 == uid }
        if !keys.isEmpty { openOrder[conversation, default: []].append(uid) }
        openChanged(conversation)
    }

    /// The parts of a turn that are open now, for a check.
    public func openKeys(of uid: String) -> Set<String> { open[uid] ?? [] }

    /// Folds back a part of a conversation that is not on screen: what a search opened there (slice Q5 part B). A conversation not opened in this run has nothing remembered.
    func closeOpened(conversation id: String, uid: String, key: String) {
        // Under whichever of its ids it was opened: after a /clear the state moves only when the conversation is next shown.
        for cacheKey in cacheKeys(ofConversation: id) {
            guard var keys = openByConversation[cacheKey]?[uid], keys.contains(key) else { continue }
            keys.remove(key)
            if key.hasPrefix("run:") && !key.hasSuffix(":all") { keys.remove(key + ":all") }
            openByConversation[cacheKey]?[uid] = keys.isEmpty ? nil : keys
            if keys.isEmpty { openOrder[cacheKey]?.removeAll { $0 == uid } }
            openChanged(cacheKey)
        }
    }

    // MARK: Find opens folds (slice F1)

    public enum FoldFindState: Equatable { case off, building, ready }

    /// How the last build of the hidden texts went, for a check.
    public struct FoldFindStats: Equatable {
        public var seconds = 0.0
        public var turns = 0
        public var segments = 0
        public var characters = 0
    }

    /// Whether the find bar is on, and whether the words that closed folds hide are in the mirror yet (they are made, off the main thread, when
    /// the bar comes on, and dropped when it goes).
    public private(set) var foldFindState: FoldFindState = .off
    public private(set) var foldFindStats = FoldFindStats()
    private var foldFindTask: Task<Void, Never>?
    private var foldFindStop: StopFlag?

    /// The find bar came on: the hidden texts of every turn are made in the background and put in the mirror in one step.
    public func beginFoldFind() {
        guard foldFindState == .off else { return }
        foldFindState = .building
        startFoldBuild()
    }

    /// The find bar went: the hidden texts are dropped.
    public func endFoldFind() {
        foldFindStop?.stop(); foldFindStop = nil
        foldFindTask?.cancel(); foldFindTask = nil
        foldFindState = .off
        controller.clearFolds()
    }

    func foldSegments(_ uid: String) -> [FoldSegment] { turnsByUID[uid].map { FoldText.segments(turn: $0, open: open[uid] ?? [], width: controller.cutWidth) } ?? [] }

    /// Makes the hidden texts of the turns that are in the text now. (A text that is installed ends the find state, as its views go: see
    /// `ReaderController.install`.)
    private func startFoldBuild() {
        foldFindStop?.stop(); foldFindTask?.cancel()
        foldFindState = .building
        let uids = controller.uids, hashes = controller.hashes
        let opens = uids.map { open[$0] ?? [] }
        let turns = uids.map { turnsByUID[$0] }
        let stop = StopFlag(), width = controller.cutWidth
        foldFindStop = stop
        foldFindTask = Task { [weak self] in
            let start = Date()
            let results = await Task.detached(priority: .userInitiated) { FoldBuild.segments(turns, opens: opens, width: width, stop: stop) }.value
            guard let self, !stop.stopped, self.foldFindState != .off else { return }
            self.installFoldTexts(results, uids: uids, hashes: hashes, opens: opens, took: Date().timeIntervalSince(start))
        }
    }

    /// Puts the built texts in. A turn that changed while they were built (a click, a live update) is worked out again where it is.
    private func installFoldTexts(_ results: [[FoldSegment]], uids: [String], hashes: [UInt64], opens: [Set<String>], took: Double) {
        var perTurn: [[FoldSegment]] = []
        for (i, uid) in controller.uids.enumerated() {
            if i < uids.count, uids[i] == uid, controller.hashes[i] == hashes[i], (open[uid] ?? []) == opens[i] { perTurn.append(results[i]) } else { perTurn.append(foldSegments(uid)) }
        }
        controller.installFolds(perTurn)
        foldFindStats = FoldFindStats(seconds: took, turns: perTurn.count, segments: perTurn.reduce(0) { $0 + $1.count },
                                      characters: perTurn.reduce(0) { $0 + $1.reduce(0) { $0 + $1.text.utf16.count } })
        foldFindState = .ready
    }

    /// A match in hidden text is to be shown: open what hides it (outermost first), each in place with the window's top line kept.
    private func revealFold(_ uid: String, keys: [String]) {
        // The turn's hidden texts are worked out once, after the last key.
        revealing = true
        defer { revealing = false }
        for key in keys {
            guard let index = controller.uids.lastIndex(of: uid), !(open[uid] ?? []).contains(key) else { continue }
            toggle(key, atTurn: index)
        }
        if foldFindState != .off, let index = controller.uids.lastIndex(of: uid) { controller.setFolds([(index, foldSegments(uid))]) }
    }
    var revealing = false

    // MARK: What is open, between launches

    /// Reads a conversation's open parts from the store the first time it is opened in this run (one conversation at a time, never at launch).
    private func rememberedOpen(_ conversation: String) {
        guard let store = openStore, !loadedOpen.contains(conversation) else { return }
        loadedOpen.insert(conversation)
        // Opened already in this run (a model that was given state before its first open) is the newer truth.
        guard openByConversation[conversation] == nil else { return }
        let items = store.load(conversation: conversation)
        guard !items.isEmpty else { return }
        openByConversation[conversation] = Dictionary(items.map { ($0.turn, $0.keys) }, uniquingKeysWith: { _, b in b })
        openOrder[conversation] = items.map(\.turn)
        // Used now: it stays among the conversations the store keeps.
        openChanged(conversation)
    }

    /// A /clear gives a conversation a new id: what is open goes on under it, as the page moves it (`moveTurns`).
    private func moveOpenState(to e: LiveIndex.Entry) {
        let key = e.cacheKey
        for old in e.cacheKeys.dropFirst() {
            guard let kept = openByConversation.removeValue(forKey: old) else { continue }
            let order = openOrder.removeValue(forKey: old) ?? [], have = openOrder[key] ?? []
            openByConversation[key, default: [:]].merge(kept) { $0.union($1) }
            openOrder[key] = have + order.filter { !have.contains($0) }
            openChanged(old)  // the store drops what it kept under the old id
            openChanged(key)
        }
    }

    /// Turns the conversation no longer has are dropped from what is open and from the store.
    private func forgetGone(_ conversation: String, live: Set<String>) {
        guard let kept = openByConversation[conversation], kept.keys.contains(where: { !live.contains($0) }) else { return }
        openByConversation[conversation] = kept.filter { live.contains($0.key) }
        openOrder[conversation]?.removeAll { !live.contains($0) }
        openChanged(conversation)
    }

    private func openChanged(_ conversation: String) {
        guard openStore != nil else { return }
        openDirty.insert(conversation)
        guard openSaveTask == nil else { return }
        let delay = openSaveDelay
        openSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.flushOpenState()
        }
    }

    /// The keys a conversation's open state can be under, named by any id it has had: the one of the id it has now first.
    private func cacheKeys(ofConversation id: String) -> [String] {
        if let e = entry, e.id == id || e.ids.contains(id) { return e.cacheKeys }
        return conversations.first { $0.id == id || $0.ids.contains(id) }?.cacheKeys ?? []
    }

    /// Writes what changed to the store now (the delay is for a burst of clicks; a quit does not wait for it).
    public func flushOpenState() {
        openSaveTask?.cancel(); openSaveTask = nil
        guard let store = openStore else { return }
        let dirty = openDirty
        openDirty = []
        // What a search holds open folds back when it closes, so it is not kept for the next launch (a run left open by a quit could not be closed by hand).
        var held: [String: Set<String>] = [:]
        for f in search.heldOpen { for key in cacheKeys(ofConversation: f.conv) { held[key, default: []].insert(f.uid + "|" + f.key) } }
        for conversation in dirty {
            let kept = openByConversation[conversation] ?? [:]
            let order = (openOrder[conversation] ?? []).filter { kept[$0] != nil }
            let rest = kept.keys.filter { !order.contains($0) }.sorted()
            let search = held[conversation] ?? []
            store.save(conversation: conversation, open: (rest + order).compactMap { id in kept[id].map { (turn: id, keys: $0.filter { OpenKeys.isFold($0) && !search.contains(id + "|" + $0) }) } })
        }
    }

    private var reanchorTask: Task<Void, Never>?

    /// TextKit 2 goes on correcting the heights it estimated above the window for a moment after text there was replaced. For the next second or so
    /// the top line is put back where it was if it drifted, unless the reader has moved the window meanwhile (then it is left alone).
    private func reanchorSoon(_ a: ReaderAnchor) {
        reanchorTask?.cancel()
        var expected = controller.scrollY
        reanchorTask = Task { [weak self] in
            for _ in 0..<4 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, !Task.isCancelled, abs(self.controller.scrollY - expected) < 1 else { return }
                self.controller.settle()
                guard let off = self.controller.drift(from: a), abs(off) > 1 else { continue }
                self.controller.restore(a)
                expected = self.controller.scrollY
            }
        }
    }

    /// The marks of these turns changed (a pin, a hide, a queued reply, or the hidden shown): each of them that is in the text is built again with
    /// what is open now and put in place, and the window's top line stays where it was. A turn not in the text yet is built with the marks when it
    /// comes in (`rebuilt` repairs one that was already being built).
    func marksChanged(_ uids: Set<String>, keepEnd: Bool = false, cards: [String: PermissionPlacedCards]? = nil) {
        guard !uids.isEmpty else { return }
        let places = controller.uids.enumerated().filter { uids.contains($0.element) && turnsByUID[$0.element] != nil }
        guard !places.isEmpty else { return }
        let now = open
        let turnsNow = orderedTurns
        let kinds = RunRows.kinds(of: turnsNow, showWakes: showWakes) { now[$0.uid]?.contains("wakerun") == true }
        // Q11: the permission cards are placed once for the whole batch, not once per turn.
        let cards = cards ?? placedCards()
        let anchor = keepEnd ? nil : controller.anchor(byLine: true)
        for (i, uid) in places {
            guard let t = turnsByUID[uid] else { continue }
            controller.replaceTurn(at: i, with: slotText(t, at: i, open: now[uid] ?? [], cards: cards, kinds: kinds, turns: turnsNow))
            // While find has the folds' hidden words in the text, a rebuilt turn gets its segments again (as a fold click does).
            if foldFindState != .off && !revealing { controller.setFolds([(i, foldSegments(uid))]) }
        }
        if let a = anchor {
            controller.restore(a)
            // TextKit 2 settles the heights it only estimated above the window after the next layout pass, and text replaced above the window
            // moves them: let it settle, and put the top line back until it stays (a few passes at most).
            for _ in 0..<3 {
                controller.settle()
                guard let off = controller.drift(from: a), abs(off) > 1 else { break }
                controller.restore(a)
            }
            reanchorSoon(a)
        }
        if keepEnd { controller.scrollToBottom() }
    }

    static func describe(_ e: Error) -> String {
        if let s = e as? ReaderSourceError {
            switch s {
            case .badPath: return "a bad file name"
            case .status(403): return "the reader refused the request even with a fresh token, HTTP 403"
            case .status(let c): return "HTTP \(c)"
            case .pageStatus(403): return "the reader would not hand out its page, HTTP 403"
            case .pageStatus(let c): return "the reader's page answered HTTP \(c)"
            case .noToken: return "the reader's page gave no token"
            case .notLoopback: return "the native reader reads a reader on this Mac only"
            }
        }
        if e is LiveConversation.DecodeError || e is DecodingError { return "not a conversation file" }
        return (e as NSError).localizedDescription
    }

    // MARK: Following it live

    /// The view is on screen (or not): only a reader on screen asks the reader's files every few seconds. The controller's view says which by being in a window
    /// (`ReaderContainerView`); a test or a check with no window says it itself.
    public func setVisible(_ v: Bool) {
        visible = v
        marks.setVisible(v)
        permissions.setVisible(v)
        if v { startPolling() } else { pollTask?.cancel(); pollTask = nil }
    }

    private func startPolling() {
        pollTask?.cancel()
        let waiting = phase == .missing || { if case .failed = phase { return true }; return false }()
        guard visible, (phase == .ready && whole) || (waiting && session != nil) else { pollTask = nil; return }
        // A conversation the reader does not list yet, or files it could not read, are looked for again, less often.
        let interval = waiting ? max(pollInterval, 5) : pollInterval
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                await self.pollOnce()
                self.beatPanes()
            }
        }
    }

    /// One look at the reader's index; when the conversation's stamp moved, its new or changed turns are applied.
    public func pollOnce() async {
        // One look at a time: the timer's and a caller's must not both apply the same new turns.
        guard !polling else { return }
        polling = true
        defer { polling = false }
        if phase == .missing || { if case .failed = phase { return true }; return false }() {
            guard let s = session else { return }
            let gen = generation
            guard let index = await readIndex(gen), gen == generation else { return }
            noteIndex(index)
            guard let found = index.entry(forSession: s) else {
                // A failure notice about a session the list does not have (its machine's list no longer does, or the list could not be read
                // before) would stand for good, so the session is opened once more, which says that there is no transcript.
                if case .failed = phase { pollTask?.cancel(); pollTask = nil; show(session: s, message: pendingMessage) } else { noteSynced() }
                return
            }
            guard phase != .loading else { return }
            // Another machine's conversation is read first and opened only once it can be had: opening it at every look would swap the read-only
            // line for the message bar and back. The node gives a copy it kept even while the machine is away.
            if case .failed = phase, entry != nil, found.machine != nil {
                do { _ = try await source.conversation(of: found) } catch {
                    guard gen == generation, !Task.isCancelled else { return }
                    noteUnread(found, error)
                    if entry != found { entry = found; if let p = found.pane { title = p } }
                    // Set only when it says something new: a phase set again is published again.
                    let notice = failedPhase(found, error)
                    if phase != notice { phase = notice }
                    return
                }
                guard gen == generation else { return }
            }
            pollTask?.cancel(); pollTask = nil
            show(session: s, message: pendingMessage)
            return
        }
        guard let e = entry, phase == .ready, whole else { return }
        let gen = generation
        guard let index = await readIndex(gen), gen == generation else { return }
        noteIndex(index)
        refreshSessionRefs()  // C5: a label that came or went is a link made or taken out, in place
        let up = FarRules.isUp(e.machine, in: index.machines)
        if !up { farReadWhileAway = true }
        // Another machine that answers again is read once more, as the page does: a kept copy can carry the stamp of its last list.
        let again = up && farReadWhileAway
        guard let fresh = listed(e, in: index) else { noteSynced(); return }
        guard fresh.stamp != e.stamp || fresh.object != e.object || again else {
            // The list can say something new of a conversation whose content stands: the far pane's state, which the bar's Send goes by.
            if fresh != e { entry = fresh; if let p = fresh.pane { title = p } }
            noteSynced()
            return
        }
        let conv: LiveConversation
        do { conv = try await source.conversation(of: fresh) } catch {
            if gen == generation && !Task.isCancelled { noteUnread(fresh, error) }
            return
        }
        guard gen == generation else { return }
        farReadWhileAway = !up || conv.isKeptCopy
        noteSynced()
        moveOpenState(to: fresh)
        entry = fresh
        if let p = fresh.pane { title = p }
        await apply(conv, gen: gen)
    }

    /// The open conversation's entry in a newer index: by its id, else by the session, since a `/clear` changes the newest id.
    private func listed(_ e: LiveIndex.Entry, in index: LiveIndex) -> LiveIndex.Entry? {
        index.conversations.first(where: { $0.id == e.id }) ?? session.flatMap { index.entry(forSession: $0) }
    }

    /// The conversation on screen, read and applied now whatever its stamp says (the Sheet panel's Re-render). False when it could not be read.
    func readAgain() async -> Bool {
        // One look at a time, as `pollOnce`: a poll under way ends first.
        while polling {
            do { try await Task.sleep(nanoseconds: 20_000_000) } catch { return false }
        }
        polling = true
        defer { polling = false }
        // Opening, or the older turns still being built: `apply` works on the whole text, so wait for the open under way. An open whose whole read
        // failed ends with the newest turns only, and there is nothing more to wait for.
        while let running = openTask { await running.value; if running == openTask { break } }
        guard let e = entry, phase == .ready, whole else { return false }
        let gen = generation
        guard let index = await readIndex(gen), gen == generation else { return false }
        noteIndex(index)
        guard let fresh = listed(e, in: index), let conv = try? await source.conversation(of: fresh), gen == generation else { return false }
        moveOpenState(to: fresh)  // as `pollOnce`: a `/clear` gave it a new id, and what is open goes on under it
        entry = fresh
        if let p = fresh.pane { title = p }
        await apply(conv, gen: gen)
        return true
    }

    /// Applies a newer copy of the conversation: the turns from the first that differs are built and put in place of the old ones.
    public func apply(_ conv: LiveConversation, gen: Int? = nil) async {
        let gen = gen ?? generation
        // Before the turns are compared: the files a conversation lists can change with no turn changing (a leader's task files).
        if gen == generation { await noteDocuments(conv) }
        // Another conversation may be on screen by now: the list is made off the main thread.
        guard gen == generation else { return }
        let old = (controller.uids, controller.hashes)
        let new = conv.turns
        // Q6: a slot is known by the hash its turn's slot has (a closed run's row by its members), not by the turn's own.
        let keys = wakeKeys(open, turns: new), buttons = self.buttons
        let kinds = RunRows.kinds(of: new, showWakes: showWakes) { keys[$0.uid]?.contains("wakerun") == true }
        let own = new.map(\.hash)
        var i = 0
        while i < old.0.count && i < new.count && old.0[i] == new[i].uid && old.1[i] == RunRows.slotHash(kinds[i], index: i, hash: { own[$0] }) { i += 1 }
        if i == old.0.count && i == new.count { return }
        let changed = Array(new[i...])
        var (built, _) = await Task.detached(priority: .userInitiated) { TurnBuild.build(changed, cached: [:], open: keys, buttons: buttons) }.value
        if let hook = afterBuild { await hook() }
        guard gen == generation else { return }
        // The text changed while these turns were built: work it out again against the text as it is now.
        guard controller.uids == old.0 && controller.hashes == old.1 else { await apply(conv, gen: gen); return }
        // A fold clicked while they were built is not in what was built: build those turns again.
        if let fixed = rebuilt(built, from: changed, used: keys) { built = fixed }
        let atBottom = controller.followsEnd
        let anchor = (!atBottom && i < old.0.count) ? controller.anchor() : nil
        let before = NewReplyRules.mark(turns: old.0.count, lastReplyWords: old.0.last.flatMap { turnsByUID[$0]?.replyWords })
        for t in new { turnsByUID[t.uid] = t }
        if let id = entry?.id { search.learn(conversation: id, turns: new) }  // Q5 part B
        noteCounts(new, complete: true)
        noteHeaderAgent(conv.agent)
        if sheet != nil { objectWillChange.send() }
        let live = Set(new.map(\.uid))
        if turnsByUID.count > live.count { turnsByUID = turnsByUID.filter { live.contains($0.key) } }
        // The new turns go in with their cards, so the window is put back against them; `built` stays without, for the cache.
        let cards = placedCards(uids: Array(old.0.prefix(i)) + built.map(\.uid))
        var shown = Self.shownTexts(built, turns: new, from: i, showWakes: showWakes, open: open)
        for k in shown.indices { putCards(cards, on: &shown[k]) }
        if i == old.0.count { controller.append(shown) } else { controller.replace(fromTurn: i, with: shown) }
        if foldFindState != .off {
            // A few turns are worked out here; a long changed tail is built again off the main thread.
            if controller.uids.count - i <= 8 { controller.setFolds((i..<controller.uids.count).map { ($0, foldSegments(controller.uids[$0])) }) } else { startFoldBuild() }
        }
        textConversation = entry?.id
        showSent(follow: false)
        if atBottom { controller.scrollToBottom() } else if let a = anchor { controller.restore(a) }
        drawPermissions()  // an open ask moves to the new last turn
        let after = NewReplyRules.mark(turns: new.count, lastReplyWords: new.last?.replyWords)
        if NewReplyRules.shows(before: before, after: after, wasAtEnd: atBottom, isAtEnd: controller.isAtBottom) { newReply = true }
        turnCount = controller.turnCount
        onLiveApplied?(built.count, atBottom)
        scheduleSave(built)
    }

    private var polling = false
    private var unsaved: [String: TurnText] = [:]

    /// Live turns reach the cache file at most every 30 seconds: the file is read, the new turns put in, and written again.
    private func scheduleSave(_ built: [TurnText]) {
        for t in built { unsaved[t.uid] = t }
        guard saveTask == nil, let id = entry?.cacheKey else { return }
        let dir = cacheDir
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard let self else { return }
            let fresh = self.unsaved, order = self.controller.uids
            self.unsaved = [:]; self.saveTask = nil
            Task.detached(priority: .utility) { BuildCache.merge(dir: dir, id: id, order: order, fresh: fresh) }
        }
    }
}

/// Keeps the build cache of the conversations Conn is likely to open up to date in the background (decision NR9; the owner chose the
/// sidebar's agents and the starred conversations, at most 20, while the app runs). One conversation at a time, at utility priority,
/// only when its stamp moved since it was last warmed. It can warm the cache of readers without the marks too (`without-marks`).
public actor CacheWarmer {
    let source: ReaderSource
    let dir: URL
    public static let limit = 20
    /// The stamp each conversation was last warmed at, for a reader with the marks (true) and one without (false).
    private var warmed: [Bool: [String: String]] = [:]
    private var running = false
    public private(set) var builtTurns = 0

    public init(source: ReaderSource, dir: URL) { self.source = source; self.dir = dir }

    /// Warms the conversations of these sessions, in this order, at most `limit`; `skip` is the one on screen (its reader keeps the cache with the
    /// marks). `columns`: readers without the marks are on show as well, so their cache is warmed too, the one on screen's included. Conn does not
    /// pass it: its Watch columns have the marks (ROADMAP N140).
    public func warm(sessions: [String], skip: String? = nil, columns: Bool = false) async {
        // One run at a time: an actor lets a second call in while the first waits, and both would build the same conversations.
        guard !running else { return }
        running = true
        defer { running = false }
        guard let index = try? await source.index() else { return }
        var seen = Set<String>()
        var entries: [(entry: LiveIndex.Entry, readers: [Bool])] = []
        for s in sessions {
            guard let e = index.entry(forSession: s), !seen.contains(e.id) else { continue }
            let onScreen = skip.map { e.matches(session: $0) } ?? false
            let readers = (onScreen ? [] : [true]) + (columns ? [false] : [])
            if readers.isEmpty { continue }
            seen.insert(e.id); entries.append((e, readers))
            if entries.count == Self.limit { break }
        }
        for (e, readers) in entries {
            let due = readers.filter { warmed[$0]?[e.cacheKey] != e.stamp }
            if due.isEmpty { continue }
            if Task.isCancelled { return }
            guard let conv = try? await source.conversation(of: e) else { continue }
            for withMarks in due {
                let folder = ReaderModel.cacheFolder(in: dir, withMarks: withMarks)
                let cached = BuildCache.load(folder, id: e.cacheKey)
                let (turns, st) = TurnBuild.build(conv.turns, cached: cached, buttons: ReaderModel.turnButtons(withMarks: withMarks, far: e.machine != nil), parallel: false)
                if st.built > 0 || cached.count != turns.count { BuildCache.save(turns, dir: folder, id: e.cacheKey) }
                builtTurns += st.built
                warmed[withMarks, default: [:]][e.cacheKey] = e.stamp
            }
        }
    }
}
