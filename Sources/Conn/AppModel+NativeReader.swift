// The native reader's wiring in the Mac app (slice P0 moved it here from `AppModel.swift`): the reader's made-up conversations in a fixture launch,
// how the reader is made, what a click on a path does, the table style, and the build cache's warmer. A slice that wires something in the app adds a
// line to `configureNativeReader()` and not a hunk to `AppModel.swift`. The stored properties (`nativeReader`, `nativeReaderOn`, `readerWarmer`)
// stay in `AppModel.swift`, since an extension holds none.
import SwiftUI
import ConnCore
import ConnReader

extension AppModel {
    /// Called once from `init`, after every stored property is set: the lines are in the slice map's order, one per slice.
    func configureNativeReader() {
        TablePool.style = TableStyle.from(config.nativeReaderTables)
        // A click on a markdown path in the native reader opens the Editor the same way a click on one in the reader's page does (the path is checked there).
        nativeReader.onOpenFile = { [weak self] path in self?.openReaderFile(path) }
        // C2: the header's picker names the state of the agent that runs a conversation (Herdr's word), and its starred group follows the Reader column's chips.
        nativeReader.statusText = { [weak self] entry in self?.pickerStatus(for: entry) }
        // The window's title bar says each linked machine (`LinkedMachinesLine`), so the header does not say it again under the picker.
        nativeReader.showsMachineLines = false
        stars.$order.sink { [weak self] in self?.nativeReader.setStarred($0) }.store(in: &cancellables)
        // C3: a fixture launch keeps its marks in memory (seeded on the made-up marks conversation), so a check never calls a route of the real reader.
        if config.fixture { nativeReader.marks.backend = FakeReaderData.marksSeeded() }
        if config.fixture { nativeReader.sheetFix.backend = FixtureSheetFlags() }  // Q9: the Sheet button's marks, in memory too
        // Q11: and it asks a stand-in for permission asks (none until a check gives it some), so nothing real is ever read or answered.
        if config.fixture { nativeReader.permissions.backend = FixturePermissions() }
        configureMessageBar()
        configureWrites()
        startMachineLines()
        // A click on an HTML page or a picture a turn names (slice D5, ROADMAP N139) goes to the system's default app, after the same check of the path.
        nativeReader.onOpenExternal = { [weak self] path, kind in self?.openReaderDocumentExternally(path, kind: kind) }
        // C5: a click on another session named in a reply shows that conversation in the Reader column (one with no agent opens too). Copy on select is
        // on unless the preferences say otherwise, and the header's toggle writes the choice back (a test launch reads and writes its own domain).
        nativeReader.onOpenSession = { [weak self] id in self?.showInReader(id) }
        nativeReader.copyOnSelect.enabled = Self.defaults.object(forKey: NativeReader.copyOnSelectKey) as? Bool ?? true
        nativeReader.copyOnSelect.onEnabledChanged = { Self.defaults.set($0, forKey: NativeReader.copyOnSelectKey) }
        configureHeader()
    }

    /// The header (slice Q4): the chevron's choice, kept like the copy toggle; "Follow" as the Reader column following the selected agent (turning it on
    /// shows that agent's conversation at once, as the page does); and the tabs that are pages of the web reader, opened in the default browser.
    private func configureHeader() {
        nativeReader.headerChoice = HeaderChoice(open: Self.defaults.object(forKey: NativeReader.headerOpenKey) as? Bool)
        nativeReader.headerChoice.onChanged = { Self.defaults.set($0, forKey: NativeReader.headerOpenKey) }
        // The Documents view's choices (slice Q10), kept the same way.
        let kept = Self.defaults.data(forKey: NativeReader.documentsChoiceKey).flatMap { try? JSONDecoder().decode(DocumentsChoice.Value.self, from: $0) }
        nativeReader.documentsChoice = DocumentsChoice(kept ?? DocumentsChoice.Value())
        nativeReader.documentsChoice.onChanged = { Self.defaults.set(try? JSONEncoder().encode($0), forKey: NativeReader.documentsChoiceKey) }
        nativeReader.onSetFollows = { [weak self] on in
            self?.readerFollows = on
            if on { self?.pinReader() }
        }
        $readerFollows.sink { [weak self] on in self?.nativeReader.follows = on }.store(in: &cancellables)
        nativeReader.readerPage = web.baseURL(.reader)
        nativeReader.onOpenPage = { url in AppModel.systemOpener(url) }
    }

    /// The state word of the agent that runs a conversation (the sidebar's own: "working", "needs you", "idle"), for the header's picker; nil when no agent of
    /// this Herdr session runs it. The picker asks only about conversations a live pane runs, and `agent(forSession:)` follows a conversation across `/clear`.
    private func pickerStatus(for entry: LiveIndex.Entry) -> String? {
        ([entry.id] + entry.ids).lazy.compactMap { self.agent(forSession: $0) }.first?.state.label
    }

    /// The message bar (slice D1, ROADMAP N108): sends through the reader's own `/send` route when the writes setting is on (the standard value since E13), to a recording stand-in
    /// in a fixture launch, and to nothing while writes are off (the box stays editable and the bar says so with a Turn on button). The bar starts with no sender: `configureWrites`
    /// gives it the launch's first state through the same call the live switch uses. The draft store is the app's defaults.
    private func configureMessageBar() {
        let defaults = config.isScriptedLaunch ? (UserDefaults(suiteName: AppConfig.testDefaultsSuite) ?? .standard) : .standard
        let gate = HerdrSendGate { [weak self] entry in
            guard let self else { return nil }
            return ([entry.id] + entry.ids).lazy.compactMap { self.agent(forSession: $0) }.first?.state
        }
        let bar = MessageBarModel(drafts: DraftStore(storage: DefaultsDraftStorage(defaults: defaults)), sender: nil, gate: gate)
        // Slice D2 (ROADMAP N137): the @ list reads the reader's registered sessions (a read, so it does not follow the writes switch; a fixture launch plugs a stand-in, so no check
        // reaches the reader). Photos upload through the writer, so the uploader comes and goes with the writes switch: it is part of what `WritesKit` builds.
        bar.registered = config.fixture ? FixtureRegisteredSessions(Self.fixtureRegisteredSessions) : (nativeReader.source as? ReaderRouteSource).map { ReaderRegisteredSessions(routes: $0) }
        BarDictationSurface.plug(into: bar, controller: dictation)  // D3
        nativeReader.bar = bar
        // The answer sheet sends through the bar's sender and gate and keeps its picks in the same preferences, in a namespace of their own (slice D4).
        nativeReader.answerSheet.useStorage(SheetPickStorage(defaults: defaults))
    }

    /// The writes switch for this launch, as the writer and Settings both read it: the plain rule (launch option, environment variable, saved value, else on) with the guard that keeps an
    /// agent's scripted run, which is not a fixture launch, from the owner's real reader unless the launch option or the environment variable asks (`NativeReader.writesReading`).
    static func writesReading(config: AppConfig, defaults: UserDefaults) -> ReaderSwitchReading {
        NativeReader.writesReading(launch: config.nativeReaderWritesRequested, environment: ProcessInfo.processInfo.environment[ReaderSwitch.writes.environmentName],
                                   saved: ReaderSwitchStorage.saved(.writes, in: defaults), scripted: config.isScriptedLaunch, fixture: config.fixture)
    }

    /// Slice Q1: the launch's first state of the writes switch through the one call every later change uses (`ReaderModel.setWrites`), and what a change does in the app: it is saved to
    /// the launch's own domain and Settings shows what runs. The menu command, Settings' switch and the bar's Turn on all end here. The first state saves nothing.
    private func configureWrites() {
        nativeReader.onWritesChanged = { [weak self] on in self?.writesChanged(on) }
        readerSettings.liveWrites = { [weak self] on in self?.nativeReader.setWrites(on) ?? false }
        let on = NativeReader.writerKind(fixture: config.fixture, writes: Self.writesReading(config: config, defaults: Self.defaults).value) != .none
        nativeReader.setWrites(on, saving: false)
    }

    /// Writes were turned on or off in the running reader by a person (the menu, Settings, the bar): saved, shown in Settings as what runs, and the menu is told to redraw.
    private func writesChanged(_ on: Bool) {
        ReaderSwitchStorage.save(on, for: .writes, in: Self.defaults)
        readerSettings.applyLive(writes: on)
        objectWillChange.send()
    }

    /// The Reader menu's Writes command and anything else that flips the switch: true when the reader now stands as asked (a scripted launch that is not a fixture launch refuses to turn on).
    @discardableResult
    func setNativeReaderWrites(_ on: Bool) -> Bool { nativeReader.setWrites(on) }

    /// Whether the native reader can write now, for the menu's check mark.
    var nativeReaderWritesOn: Bool { nativeReader.canWrite }

    /// A Watch column's message bar (slice E2, ROADMAP N140): its own state on the Reader column's sender, gate, draft store and send hold (so a fixture launch sends to the
    /// recording stand-in and a launch with writes off shows the disabled bar, as the Reader column does). `drafts` is for a check that keeps its drafts out of the defaults.
    func columnMessageBar(drafts: DraftStore? = nil) -> MessageBarModel? {
        guard let reader = nativeReader.bar else { return nil }
        // The hold is shared (slice D2b): a conversation has one message on its way, whichever of the bars it was typed in.
        let column = MessageBarModel(drafts: drafts ?? reader.drafts, sender: reader.sender, gate: reader.gate, hold: reader.hold)
        column.registered = reader.registered
        // The column's bar follows the Reader column's sender and uploader (writes turned off or on while the column is open), and its Turn on turns the Reader column's writes on (slice Q1).
        column.followSender(of: reader)
        column.onTurnOn = { [weak self] in self?.setNativeReaderWrites(true) }
        BarDictationSurface.plug(into: column, controller: dictation)  // D3
        return column
    }

    /// A Watch column's marks (slice C3) and Sheet button (slice Q9): the Reader column's stand-ins in a fixture launch and else the reader's routes, with the
    /// Reader column's writer and writes switch.
    func configureColumnMarks(_ column: ReaderModel) {
        column.marks.follow(nativeReader.marks) { [weak self] in self?.nativeReader.writer }
        column.sheetFix.backend = nativeReader.sheetFix.backend
    }

    /// A Watch column's permission cards (slice Q11): asked and answered as the Reader column's are, by the same stand-in in a fixture launch and else through
    /// the reader's routes with the Reader column's writer (a column holds none of its own).
    func configureColumnPermissions(_ column: ReaderModel) {
        column.permissions.backend = nativeReader.permissions.backend
        column.permissions.writerSource = { [weak self] in self?.nativeReader.writer }
    }

    /// The names a fixture launch's @ list offers: made up, with live and not live ones.
    static let fixtureRegisteredSessions = [
        MentionSession(name: "camera", harness: "conn", live: true), MentionSession(name: "corebrain-dev", live: true),
        MentionSession(name: "teach-camera", live: true), MentionSession(name: "co-op-research"), MentionSession(name: "research-notes"),
    ]

    /// What asks the system to open a file: its default app. A check replaces it with a recorder, so no test or check ever opens a real app or a window.
    static var systemOpener: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// A click on an HTML page or a picture that a conversation names: it opens in the system's default app, never inside Conn (an HTML file is not loaded
    /// into a Conn view). The path comes from the reader's data, so before the system is asked it is checked as a click on a path is (`ReaderFileRef`:
    /// absolute, there, a regular file) and its name, and the name of the file a link leads to, must end as its kind does (`DocFiles.systemOpens`); the system is
    /// handed the resolved file. Anything else opens nothing and says why.
    func openReaderDocumentExternally(_ path: String, kind: DocKind) {
        guard DocFiles.systemOpens(path: path, kind: kind) else {
            let n = ReaderFileRef.notice(name: DocFiles.displayName(DocumentRef(id: "x", name: (path as NSString).lastPathComponent), max: 60), reason: kind == .html ? "its name does not end in .htm or .html" : "its name does not end like a picture")
            toast(n.title, detail: n.detail)
            return
        }
        switch ReaderFileRef.check(path) {
        case .open(let url):
            // `check` follows a link to its target, and the system opens the target: a link called `page.html` to a script would pass the name rule above, so the
            // rule is asked again of where the link leads, and that is what the system is handed.
            let real = url.resolvingSymlinksInPath()
            guard DocFiles.systemOpens(path: real.path, kind: kind) else {
                let n = ReaderFileRef.notice(name: url.lastPathComponent, reason: "it is a link to a file that does not end like " + (kind == .html ? "a web page" : "a picture"))
                toast(n.title, detail: n.detail)
                return
            }
            Self.systemOpener(real)
        case .refused(let name, let reason):
            let n = ReaderFileRef.notice(name: name, reason: reason)
            toast(n.title, detail: n.detail)
        }
    }

    /// The native reader for this launch: a fixture launch reads made-up conversations from a temporary folder (`FakeReaderData`), any
    /// other the reader server's lite-page folder, with GETs only. The build cache lives in the app's Caches folder; a scripted launch
    /// gets a temporary one of its own.
    static func makeNativeReader(config: AppConfig, readerPage: URL) -> ReaderModel {
        let fm = FileManager.default
        // One folder per copy of the app, written again at each launch that uses it, so runs do not pile up folders.
        let tmp = fm.temporaryDirectory.appendingPathComponent("conn-native-reader-\(Bundle.main.bundleIdentifier ?? "conn")")
        let source: ReaderSource
        // Writes (ROADMAP N132, slice Q1): the model gets the maker the live switch uses, and `configureWrites` applies the launch's first state through it. A fixture launch's maker holds
        // the stand-ins that send nothing; any other launch's builds a writer on the connection the reads use, so one fetch of the reader's page serves both. A scripted launch that is
        // not a fixture launch gets none unless the launch option or the environment variable asked, so an agent's run never reaches the owner's real reader (not by Turn on either).
        let reading = Self.writesReading(config: config, defaults: Self.defaults)
        let allowed = NativeReader.mayBuildWriter(fixture: config.fixture, scripted: config.isScriptedLaunch, reading: reading)
        let maker: () -> WritesKit?
        let files = FixtureDocuments()
        if config.fixture {
            source = FixtureDocumentSource(FixtureReaderSource(folder: tmp.appendingPathComponent("live")), documents: files)
            // The made-up source keeps the pinned folders, so the stand-in writer hands it the one write that changes them.
            let pins: () -> FixtureReaderWriter = {
                FixtureReaderWriter { route, json in route == "folder-pins" ? files.changePins(json) : ReaderReply(status: 200, body: Data(#"{"status":"ok"}"#.utf8)) }
            }
            maker = { allowed ? WritesKit(writer: pins(), sender: FixtureSender(), uploader: FixtureUploader()) : nil }
        } else {
            let base = HTTPReaderSource.liveFolder(forReaderPage: readerPage) ?? URL(string: "http://localhost:8768/setup/transcript-reader/out/live/")!
            let connection = ReaderConnection(base: base)
            source = HTTPReaderSource(connection: connection)
            maker = {
                guard allowed else { return nil }
                let writer = HTTPReaderWriter(connection: connection)
                return WritesKit(writer: writer, sender: HTTPReaderSender(writer: writer), uploader: HTTPPhotoUploader(writer: writer))
            }
        }
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent(Bundle.main.bundleIdentifier ?? "dev.local.conn").appendingPathComponent("reader")
        // A scripted launch keeps its cache in a folder of its own process: another checkout's check (same bundle id, same temporary folder) takes a cold
        // open by removing its conversation's cache file, which would otherwise remove this launch's file between its write and its read.
        // What is open is remembered between launches, except in a scripted launch: a check must not leave a fold open for the next run.
        let model = ReaderModel(source: source, cacheDir: config.isScriptedLaunch ? tmp.appendingPathComponent("cache-\(getpid())") : caches,
                                openStore: config.isScriptedLaunch ? nil : DefaultsOpenStateStore(defaults: AppModel.defaults))
        model.writesMaker = maker
        return model
    }

    /// A fixture launch's made-up conversations, written the first time the native reader reads them (off the main thread), so a launch
    /// with the setting off writes nothing.
    actor FixtureReaderSource: ReaderSource {
        let folder: URL
        private var written = false
        init(folder: URL) { self.folder = folder }
        private func ready() -> FolderReaderSource {
            if !written { try? FakeReaderData.writeFixture(to: folder); written = true }
            return FolderReaderSource(folder: folder)
        }
        func index() async throws -> LiveIndex { try await ready().index() }
        func object(_ path: String) async throws -> Data { try await ready().object(path) }
        func stepOutputs(conversation id: String, machine: String?) async throws -> [String: String] { try await ready().stepOutputs(conversation: id, machine: machine) }
    }

    /// Starts keeping the build cache warm (the owner's answer K4: the sidebar's agents and the starred conversations, at most 20,
    /// while Conn runs): once a minute, one conversation at a time, only those whose files changed. Started the first time the native
    /// reader's column is shown; asking again does nothing. Native Watch columns read the same cache.
    func startReaderWarmer() {
        guard nativeReaderOn, !Runtime.config.fixture, readerWarmer == nil, let dir = nativeReader.cacheDir else { return }
        let warmer = CacheWarmer(source: nativeReader.source, dir: dir)
        readerWarmer = warmer
        let beat = { [weak self] in
            guard let self else { return }
            let list = NativeReader.warmList(agents: self.fleet.rows.map { self.isOnAnotherMachine($0) ? nil : self.readerSession(for: $0) }, starred: self.stars.order)
            let skip = self.nativeReader.session
            Task.detached(priority: .utility) { await warmer.warm(sessions: list, skip: skip) }
        }
        readerWarmTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { beat() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { beat() }
    }
}


/// The Mac's gate for the message bar: Herdr's own state for the agent that runs the conversation. A blocked agent and one Herdr cannot read are refused
/// with the page's words. When the app cannot tell which agent runs it (another Herdr session, a build with no pane) the gate says ready and the reader's
/// own route decides: it scans every Herdr session, which Conn's snapshot does not.
struct HerdrSendGate: SendGate {
    let state: (LiveIndex.Entry) -> AgentState?
    func readiness(for entry: LiveIndex.Entry) -> SendReadiness {
        let name = SendNames.name(of: entry)
        guard let s = state(entry) else { return .ready(name) }
        if let why = SendNames.refusal(state: s.rawValue, name: name) { return .refused(why) }
        return .ready(name)
    }

    /// Herdr's raw state for the agent that runs the conversation, which the bar's "To <name> · state" line names in the page's words (`StateWords`); nil when the app cannot tell which agent it is.
    func stateWord(for entry: LiveIndex.Entry) -> String? { state(entry)?.rawValue }
}
