// App-wide state: the Herdr store, the two pane slots, selection, compose, web panes, editor, and the footprint line.
import SwiftUI
import Combine
import Darwin
import ConnCore
import ConnTerminal
import ConnReader

/// Which of the two pane columns: the selected agent's, or the comparison pane's.
enum PaneSlot { case primary, secondary }

/// A pane's history shown in place of its live view: the text `pane.read` (source recent) returns, as a snapshot.
/// A live stream pane has no scrollback, because Herdr's frames never scroll (see ScrollbackTests), so this is how earlier
/// output is reached.
@MainActor
final class PaneHistory: ObservableObject, Identifiable {
    enum Phase: Equatable { case loading, ready(String), failed(String) }
    let id = UUID()
    let ref: AgentRef
    let agentName: String
    @Published var phase: Phase = .loading
    @Published var loadedAt: Date?
    init(ref: AgentRef, agentName: String) { self.ref = ref; self.agentName = agentName }
    var text: String? { if case .ready(let t) = phase { return t } else { return nil } }
}

struct HeldMessage: Equatable {
    enum Phase: Equatable { case held, sending, undone, sent, failed(String) }
    var text: String
    var agentName: String
    var agent: AgentRef
    var secondsLeft: Int
    var phase: Phase
}

@MainActor
final class AppModel: ObservableObject {
    /// What the optional parts of a build add to Conn (`ConnExtension`): nothing in a build without one. Made before anything that reads remembered Watch columns.
    let ext = ConnExtension.current
    let config: AppConfig
    /// The Herdr session Conn shows: its socket, its `herdr` command. With no session connected yet (`sessionPhase`) its name is empty. Replaced by `connectSession`.
    @Published private(set) var endpoint: HerdrEndpoint
    @Published private(set) var store: HerdrStore
    let primary: PaneSession
    let secondary: PaneSession
    let web: WebHub
    /// What this launch was told about the Reader view's live page, apart from the reader's links (`AppConfig.readerLivePageSetting`): the status bar's footprint log hint follows it.
    private let readerLivePageSetting: Bool?
    /// Dictation in the reader's message box (README "Dictation in the reader's message box"): the engine, settings, names and replacement table, and the mic of every reader page.
    let dictation: DictationController
    /// The Watch view's columns (see `watchOn`).
    let watch: WatchModel
    /// The native reader (ROADMAP L2, README "The native reader"): shown in the Reader column in place of the web page when the setting is on.
    /// Made at launch but empty until a conversation is shown; with the setting off nothing shows it and it never reads anything.
    let nativeReader: ReaderModel
    /// Whether the Reader column shows the native reader (the setting, read once at launch; a check may turn it on in its own process).
    @Published var nativeReaderOn: Bool
    /// The Reader section of Settings: the two saved switches, what this launch read for them, and the relaunch that applies a change (README "The native reader").
    let readerSettings: ReaderSettings
    /// Keeps the build cache of the sidebar's and the starred conversations warm while the native reader is on (not in a fixture launch).
    var readerWarmer: CacheWarmer?
    var readerWarmTimer: Timer?
    /// The Reader pane's starred sessions (read from the reader's own star list; only their order is Conn's).
    let stars: StarredSessions
    /// The reader's open asks, shown on the agent rows (read from the reader's open-asks endpoint; see OpenAskStore).
    let openAsks: OpenAskStore
    /// The system-wide key that brings Conn to the newest open ask (README "A key that works from any app"). `nil`: off, which is the default. The registration with the system follows it (`applyNewestAskKey`).
    @Published private(set) var newestAskKey: NewestAskKey? = AppModel.savedNewestAskKey()
    /// What the system said the last time the key was registered; nil while it is off or not tried (a scripted launch never tries the person's saved key).
    @Published private(set) var newestAskKeyOutcome: GlobalHotKey.Outcome?
    let globalKey = GlobalHotKey()
    /// The memory line in the status bar: under memory pressure, the three agents that hold the most (README "The memory line in the status bar"). Read-only.
    let memoryLine = MemoryLineWatch()
    /// Agents waiting on a macOS privacy dialog, from macOS's own log (README "Waiting on a macOS prompt"). Off unless the setting is on; a scripted launch never runs the real log.
    let privacyWatch = PrivacyPromptWatch()
    /// What the key did last time it went down (a check reads it).
    private(set) var lastNewestAsk: NewestAskOutcome?
    /// Agents at a Claude permission prompt that Herdr did not call blocked (read from their screens; see PermissionPromptWatch).
    let promptWatch: PermissionPromptWatch
    /// The sheet that names a Watch preset to save, or lists the presets to rename and delete (`AppModel+WatchSetups`).
    @Published var watchPresetSheet: WatchPresetSheet?
    /// Focus sessions and 20-20-20 eye breaks (README "Focus sessions"): the session, the eye clock, Conn Focus (the macOS Focus Conn switches through a Shortcut), the marker file
    /// other tools read, and the daily total. A scripted launch runs it on stand-ins (see `FocusRuntime`).
    let focus: FocusCoordinator
    let focusPanel: EyeBreakPanelController
    let focusStandIns: FocusStandInSet?
    /// The toolbar popover of the focus session, and the one-time setup sheet.
    @Published var focusPopoverShown = false
    @Published var focusSetupShown = false
    let editor: EditorModel
    /// The native "Original reply" panel (README "The original reply panel"): the reply an answer sheet was made from, over the whole window.
    let replyPanel: ReplyPanelModel
    /// A link clicked in the original reply panel that leaves Conn. A check replaces it so no browser opens.
    var openReplyLink: (URL) -> Void = { NSWorkspace.shared.open($0) }
    let fallback: FallbackTerminalController
    /// The Herdr client lens's own state: the keyboard lock as the pane shows it, the fleet's fit, when the lens was hidden (`AppModel+HerdrLens.swift`).
    let lens = HerdrLensState()
    /// The client views of other machines (`AppModel+RemoteClient.swift`), each made by a person's click on its Attach button.
    @Published var remoteClients: [MachineID: RemoteClient] = [:]
    /// The Mac sleep setting shown in the status bar. Scripted launches use an in-memory runner.
    let sleep: SleepDisabledController
    let renderer: RendererKind
    @Published private(set) var client: HerdrClient

    /// What Conn is doing about its Herdr session (`AppModel+Session`): looking, connected, or asking which one.
    @Published var sessionPhase: SessionPhase = .resolving
    /// The last reading of Herdr's own session list (the chooser's rows), and whether another reading is under way.
    @Published var sessionListing: SessionListing?
    @Published var sessionListLoading = false
    /// The session chooser's popover (the status bar's session text, the Agents menu).
    @Published var sessionChooserShown = false
    /// How the list is read: Herdr's own, unless a check puts a stand-in here.
    var sessionLister: @Sendable (HerdrEndpoint) -> SessionListing = { HerdrSessionLister.list(endpoint: $0) }
    /// A person's launch attaches the Herdr client at launch; with no session to attach to yet, it attaches when one is connected.
    private var attachWhenConnected = false
    private var storeBag = Set<AnyCancellable>()

    @Published var selectedRef: AgentRef?
    @Published var compareRef: AgentRef?
    @Published var selectedWorkspaceID: String?
    /// The launch sets the first view (`LaunchPlan`): the Herdr client for a person's own launch, the Agent view for a scripted one.
    /// Choosing a view leaves Watch, which stands in for the centre pane and the reader column while it is on, and that includes the view the window
    /// is already on: Watch turned on over the Editor view and then a file opened (a link in a column, `conn <path>`, a menu item) must show the Editor,
    /// not open the file behind the columns.
    /// Every way of setting the view lands here, so with the Agent view off (`ViewPolicy`) nothing can reach it.
    @Published var mode: CenterMode = .herdr {
        didSet {
            let resolved = viewPolicy.resolve(mode)
            if resolved != mode { mode = resolved }
            if watchOn { watchOn = false }
            rememberHerdrAreaView()
            if mode != oldValue { ext.leaveCentre(); syncSessions() }
            lensChanged()
        }
    }
    /// Which of the Herdr client view and Watch the Herdr area was last in (README "The one button for the Herdr client and Watch"): what the toolbar's
    /// button shows when the window is on the Editor. Not saved: a launch opens on the Herdr client view.
    private var rememberedArea: HerdrAreaView = .client
    private func rememberHerdrAreaView() { rememberedArea = HerdrAreaSwitch.remembered(previous: rememberedArea, mode: mode, watchOn: watchOn) }
    /// What the toolbar's one button for the Herdr client view and Watch shows and does now.
    var herdrArea: HerdrAreaSwitch { HerdrAreaSwitch(mode: mode, watchOn: watchOn, remembered: rememberedArea) }
    /// A click on that button: the other of the two views, or from the Agent view or the Editor the one the area was last in. Showing the
    /// Herdr client sets the view (which leaves Watch, as every way of choosing a view does); showing Watch only turns it on, over the view it is on.
    func pressHerdrArea() {
        switch herdrArea.press {
        case .showClient: mode = .herdr
        case .showWatch: watchOn = true
        }
    }
    /// The Agent-view flag (README "The Agent view flag"). Read once at launch; a check turns it on and off in process.
    @Published var agentViewEnabled: Bool {
        didSet {
            guard agentViewEnabled != oldValue else { return }
            if !agentViewEnabled {
                if mode == .agent { mode = .herdr }
                compareRef = nil; primaryHistory = nil; secondaryHistory = nil
            }
            syncSessions()
        }
    }
    var viewPolicy: ViewPolicy { ViewPolicy(agentViewEnabled: agentViewEnabled) }
    /// Watch: 1 to 4 conversations side by side, each on the reader's lite page, instead of the centre pane and the reader column.
    /// Switching between it and the Herdr client view only shows one and hides the other (README "Both views stay alive"): the full reader's web view, the columns'
    /// web views and the client's terminal are all kept, so nothing reloads, no scroll place or typed word is lost, and the client is not redrawn. Turning Watch off
    /// pins the reader to the selected agent again (in place). Every way of choosing an agent follows the column rule (`WatchLayout`).
    @Published var watchOn = false { didSet { if watchOn != oldValue { rememberHerdrAreaView(); watchChanged(); lensChanged() } } }
    @Published var showWeb = true {
        didSet { if showWeb && !oldValue && webTab == .organizer { web.box(.organizer).showContextView() } }
    }
    /// The left panel (spaces and agents): shown or hidden with the toolbar button, Layout > Hide Sidebar or Ctrl+Cmd+S, and remembered
    /// across launches. Hidden, it gives its 251 pt to the centre pane or to the Watch columns.
    @Published var sidebarVisible: Bool = AppModel.defaults.object(forKey: AppModel.sidebarVisibleKey) as? Bool ?? true {
        didSet { if sidebarVisible != oldValue { Self.defaults.set(sidebarVisible, forKey: Self.sidebarVisibleKey) } }
    }
    private static let sidebarVisibleKey = "conn.sidebar.visible"
    @Published var webWidth: CGFloat = 480
    /// The Editor view's Explorer: shown or hidden (Cmd+B), and its width. Remembered across launches.
    @Published var explorerVisible: Bool = AppModel.defaults.object(forKey: AppModel.explorerVisibleKey) as? Bool ?? true {
        didSet {
            Self.defaults.set(explorerVisible, forKey: Self.explorerVisibleKey)
            // Hiding the Explorer while it has the keyboard gives the keyboard to the editor, not to nobody.
            if !explorerVisible && editor.explorerFocused { editor.focusEditor() }
        }
    }
    @Published var explorerWidth: Double = ExplorerLayout.clamped(AppModel.defaults.object(forKey: AppModel.explorerWidthKey) as? Double ?? ExplorerLayout.defaultWidth) {
        didSet { Self.defaults.set(explorerWidth, forKey: Self.explorerWidthKey) }
    }
    private static let explorerVisibleKey = "conn.explorer.visible"
    private static let explorerWidthKey = "conn.explorer.width"
    /// The Reader column steps aside while the Editor view would otherwise leave the editor under 520 pt (`ExplorerLayout`); the
    /// window reports its width here. Showing the Reader by hand in that state keeps it (`readerForced`) until the room is back.
    /// The `conn` shell command's link in ~/.local/bin (File menu).
    @Published var connCommand: CommandInstall.State = ConnCommandLink.currentState()
    @Published private(set) var readerSteppedAside = false
    @Published private(set) var readerForced = false
    /// Whether the Reader column is on screen: switched on and not stepped aside.
    var readerShown: Bool { showWeb && !readerSteppedAside }
    /// The Reader toggle (toolbar, menu, Opt+Cmd+R): what is on screen. Turning it on while it is stepped aside shows it anyway.
    var readerToggle: Bool {
        get { readerShown }
        set {
            if newValue, showWeb, readerSteppedAside { readerForced = true; readerSteppedAside = false }
            else { showWeb = newValue; if !newValue { readerForced = false; readerSteppedAside = false } }
        }
    }
    private(set) var windowWidth: CGFloat = 1500
    /// The Organizer pane opens on its Context view every time it is switched to (and when its page loads: see WebBox).
    @Published var webTab: WebKind = .reader {
        didSet { if webTab == .organizer && oldValue != .organizer { web.box(.organizer).showContextView() } }
    }
    @Published var readerFollows = true
    /// Privacy mode hides content for screen sharing; anything that shows pane history closes with it.
    /// Text size of the live panes as a factor of the size that fits (Cmd+= / Cmd+- / Cmd+0); remembered across launches.
    @Published private(set) var paneZoom: Double = AppModel.savedZoom()
    private static let zoomKey = "conn.paneZoom"
    /// Preferences live in the standard domain, except in test mode: a check that zooms must not overwrite the zoom a person saved.
    static var defaults: UserDefaults { Runtime.config.runsInBackground ? (UserDefaults(suiteName: AppConfig.testDefaultsSuite) ?? .standard) : .standard }
    private static func savedZoom() -> Double { PaneFit.clampedZoom(defaults.object(forKey: zoomKey) as? Double ?? 1) }
    /// The Herdr client pane starts Herdr's client with Herdr's own sidebar hidden (Conn draws the sidebar); remembered across
    /// launches, and read when the client attaches, not while it runs.
    @Published var hideHerdrSidebar: Bool = AppModel.defaults.object(forKey: AppModel.hideHerdrSidebarKey) as? Bool ?? true {
        didSet { Self.defaults.set(hideHerdrSidebar, forKey: Self.hideHerdrSidebarKey) }
    }
    private static let hideHerdrSidebarKey = "conn.herdrClient.hideSidebar"
    /// Why the Herdr client did not attach (its config failed the check), shown in the pane; nil otherwise.
    @Published private(set) var herdrClientError: String?
    /// The keys the sidebar types into the running Herdr client, read from the config it started with; nil with a reason in
    /// `herdrKeymapProblem` when that config binds a key Conn cannot type.
    private(set) var herdrKeymap: HerdrClientKeymap?
    private var herdrKeymapProblem: String?
    /// True while a sidebar click is moving the Herdr client.
    @Published private(set) var herdrNavigating = false
    private var herdrNavTask: Task<Void, Never>?
    private var herdrNavEndedAt: Date?
    /// The highlight before the first click of a run of clicks, which a failed move goes back to.
    private var herdrHighlightBeforeNav: (workspace: String?, pane: AgentRef?)?
    /// Decides when the sidebar follows Herdr's focus pointer while the client runs.
    private var clientFocus = HerdrClientFocusFollower()
    private var herdrAdoptPending = false
    @Published var privacy = false {
        didSet {
            if privacy { primaryHistory = nil; secondaryHistory = nil }
            focus.privacyActive = privacy          // the eye-break panel is hidden from screen capture while Privacy mode is on
        }
    }
    @Published var showSwitcher = false
    @Published var switcherQuery = ""
    @Published var compose = ""
    @Published var held: HeldMessage?
    /// The receipt of every control sent to an agent (stop; README "Stopping an agent"). `AppModel+Control` makes and finishes them; the ones that still say something (waiting,
    /// or unresolved and not dismissed) are saved and come back after a relaunch (`ControlReceiptStore`).
    @Published var controls = ControlLedger() {
        didSet {
            // Written only when what is kept changed: most ledger changes (an agent's state moving) touch nothing that is saved.
            let saved = controls.saved(session: endpoint.session)
            if saved != lastSavedReceipts { lastSavedReceipts = saved; controlReceipts.save(controls, session: endpoint.session) }
        }
    }
    let controlReceipts: ControlReceiptStore
    private var lastSavedReceipts: ControlLedger.Saved?
    var controlTimer: Timer?
    /// The stop the person has been asked to confirm (`StopConfirmation`), and whether the dialog is up. A stop is still one control: confirming runs `requestInterrupt`.
    @Published var pendingStop: Agent?
    @Published var showStopConfirm = false
    /// The agent whose Stop in the menu-bar menu has been clicked once and now asks to be confirmed (`askToStopFromMenu`).
    @Published var menuStopConfirming: AgentRef?
    /// The harness that row was shown with (`dropStaleStopQuestions`).
    var menuStopHarness: String?
    /// The history view that replaces a pane's live view while it is on; the stream keeps running underneath.
    @Published var primaryHistory: PaneHistory?
    @Published var secondaryHistory: PaneHistory?
    /// nil follows the system. Applied to the whole app: SwiftUI's preferredColorScheme closes the window when it
    /// changes at runtime, NSApp.appearance does not.
    @Published var appearance: ColorScheme? = nil {
        didSet { NSApp.appearance = appearance.map { NSAppearance(named: $0 == .dark ? .darkAqua : .aqua) } ?? nil }
    }
    @Published var statsLine = ""
    /// The linked machines' lines in the window toolbar (`AppModel+LinkedMachines.swift`); empty on a node with no links.
    @Published var machineLines: [MachineLine] = []
    @Published var planUsageItemShown = false
    let planUsage = PlanUsageModel()
    @Published var toastText: String?
    /// A second, smaller line under the toast (the text a copy put on the clipboard).
    @Published var toastDetail: String?
    @Published private(set) var streamVerdict: StreamVerdict = .ok
    @Published private(set) var windowVisible = true
    /// False once the app has been in the background for `inactivePauseSeconds`: streams stop, the sidebar keeps running.
    @Published private(set) var attentive = true
    private var inactiveTimer: Timer?
    var inactivePauseSeconds: TimeInterval = ProcessInfo.processInfo.environment["CONN_INACTIVE_PAUSE"].flatMap(Double.init) ?? 30
    /// The machine the "turn on sending" dialog asks about; nil: no dialog. It keeps that machine whatever the selection does meanwhile.
    @Published var confirmSendingTo: MachineID?

    var cancellables = Set<AnyCancellable>()
    /// The fleet (`AppModel+Fleet.swift`, README "Machines"): one `Machine` per Herdr endpoint. The first is the one `store`, `client` and `endpoint` belong to; the others own theirs.
    /// A copy with no other machine has a fleet of one and behaves as it always has.
    @Published var machines: [Machine] = []
    /// The machine the first machine stands for: this Mac (`MachineID.local`), or the machine of a `--remote` launch. Its store gives every agent this id.
    let primaryMachineID: MachineID
    /// The machine list this launch built, and the entries it skipped (shown by slice H3b).
    var machineList = MachineList(entries: [], problems: [])
    var fleetBag = Set<AnyCancellable>()
    /// The machines whose group in the SPACES list is folded (saved as ids under `conn.machines.collapsed`; slice H3b, `AppModel+FleetWindow.swift`).
    @Published var collapsedMachines: Set<MachineID> = []
    /// Which machine each pane slot's source reads (the first machine's, unless the slot shows an agent of another machine).
    var paneSlotMachine: [PaneSlot: MachineID] = [:]
    /// The remote machine of a `--remote` launch (`AppModel+Remote.swift`); nil otherwise.
    let remote: RemoteMachineModel?
    private var recents: [AgentRef] = []
    private var pinWork: DispatchWorkItem?
    private var heldTimer: Timer?
    private var statsTimer: Timer?
    private var sleepRefreshTimer: Timer?
    private var cpu = CPUSampler()
    private var lastCPUPercent = 0.0
    private var wasLive = false
    // The sidebar's truth (ROADMAP L8, L22, L7, L16); the logic is in AppModel+Truth.swift.
    /// The finishes the person already opened, kept in the preferences (L16).
    @Published var seen = SeenMarks()
    /// What the last outage left behind: the strip and the "not found" rows (L7).
    @Published var restartReport: RestartReport?
    /// Every hop of the link with its state (L22).
    @Published var ladder = LinkLadder.empty
    var ladderTracker = LinkLadderTracker()
    /// A working agent nothing is heard about for this long reads "quiet" (L8). `CONN_QUIET_AFTER_SECONDS` sets it for checks.
    var quietAfter: TimeInterval = ProcessInfo.processInfo.environment["CONN_QUIET_AFTER_SECONDS"].flatMap(Double.init) ?? AgentMarks.defaultQuietAfter
    /// When each working agent's own session log was last written (L8, the second clock of "quiet"), looked at every few seconds (`wireTruth`).
    var transcripts = TranscriptClock(home: nil)
    var transcriptTimer: Timer?
    /// True from the moment the link leaves live until the first fresh snapshot: that is the outage the report is made for.
    var outageOpen = false
    /// When the Mac last went to sleep (cleared a few seconds after it wakes), so the report of the outage that follows a wake says how long it was.
    var sleptAt: Date?
    private var probing = false
    private let holdSeconds: Int

    init(config: AppConfig) {
        // A crash or kill -9 of an earlier run can leave observer children behind; end the ones that are provably ours
        // and whose owning instance is gone (another running instance's children are left alone). It can wait up to a
        // second for a child that ignores SIGTERM, so it runs off the main thread; this instance's own children are
        // never its target (their owner is alive).
        DispatchQueue.global(qos: .utility).async { ObserverRegistry.shared.reapOrphans() }
        self.config = config
        agentViewEnabled = config.agentViewEnabled
        // An explicit `--session` is the session from the first moment; otherwise there is none until the launch rule has read Herdr's list (`resolveSession`).
        // A `--remote` launch has one endpoint, the tunnel of that machine; it never asks for a session.
        let remote = RemoteMachineModel.make(config: config)
        self.remote = remote
        let endpoint = remote?.endpoint ?? config.endpoint(forSession: config.session ?? "")
        self.endpoint = endpoint
        let machineID = remote.flatMap { MachineID($0.id) } ?? MachineID.local
        primaryMachineID = machineID
        if config.session != nil || remote != nil { sessionPhase = .connected }
        controlReceipts = ControlReceiptStore(defaults: AppModel.defaults, key: config.fixture ? "conn.controlReceipts.fixture" : "conn.controlReceipts")
        holdSeconds = config.holdSeconds
        seen = SeenMarks(decoding: AppModel.defaults.dictionary(forKey: AppModel.seenKey(fixture: config.fixture)))
        renderer = config.renderer
        client = HerdrClient(endpoint: endpoint, writePolicy: WritePolicy(writableSessions: config.writePolicy.writableSessions, machine: machineID))
        store = HerdrStore(client: HerdrClient(endpoint: endpoint), machine: machineID)
        func engine() -> TerminalEngine { config.renderer == .swiftTerm ? SwiftTermEngine() : GridEngine() }
        primary = PaneSession(engine: engine(), source: ObserveProcessSource(endpoint: endpoint))
        secondary = PaneSession(engine: engine(), source: ObserveProcessSource(endpoint: endpoint))
        let res = Bundle.main.resourceURL
        web = WebHub(fixture: config.fixture, resourceDir: res?.appendingPathComponent("fixture"), livePage: config.readerLivePage)
        readerLivePageSetting = config.readerLivePageSetting
        dictation = DictationController(defaults: AppModel.defaults, scripted: config.isScriptedLaunch || config.runsInBackground)
        web.dictation = dictation
        watch = WatchModel(hub: web, defaults: AppModel.defaults)
        nativeReaderOn = config.nativeReader
        readerSettings = ReaderSettings(config: config, defaults: AppModel.defaults, relauncher: SystemRelauncher())
        nativeReader = AppModel.makeNativeReader(config: config, readerPage: web.baseURL(.reader))
        // While Watch is on the columns' lite pages are the ones on screen: the asks are read from them first, then from the full Reader page when it is kept (nil: Watch is off).
        web.extraReaderPages = { [weak watch = watch] in guard let w = watch, w.active, !w.hasNativePanes else { return nil }; return w.boxes.values.map(\.webView) }
        let env = ProcessInfo.processInfo.environment
        let fixtureDir = res?.appendingPathComponent("fixture")
        // A fixture launch reads invented stars (never the owner's file) and keeps its order apart from the real one.
        let starsFile = config.fixture ? URL(fileURLWithPath: env["CONN_READER_STARS"] ?? fixtureDir?.appendingPathComponent("fixture-stars.json").path ?? "/nonexistent") : ReaderStars.defaultFile(env: env)
        let labelsFile = config.fixture ? URL(fileURLWithPath: env["CONN_READER_LABELS"] ?? fixtureDir?.appendingPathComponent("fixture-pane-labels.json").path ?? "/nonexistent") : StarLabels.defaultFile(env: env)
        let glanceFile = config.fixture ? URL(fileURLWithPath: env["CONN_READER_GLANCE"] ?? fixtureDir?.appendingPathComponent("fixture-glance.json").path ?? "/nonexistent") : ReaderChains.defaultFile(env: env)
        stars = StarredSessions(starsFile: starsFile, labelsFile: labelsFile, glanceFile: glanceFile,
                                store: StarOrderStore(defaults: AppModel.defaults, key: config.fixture ? "conn.readerStarOrder.fixture" : "conn.readerStarOrder"))
        stars.start()
        promptWatch = PermissionPromptWatch(client: HerdrClient(endpoint: endpoint))
        openAsks = AppModel.makeOpenAskStore(config: config, env: env, web: web, nativeReader: config.nativeReader ? nativeReader : nil, fixtureDir: fixtureDir, herdrSession: remote != nil ? endpoint.session : config.session)
        editor = EditorModel(defaults: AppModel.defaults)
        replyPanel = ReplyPanelModel(defaults: AppModel.defaults, key: config.fixture ? "conn.replyPanel.frame.fixture" : "conn.replyPanel.frame")
        let made = FocusRuntime.make(config: config)
        focus = made.coordinator; focusPanel = made.panel; focusStandIns = made.standIns
        fallback = FallbackTerminalController()
        let sleepRunner: any SleepDisabledCommandRunning = config.isScriptedLaunch ? FixtureSleepDisabledRunner() : SystemSleepDisabledRunner()
        sleep = SleepDisabledController(runner: sleepRunner)
        // A link in one web pane that points at the other switches to it and shows that exact address.
        // A click on a file in the reader's page (a link in a reply, a button in its Documents view) opens it in the Editor view, as `conn <path>` does.
        web.onFileRef = { [weak self] path in self?.openReaderFile(path) }
        setUpFleet()
        setUpSending()      // the remembered choices: a session of this Mac now, a machine behind a tunnel when its tunnel is up
        configureNativeReader()
        configurePlanUsage()
        // A Watch column is a native pane when the setting is on: its own model on the Reader column's source (README "Watch view"), with the Reader
        // column's build cache and marks (ROADMAP N140).
        watch.useNativeColumns = { [weak self] in self?.nativeReaderOn ?? false }
        watch.needsWebPage = { [weak self] session in self?.farSessions.conversation(session) != nil }
        watch.makeNativeModel = { [unowned self] in
            let m = ReaderModel(source: self.nativeReader.source, cacheDir: self.nativeReader.cacheDir)
            m.onOpenFile = { [weak self] path in self?.openReaderFile(path) }
            m.showsMachineLines = false  // the title bar says them
            // The header (slice Q4): one chevron choice for every reader, and the same web pages behind the tabs. A column has no Follow.
            m.headerChoice = self.nativeReader.headerChoice
            // The Documents view (slice Q10): one set of choices for every reader, and the same door for a page or a picture.
            m.documentsChoice = self.nativeReader.documentsChoice
            m.onOpenExternal = self.nativeReader.onOpenExternal
            m.readerPage = self.nativeReader.readerPage
            m.onOpenPage = self.nativeReader.onOpenPage
            // Copy on select (slice C5) is one setting: a column's pill changes the Reader column's, which saves it and hands it to every column. Its session
            // links get their doors from the pane (`NativeColumnPane`), which the Watch model wires to the placement rule.
            m.copyOnSelect.enabled = self.nativeReader.copyOnSelect.enabled
            m.copyOnSelect.onEnabledChanged = { [weak self] on in self?.nativeReader.copyOnSelect.enabled = on }
            self.nativeReader.copyOnSelect.$enabled.dropFirst().sink { [weak m] on in m?.copyOnSelect.enabled = on }.store(in: &self.cancellables)
            // The message bar (slice E2, ROADMAP N140): the column's own bar on the Reader column's sender, gate and draft store, so a fixture launch sends to the
            // recording stand-in, a launch with writes off shows the disabled bar, and a draft is kept per conversation as in the Reader column.
            m.bar = self.columnMessageBar()
            self.configureColumnPermissions(m)  // Q11
            self.configureColumnMarks(m)
            return m
        }
        // The original reply an answer sheet hands over opens in a panel that floats over the whole window, not inside the column's web view.
        web.onReplyPanel = { [weak self] content in self?.replyPanel.open(content) }
        web.onShowPane = { [weak self] kind, url in
            guard let self = self else { return }
            self.showWeb = true
            self.webTab = kind
            if kind == .reader { self.readerShowsFar = false }      // a link into the reader goes to its own page, not the far view
            self.web.box(kind).show(address: url)
        }
        // The receipts of the last run that still say something: a control that was waiting when Conn closed comes back unresolved.
        controls = controlReceipts.load(session: endpoint.session, now: Date())
        lastSavedReceipts = controls.saved(session: endpoint.session)
        showWeb = config.showWeb ?? true
        mode = config.launchPlan.mode
        for p in [primary, secondary] {
            p.onProtocolMismatch = { [weak self] in self?.streamRefused() }
            p.onStreamFailedBeforeFrames = { [weak self] _ in self?.probeCompatibility() }
        }
        bindStore()
        // The Editor's own changes (open files, the folder, the selected tab) reach views that read them through the app model.
        editor.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.objectWillChange.send() } }.store(in: &cancellables)
        editor.toast = { [weak self] title, detail in self?.toast(title, detail: detail) }
        editor.showExplorer = { [weak self] in if self?.explorerVisible == false { self?.explorerVisible = true } }
        remote?.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.objectWillChange.send() } }.store(in: &cancellables)
        remote?.start()
        if config.session != nil || remote != nil { store.start() }
        startFleet()
        // The sessions ticked beside it (slice H3d). A launch with no `--session` loads them when the launch rule has picked one.
        if config.session != nil && remote == nil { setTickedSessions(LoadedSessions.atLaunch(remembered: SessionMemory.load(from: Self.defaults, key: sessionMemoryKey), shown: endpoint.session)) }
        openAsks.start { [weak self] in self.map { $0.windowVisible && $0.attentive } ?? false }
        // The screens of working and idle Claude agents are read for a permission prompt Herdr did not report (CONN_PROMPT_WATCH=off stops it).
        if env["CONN_PROMPT_WATCH"] != "off" {
            promptWatch.start(snapshot: { [weak self] in self?.store.snapshot ?? .empty },
                              followed: { [weak self] in self.flatMap { $0.enterChoicePane(on: $0.primaryMachineID) } },
                              active: { [weak self] in self.map { $0.windowVisible && $0.attentive } ?? false })
        }
        wireWatchAsks()
        wireTruth()
        wireWatchSetups()
        wireWatchFocus()
        openAsks.$asks.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.readerTargetMayHaveChanged() } }.store(in: &cancellables)
        ext.start(self)
        web.links = ext.links
        wireHerdrLens()
        // A Cmd-click on a session link in a column leaves Watch for the normal reader on that session.
        watch.onOpenInReader = { [weak self] session, message in self?.openSessionInReader(session, message: message) }
        if config.textPanes || endpoint.isRemote { applyVerdict(.ok) }   // starts on the text path before the first pane opens
        probeCompatibility()
        if config.session == nil && remote == nil { resolveSession() }
        statsTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.updateStats() } }
        // The memory line and the macOS prompt mark read the first machine's panes, and only when that machine is this Mac (`retargetPaneProcesses`), as they are at each look.
        memoryLine.providers.agents = { [weak self] in self?.localAgentPanes() ?? [] }
        privacyWatch.providers.agents = { [weak self] in self?.localAgentPanes() ?? [] }
        retargetPaneProcesses(endpoint)
        primaryMachine.macOSWaits = { [weak self] in self?.privacyWatch.panes ?? [] }
        // A scripted launch never reads this Mac's own pressure or swap: a strip that came up in the middle of a check would shift every later step. `MemoryLineCheck` injects what it needs.
        if config.isScriptedLaunch || config.runsInBackground { memoryLine.providers.level = { .normal }; memoryLine.providers.swapUsed = { nil } }
        privacyWatch.$panes.dropFirst().sink { [weak self] _ in
            self?.objectWillChange.send()
            DispatchQueue.main.async { self?.refreshDockBadge(); self?.controlObserve(); self?.nativeReader.bar?.refresh(); self?.watch.refreshBars() }
        }.store(in: &cancellables)
        sleepRefreshTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSleepStatus() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appResigned() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appBecameActive() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.wokeFromSleep() }
        }
        DispatchQueue.main.async { self.snapshotChanged() }
        Task { @MainActor [weak self] in await self?.sleep.refresh() }
        dictation.nameSources = { [weak self] shown in self?.dictationNames(shownSession: shown) ?? DictationNameSources() }
    }

    /// What the recognizer is told besides the reader's registered session names: the agent of the conversation the box is on (else the selected agent), then Herdr's agents (the
    /// sidebar's order), Herdr's session, and the projects (workspace labels and the folders the agents work in).
    func dictationNames(shownSession: String?) -> DictationNameSources {
        let shown = (shownSession ?? "").isEmpty ? nil : shownSession
        let f = fleet
        let agent = shown.flatMap { s in f.agents.first { a in guard let id = a.sessionID, !id.isEmpty else { return false }; return id.hasPrefix(s) || s.hasPrefix(id) } } ?? selectedAgent
        let ordered = f.rows
        return DictationNameSources(selected: agent?.name, agents: ordered.map(\.name), sessions: endpoint.session.isEmpty ? [] : [endpoint.session],
                                    projects: f.takingPart.flatMap { $0.snapshot.workspaces.map(\.label) } + ordered.map(\.cwdShort))
    }

    private func refreshSleepStatus() {
        Task { @MainActor [weak self] in await self?.sleep.refresh() }
    }

    /// Herdr's snapshot of the selected agent's machine (the first machine's when nothing is selected), with the agents at a permission prompt that Herdr did not call blocked shown as
    /// needing you. Everything that belongs to one machine reads this; what means "all machines" reads `fleet`.
    var snapshot: Snapshot { (machine(selectedRef?.machine) ?? machines.first)?.shownSnapshot ?? store.snapshot }
    var selectedAgent: Agent? { snapshot.agent(selectedRef) }
    var compareAgent: Agent? { fleet.agent(compareRef) }
    var waiting: [Agent] { fleet.waiting }
    var writesEnabled: Bool { client.writePolicy.allowsWrites(to: endpoint.session) }
    /// Whether Conn may write to this agent: sending is on for the agent's own machine. A machine that is not in the fleet is never writable.
    func writesEnabled(for ref: AgentRef) -> Bool { machine(ref.machine).map { $0.client.writePolicy.allowsWrites(to: ref, session: $0.endpoint.session) } ?? false }
    /// What the launch allows for the first machine's session (`--write`, `CONN_WRITE_SESSIONS`). The remembered choice comes on top (`restoreSending`).
    private var launchPolicy: WritePolicy { WritePolicy(writableSessions: config.writePolicy.writableSessions, machine: primaryMachineID) }
    /// The one place outside this file that replaces the first machine's client: its `Machine`, turning sending on or off.
    func replaceClient(_ c: HerdrClient) { client = c }
    var themeIsDark: Bool { (appearance ?? (NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light)) == .dark }
    var terminalTheme: TerminalTheme { themeIsDark ? .dark : .light }

    // MARK: Herdr session

    /// Listen to the current store: its changes redraw the views and drive the selection, and its link decides when streams come back.
    private func bindStore() {
        storeBag.removeAll()
        store.objectWillChange.sink { [weak self] _ in
            // snapshot changes arrive on the main queue; react after the new value is stored
            self?.objectWillChange.send()
            DispatchQueue.main.async { self?.snapshotChanged() }
        }.store(in: &storeBag)
        store.$link.removeDuplicates().sink { [weak self] link in DispatchQueue.main.async { self?.linkChanged(link) } }.store(in: &storeBag)
    }

    /// Let go of the Herdr session: stop its store, and clear everything tied to its pane ids (the selection, the recents, the histories, the control receipts, the client-focus
    /// state). A session's pane ids mean nothing in another, so none of it may outlive the session. A message still held for a pane is put back in the box rather than delivered
    /// to the same pane id of another session: it goes back in front of whatever was typed since, and the answer says so. What is left is the state of a launch that has no session
    /// yet: an endpoint with no name and a store that is not running. The Herdr client pane is the caller's to move or stop. The sessions ticked beside it are unloaded too, but for
    /// `keeping`, which a switch hands over so that their machines go on unbroken.
    @discardableResult
    func letGoOfSession(keeping: [String] = []) -> Bool {
        heldTimer?.invalidate(); heldTimer = nil
        var restoredHeld = false
        if let h = held, h.phase == .held {
            compose = compose.isEmpty ? h.text : h.text + " " + compose
            restoredHeld = true
        }
        held = nil
        setTickedSessions(tickedSessions.filter(keeping.contains))      // after the held message is taken back, so that the switch can say so
        store.stop()
        controls.forget(machine: primaryMachineID)
        herdrNavTask?.cancel(); herdrNavTask = nil
        herdrNavigating = false; herdrNavEndedAt = nil; herdrHighlightBeforeNav = nil
        herdrAdoptPending = false; clientFocus.reset()
        selectedRef = nil; compareRef = nil; selectedWorkspaceID = nil
        recents = []; askPane = nil; readerTargetSeen = nil
        primaryHistory = nil; secondaryHistory = nil
        syncSessions()            // nothing is selected, so no pane stream stays open
        let none = config.endpoint(forSession: "")
        endpoint = none
        client = HerdrClient(endpoint: none, writePolicy: launchPolicy)
        store = HerdrStore(client: HerdrClient(endpoint: none), machine: primaryMachineID)
        bindStore()
        wasLive = false
        promptWatch.retarget(client: HerdrClient(endpoint: none))
        retargetPaneProcesses(none)
        openAsks.setHerdrSession(nil)
        machine(primaryMachineID)?.forgetLiveness()
        return restoredHeld
    }

    /// A machine is leaving the fleet (a session unticked, slice H3d): nothing kept under its id may outlive it, because a session ticked later can be given the same id and holds the same
    /// pane ids. Its control receipts go, a message still held for one of its panes goes back in the compose box, and a question still open about it is taken away.
    func forgetMachine(_ id: MachineID) {
        controls.forget(machine: id)
        if let h = held, h.agent.machine == id, h.phase == .held {
            heldTimer?.invalidate(); heldTimer = nil
            compose = compose.isEmpty ? h.text : h.text + " " + compose
            held = nil
            toast("The message you were sending is back in the box")
        }
        if pendingStop?.id.machine == id { cancelStop() }
        if menuStopConfirming?.machine == id { cancelMenuStop() }
        if confirmSendingTo == id { confirmSendingTo = nil }
        if selectedRef?.machine == id { selectedRef = nil; selectedWorkspaceID = nil }
        if compareRef?.machine == id { compareRef = nil }
        if askPane?.machine == id { askPane = nil }
        recents.removeAll { $0.machine == id }
    }

    /// This Mac's panes, for the memory line and the macOS prompt mark, which both look up a pane's processes here: none when the first machine's Herdr is on another machine.
    private func localAgentPanes() -> [(id: String, name: String)] { endpoint.isRemote ? [] : primarySnapshot.agents.map { ($0.pane, $0.name) } }

    /// Both ask the Herdr session Conn shows for each pane's shell (`pane.process_info`, a read, through an observe-only client of its own). A session on another machine names processes that
    /// are not here, so it is never asked. What was measured or waiting under the session before is forgotten: pane ids repeat across sessions.
    private func retargetPaneProcesses(_ endpoint: HerdrEndpoint) {
        memoryLine.forgetAgents()
        privacyWatch.forgetWaits()
        var shell: @Sendable (String) -> Int32? = { _ in nil }
        if !endpoint.isRemote {
            let client = HerdrClient(endpoint: endpoint)
            shell = { id in (try? client.paneProcess(id))?.shellPID }
        }
        memoryLine.providers.paneShell = shell
        privacyWatch.providers.paneShell = shell
    }

    /// Point everything that belongs to one Herdr session at `name`: the store and its subscriptions, the client, the pane sources, the permission-prompt watch, the asks, and the Herdr
    /// client pane when it is running (`letGoOfSession` clears what was tied to the old one). Sending goes back to what the launch allowed (`--write`), plus the remembered choice when it
    /// was given for this very session, so a switch never carries "sending on" to a session the person did not turn it on for. `remember` saves `name` and the sessions ticked beside it
    /// (`SessionMemory`): only a person's own pick does (and a tick). Returns whether a held message was put back in the compose box.
    @discardableResult
    func connectSession(_ name: String, remember: Bool) -> Bool {
        let clientWasRunning = fallback.running
        // What is loaded beside it (slice H3d): a person's pick swaps or replaces the session shown, the launch rule reads the saved list.
        let shown: String? = sessionPhase == .connected ? endpoint.session : nil
        let saved = SessionMemory.load(from: Self.defaults, key: sessionMemoryKey)
        let ticked = remember ? LoadedSessions.afterPick(name, shown: shown, ticked: shown == nil ? Array(saved.dropFirst()) : tickedSessions)
            : LoadedSessions.atLaunch(remembered: saved, shown: name)
        let restoredHeld = letGoOfSession(keeping: ticked)
        let ep = config.endpoint(forSession: name)
        endpoint = ep
        client = HerdrClient(endpoint: ep, writePolicy: launchPolicy)
        restoreSending(primaryMachine)
        store = HerdrStore(client: HerdrClient(endpoint: ep), machine: primaryMachineID)
        bindStore()
        for p in [primary, secondary] { p.replaceSource(makeSource()) }
        promptWatch.retarget(client: HerdrClient(endpoint: ep))
        retargetPaneProcesses(ep)
        openAsks.setHerdrSession(name)
        sessionPhase = .connected
        sessionChooserShown = false
        store.start()
        setTickedSessions(ticked)       // after the new endpoint, so the session shown is never loaded twice
        probeCompatibility()
        if remember { rememberSessions(shown: name) }
        // The Herdr client pane follows: one that was running moves to the new session, and a launch that had none to attach to attaches now. A switch never starts a client that was not running.
        if clientWasRunning {
            fallback.stop(then: { [weak self] in self?.attachHerdrClient() })
        } else if attachWhenConnected {
            attachWhenConnected = false
            attachHerdrClient()
        }
        return restoredHeld
    }

    /// Where the remembered session list is kept: a launch on stand-ins has a list of its own, so a pick made in a `--fixture` run never replaces the real one.
    var sessionMemoryKey: String {
        config.fixture || config.socketDir != nil || config.herdrBin != nil ? SessionMemory.standInKey : SessionMemory.defaultsKey
    }

    // MARK: Herdr link and compatibility

    private func linkChanged(_ link: HerdrStore.Link) {
        let live = link == .live
        if !live && wasLive { outageOpen = true }
        if live && !wasLive {
            // Herdr is reachable (again): re-check the protocol, and bring pane streams back without waiting out their backoff.
            probeCompatibility()
            primary.restartIfNotLive(); secondary.restartIfNotLive()
            if outageOpen { outageOpen = false; reportReturn() }
        }
        wasLive = live
        refreshLadder()
    }

    func probeCompatibility() {
        guard !probing, sessionPhase == .connected else { return }
        guard !endpoint.isRemote else { applyVerdict(.ok); return }      // no local `herdr` to ask: the tunnel's ping answers (RemoteTunnelSupervisor)
        probing = true
        let ep = endpoint
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let status = HerdrCompatibility.probe(endpoint: ep)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.probing = false
                // The session changed while the check ran: its answer is about the old one. Ask again for the new one.
                guard self.endpoint == ep else { self.probeCompatibility(); return }
                // No answer is not a protocol problem: say what is missing instead of blaming the stream.
                let verdict = status.map { HerdrCompatibility.verdict(for: $0) }
                    ?? (ep.binaryPath == nil ? .textOnly("The herdr command was not found; panes show text") : .down("The herdr command did not answer; is the Herdr server running?"))
                self.applyVerdict(verdict)
            }
        }
    }

    private func applyVerdict(_ v: StreamVerdict) {
        // `--text-panes` pins the text path whatever the status check says; so does a remote machine (its panes are read with `pane.read`).
        let v: StreamVerdict = config.textPanes ? .textOnly("requested with --text-panes") : endpoint.isRemote ? .textOnly("this is a remote machine, so its panes are read as text") : v
        let changedKind = v.allowsStream != streamVerdict.allowsStream
        streamVerdict = v
        if changedKind {
            // A slot that shows an agent of another machine reads that machine's text, whatever this machine's verdict is.
            for (slot, p) in [(PaneSlot.primary, primary), (.secondary, secondary)] where (paneSlotMachine[slot] ?? primaryMachineID) == primaryMachineID { p.replaceSource(makeSource()) }
        }
        refreshLadder()
    }

    func makeSource() -> PaneStreamSource {
        streamVerdict.allowsStream ? ObserveProcessSource(endpoint: endpoint) : PaneReadSource(client: HerdrClient(endpoint: endpoint), interval: 1)
    }

    /// The observer command said the protocol is refused although the status check allowed it: fall back to text panes.
    private func streamRefused() {
        guard streamVerdict.allowsStream else { return }
        applyVerdict(.textOnly("Herdr refused the pane stream (protocol mismatch); panes show text until the server and client match"))
    }

    private func wokeFromSleep() {
        remote?.wake()
        // The sleep is over: its start is only meaningful to the outage this wake causes, not to one hours from now.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.sleptAt = nil }
        store.reconnectNow()
        fleetWoke()
        Task { await sleep.refresh() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.probeCompatibility()
            self?.primary.restartIfNotLive(); self?.secondary.restartIfNotLive()
        }
    }

    /// The Herdr server pays for every observed working pane (about 3 to 8 points of a core each), so panes nobody is
    /// looking at do not stream: after 30 s in the background they stop, and they restart (one full frame, about 80 ms) on return.
    func appResigned() {
        inactiveTimer?.invalidate()
        inactiveTimer = Timer.scheduledTimer(withTimeInterval: inactivePauseSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { guard let self = self else { return }; self.attentive = false; self.syncSessions() }
        }
    }

    func appBecameActive() {
        inactiveTimer?.invalidate()
        if !attentive { attentive = true; syncSessions() }
        openAsks.refresh()
        readFollowedEnterChoice()
    }

    func setWindowVisible(_ v: Bool) {
        guard v != windowVisible else { return }
        windowVisible = v
        syncSessions()
        lensChanged()
        if v { readFollowedEnterChoice() }
    }

    // MARK: selection

    func snapshotChanged() {
        for m in machines { m.noteLiveness() }       // when a machine stopped answering, for the window (slice H3b)
        observeSeen()
        let f = fleet
        // With other machines in the fleet the first pick waits for the first machine's first answer, so a launch opens on its focused agent and not on another machine's.
        let waitingForFirst = machines.count > 1 && primaryMachine.link == .connecting
        if (selectedRef == nil || f.agent(selectedRef) == nil) && !waitingForFirst {
            // The first pick is only a highlight: it must not change the view the launch opened on. It is the first machine's focused agent, else the top of the merged order.
            // A selection that went away stays on its machine while that has an agent: the view, and so the client in use, follows the selection.
            let home = selectedMachine.shownSnapshot, first = primarySnapshot
            let beside = f.rows.first { $0.machine == selectedRef?.machine }
            if let a = home.agent(home.focusedPaneID) ?? beside ?? first.agent(first.focusedPaneID) ?? f.rows.first { highlight(a.id) }
        }
        if let c = compareRef, f.agent(c) == nil { compareRef = nil }
        if watchOn && watchSeedPending {
            let c = watchCandidates()
            if !c.isEmpty { watchSeedPending = false; watch.fill(with: c) }
        }
        syncSessions()
        followHerdrClientFocus()
        readerTargetMayHaveChanged()
        refreshDockBadge()
        watch.observeStates()
        controlObserve()
        nativeReader.bar?.refresh()
        watch.refreshBars()
    }

    func refreshDockBadge() {
        let n = waiting.count
        NSApplication.shared.dockTile.badgeLabel = n > 0 ? "\(n)" : ""
    }

    /// Streams run only for panes that are on screen: the window is visible and the Agent view is showing.
    /// The size is the pane's own (an observer cannot resize it), so the app asks Herdr for exactly that.
    func syncSessions() {
        let active = windowVisible && attentive && mode == .agent && !watchOn
        for (slot, session, ref) in [(PaneSlot.primary, primary, selectedRef), (.secondary, secondary, compareRef)] {
            pointSlot(slot, session, at: ref?.machine)
            let pane = active ? streamPane(ref) : nil
            session.configure(pane: pane, size: pane.flatMap { _ in ref.flatMap { machine($0.machine)?.shownSnapshot.paneSizes[$0.pane] } })
        }
        // A history belongs to the pane it was opened for: another agent in the column shows live again.
        if let h = primaryHistory, h.ref != selectedRef { primaryHistory = nil }
        if let h = secondaryHistory, h.ref != compareRef { secondaryHistory = nil }
    }

    /// The Herdr pane id a pane slot opens for an agent: the agent must be on a machine of the fleet. The first machine's panes are streamed; another machine's are read as text (`pointSlot`).
    func streamPane(_ ref: AgentRef?) -> String? { ref.flatMap { machine($0.machine) != nil ? $0.pane : nil } }

    /// Make this the selected agent (sidebar highlight, recents, reader pin) without choosing a view.
    func highlight(_ ref: AgentRef, pin: Bool = true) {
        guard let a = fleet.agent(ref) else { return }
        ext.leaveCentre()
        recordVisit(ref)
        selectedRef = ref
        selectedWorkspaceID = a.workspaceID
        syncSessions()
        if pin { askPane = nil; pinReader() }
    }

    private func recordVisit(_ ref: AgentRef) {
        if ref == compareRef { compareRef = selectedRef }
        if let cur = selectedRef, cur != ref { recents.removeAll { $0 == cur }; recents.insert(cur, at: 0) }
    }

    /// Open a session: Cmd+K, Cmd+1..9, Cmd+J, Cmd+[ and Cmd+], a sidebar click with no client attached, the menu-bar list. Where it
    /// lands is `ViewPolicy.action`: Cmd+K always shows it in the Herdr client view, and the rest do too unless the Agent view is on.
    /// A jump to a session shows the Herdr client view, which attaches its client (the lens rule) unless the owner stopped it.
    func select(_ ref: AgentRef, via jump: ViewPolicy.Jump = .other, pin: Bool = true) {
        guard let a = fleet.agent(ref) else { return }
        if a.machine == primaryMachineID { markSeen(a.pane) }            // a person's pick of a finished agent: that finish is seen (L16)
        let target = machine(a.machine) ?? primaryMachine
        // The embedded client is the first machine's and tab ids repeat across machines: a jump to another machine's agent drops a move still waiting.
        if target !== primaryMachine { lens.pendingMove = nil; lens.pendingTask?.cancel() }
        if watchOn {
            // Watch is on: the agent goes to a column by the column rule, and the view stays Watch.
            highlight(ref, pin: false)
            watchOpen(a)
            return
        }
        // Each machine has its own client: the jump moves the one of the agent's machine when it runs, and never starts one.
        // A machine with no client view (no tunnel and not the first: a stand-in) opens in the Agent view when that is enabled, whatever key asked, and otherwise
        // in the Herdr client view with the agent only highlighted.
        let hasNoClientView = target !== primaryMachine && target.tunnel == nil
        var action = viewPolicy.action(for: jump, clientRunning: clientTerminal(for: target)?.takesNavigation == true)
        if hasNoClientView { action = agentViewEnabled ? .showInAgentView : .showHerdrClientView }
        switch action {
        case .showInAgentView:
            highlight(ref, pin: pin)
            mode = .agent
        case .showHerdrClientView:
            // Queued first: showing the view attaches the client at once, and the move must already be waiting when it does.
            if target === primaryMachine { queueHerdrMove(to: .tab(a.tabID), label: a.name, workspace: a.workspaceID, pane: a.id) }      // the client goes to the row that was clicked once it is up
            mode = .herdr
            highlight(ref, pin: pin)
            if hasNoClientView {
                let shows = target.kind == .local ? "session \(endpoint.session)" : machineLabel(primaryMachineID)     // a ticked session of this Mac is not another machine
                toast("\(machineLabel(a.machine)) is not in the Herdr client view, which shows \(shows) only", detail: "Turn on the Agent view to read its agents here")
            }
        case .moveHerdrClient:
            ext.leaveCentre()
            mode = .herdr
            recordVisit(ref)
            moveHerdrClient(to: .tab(a.tabID), label: a.name, workspace: a.workspaceID, pane: a.id, on: target)
            syncSessions()
            if pin { askPane = nil; pinReader() }
        }
    }

    func selectTab(_ tab: HerdrTab) { if let a = snapshot.agent(inTab: tab.id) { select(a.id) } }

    func selectWorkspace(_ id: String) {
        selectedWorkspaceID = id
        if watchOn { return }     // a space is not a conversation: Watch keeps its columns
        if let a = snapshot.agents(in: id).first(where: { $0.id == selectedRef }) ?? snapshot.agents(in: id).first { select(a.id) }
    }

    /// The agents in the order the sidebar shows them and Cmd+1...9 follows: those that need you first (prompt waiting, then the
    /// newest ask), then the rest as `Snapshot.prioritized` orders them. Without asks (the reader is down) it is `prioritized`.
    var agentOrder: [Agent] { fleet.rows(asks: openAsks.visible()) }

    /// The agents that need the captain, as the AGENTS header counts them: prompt waiting, or an unread open ask (a read ask is not counted).
    var needYouCount: Int {
        fleet.needsYouCount(asks: openAsks.visible())
    }

    func selectNth(_ i: Int) { let list = agentOrder; if i < list.count { select(list[i].id) } }

    func cycle(_ delta: Int) {
        if let a = fleet.agent(after: selectedRef, offset: delta, asks: openAsks.visible()) { select(a.id) }
    }

    func jumpToWaiting() { jumpToNextWaiting() }

    func toggleCompare() {
        guard agentViewEnabled else { return }
        if compareRef != nil { compareRef = nil; syncSessions(); return }
        let f = fleet
        let other = recents.first { f.agent($0) != nil && $0 != selectedRef }
            ?? f.rows.first { $0.id != selectedRef }?.id
        compareRef = other
        syncSessions()
    }

    var readerVisible: Bool { showWeb && webTab == .reader && !watchOn }

    /// The reader conversation an agent stands for: the session Herdr names, else the one its open ask names. nil: the agent has no
    /// transcript yet (Herdr reports a session only once an integration has, so a pane started a moment ago has none).
    func readerSession(for agent: Agent) -> String? {
        let ask = openAsks.listed()[agent.id]?.session
        // Another machine's conversation opens only when the reader's merged list holds it for that machine (README "Machines"): else the Reader column says there is none, naming the machine.
        if isOnAnotherMachine(agent) { return ReaderTarget.session(herdr: farHeld(agent.sessionID, on: agent.machine), ask: farHeld(ask, on: agent.machine), feed: nil) }
        return ReaderTarget.session(herdr: ownHeld(agent.sessionID), ask: ownHeld(ask), feed: ownHeld(feedSession(for: agent)))
    }

    /// `session` when the reader's list holds it for this machine, else nil.
    private func farHeld(_ session: String?, on machine: MachineID) -> String? { session.flatMap { farSessions.holds($0, on: machine) ? $0 : nil } }

    /// `session`, for an agent of the first machine (this Mac, or the machine of a `--remote` launch), unless the reader's list holds it for another machine: its page would be that machine's, and so would the page's Send.
    private func ownHeld(_ session: String?) -> String? { session.flatMap { (farSessions.conversation($0)?.machine ?? primaryMachineID) == primaryMachineID ? $0 : nil } }

    /// The conversations of other machines the reader's merged list holds, as last read (`takeIndex`). Empty without a link: then no agent of another machine opens one.
    @Published private(set) var farSessions = FarSessions()
    /// Whether the Reader column shows the lite page for a conversation of another machine, in place of the view this Mac's conversations are on.
    @Published private(set) var readerShowsFar = false

    /// The reader's list of other machines' conversations changed: the selected agent's may be on it now, and the Reader column follows without a click. A column made with the native
    /// reader before the list was read becomes a web one.
    func takeFarSessions(_ sessions: FarSessions) {
        guard sessions != farSessions else { return }
        let before = selectedAgent.flatMap { readerSession(for: $0) }
        farSessions = sessions
        watch.dropNativePanesNeedingWebPage()
        let now = selectedAgent.flatMap { readerSession(for: $0) }
        if now != before { pinReader() }
        else if let now, readerVisible, !readerShowsFar, needsFarView(now), StarSelection.matches(conv: now, shown: readerShownSession) { showInReader(now) }
        readerTargetMayHaveChanged()
    }

    /// The conversation the reader's glance feed says an agent's live pane runs, asked only when Herdr names no session for the agent (a Claude session under a config folder with no
    /// Herdr hook, such as `~/.claude-personal-2`): the feed names the pane by its name and Herdr session, so the name counts only when one live conversation carries it and one
    /// agent of this Herdr session has it (`ReaderPanes`); with two of either, the name does not say which pane runs which conversation.
    private func feedSession(for agent: Agent) -> String? {
        guard agent.sessionID == nil, agent.machine == primaryMachineID, primarySnapshot.agents.filter({ $0.name == agent.name }).count == 1 else { return nil }
        return stars.panes.session(label: agent.name, herdr: endpoint.session, machine: agent.machine)
    }

    /// The Reader column has nothing for the selected agent: it says so instead of staying on the conversation of the agent chosen
    /// before, which would read as this agent's transcript.
    var readerHasNoTranscript: Bool {
        guard readerFollows, !watchOn, let a = selectedAgent else { return false }
        return readerSession(for: a) == nil
    }

    /// The conversation the selected agent stood for when last looked at, so a session that appears later (Herdr reports one once an
    /// integration has, or an open ask names one) reaches the reader without another click.
    private var readerTargetSeen: (pane: AgentRef, session: String?)?

    private func readerTargetMayHaveChanged() {
        guard let a = selectedAgent else { readerTargetSeen = nil; return }
        let now = readerSession(for: a)
        defer { readerTargetSeen = (a.id, now) }
        if let seen = readerTargetSeen, seen.pane == a.id, seen.session != now { pinReader() }
    }

    /// Whether the Reader column shows this conversation on the lite page. The embedded page lists this Mac's conversations only, and a far agent opens on the web page also with the native reader on (README
    /// "Other machines' conversations").
    private func needsFarView(_ session: String) -> Bool { farSessions.conversation(session) != nil && (nativeReaderOn || !web.livePage) }

    /// Every move of the Reader column to a conversation (an agent selection, an ask, a star, a session link) goes through here: to the
    /// native reader when its setting is on, else to the reader's web page. With the setting on the column makes a web page only for another machine's conversation.
    func showInReader(_ session: String, message: String? = nil) {
        let far = needsFarView(session)
        if far != readerShowsFar { readerShowsFar = far }
        if nativeReaderOn && !far { nativeReader.show(session: session, message: message) } else { readerColumnBox.pin(sessionID: session, message: message) }
    }

    /// The web view of the Reader column: the reader's page, or the lite page while a conversation of another machine is on it.
    var readerColumnBox: WebBox { readerShowsFar ? web.farReaderBox : web.box(.reader) }

    /// The conversation the Reader column shows now (the native reader's, or the web page's address).
    var readerShownSession: String? { nativeReaderOn && !readerShowsFar ? nativeReader.session : readerColumnBox.shownSession }

    /// "Open the reader pinned to the selected pane": debounced, because every pin is a page load.
    func pinReader() {
        pinWork?.cancel()
        guard readerFollows, readerVisible, let a = selectedAgent else { return }
        // The reader was just opened on this agent's ask: a pin to its newest turn would take it away again.
        if askPane == a.id { return }
        // No conversation to show: the column's own notice covers the page (`readerHasNoTranscript`), and nothing is pinned.
        guard let session = readerSession(for: a) else { return }
        let w = DispatchWorkItem { [weak self] in self?.showInReader(session) }
        pinWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }

    /// The pane whose open ask the reader was last opened on (a click on its row). While that agent stays selected, the pin that
    /// follows an agent selection leaves the reader where it is; choosing an agent again (`select` with a pin) lets it follow.
    private var askPane: AgentRef?

    /// A click on an agent row that has an ask: open the reader column on the reply that asks (`#s=<session>&m=<message>`; the reader
    /// scrolls to the reply and flashes it once). The column is shown if it was hidden, and the Reader tab comes to the front.
    @discardableResult
    func openAsk(_ ask: OpenAsk) -> Bool {
        pinWork?.cancel()
        // An ask of another machine opens only when the reader's list holds its conversation for that machine: else the row opens as one without an ask does (`sidebarOpenAgent`), and the ask stays unread until it is marked.
        if ask.machine != primaryMachineID && !farSessions.holds(ask.session, on: ask.machine) { return false }
        if ask.machine == primaryMachineID && ownHeld(ask.session) == nil { return false }
        // Watch has no Reader column: choosing the agent already put its conversation in a column, on the asking reply (`watch.openAskTurnID`).
        if watchOn { return true }
        askPane = ask.ref
        if !showWeb { showWeb = true }
        if webTab != .reader { webTab = .reader }
        showInReader(ask.session, message: ask.message)
        return true
    }

    /// Like `openAsk`, but the reader column shows the ask's answer sheet (`sheet`, the address `ReaderPage.sheetAddress` built) instead of the reply.
    func openAskSheet(_ ask: OpenAsk, at sheet: URL) {
        pinWork?.cancel()
        askPane = ask.ref
        if !showWeb { showWeb = true }
        if webTab != .reader { webTab = .reader }
        web.box(.reader).show(address: sheet)
    }

    /// Show one conversation in the normal reader, leaving Watch if it is on (a Cmd-click on a session link in a Watch column). The
    /// reader is pinned to it the way an ask row pins it: the agent selection's own pin is cancelled and does not run again while
    /// that agent stays selected, so the reader stays on this conversation until another agent is chosen.
    func openSessionInReader(_ session: String, message: String? = nil) {
        guard WatchAddress.validSession(session) else { return }
        pinWork?.cancel()
        askPane = selectedRef
        if watchOn { watchOn = false }      // lets go of the columns and schedules the selected agent's pin: dropped just below
        pinWork?.cancel()
        if !showWeb { showWeb = true }
        if webTab != .reader { webTab = .reader }
        showInReader(session, message: message)
    }

    /// A Watch column that opens a conversation with an open ask (a click on its row, or any way of choosing the agent) opens on the
    /// asking reply: the lite page scrolls to it and outlines it. Folded (older) asks count as none, as on the rows.
    func wireWatchAsks() {
        watch.openAskTurnID = { [weak self] session in
            guard let self = self else { return nil }
            return self.openAsks.shown().values.first { $0.session == session && ($0.machine == self.primaryMachineID ? self.ownHeld(session) != nil : self.farSessions.holds(session, on: $0.machine)) }?.message
        }
    }

    /// The ask an agent's row shows now (nil: no ask, an older one still folded away, or one already read and not listed).
    func ask(for agent: Agent) -> OpenAsk? { openAsks.shown()[agent.id] }

    /// Where the asks come from: `CONN_OPEN_ASKS_URL` (an address or a `file:` one), else the fixture's invented list, else the
    /// reader's own endpoint, asked from inside the Reader web view because the route needs the token that only the reader page
    /// holds (the page is loaded in the background if the Reader pane was never shown). `herdrSession` is the Herdr session Conn is
    /// attached to: the reader names the session of each pane, and an ask for another one is not ours. With the native reader on (`nativeReader` not nil) the
    /// question goes through its own source and no reader page is made for it (`NativeAsksSource`); the store feed keeps that source as its fallback. The source is chosen once at launch from the setting, so a change takes effect on relaunch.
    static func makeOpenAskStore(config: AppConfig, env: [String: String], web: WebHub, nativeReader: ReaderModel? = nil, fixtureDir: URL?, herdrSession: String?) -> OpenAskStore {
        // A fixture launch keeps its read marks apart from the real ones (as it does the starred order).
        let readKey = config.fixture ? "conn.asks.read.fixture" : "conn.asks.read"
        if let u = env["CONN_OPEN_ASKS_URL"], !u.isEmpty, let url = URL(string: u) {
            return OpenAskStore(url: url, herdrSession: herdrSession, rebaseToNow: config.fixture, defaults: AppModel.defaults, readKey: readKey)
        }
        if config.fixture { return OpenAskStore(url: fixtureDir?.appendingPathComponent("open-asks.json"), herdrSession: herdrSession, rebaseToNow: true, defaults: AppModel.defaults, readKey: readKey) }
        // The reader store's feed (S2b), off unless asked for: `CONN_ASKS_FROM_STORE=1`, or the preference `conn.asks.fromStore`. The reader's old route stays as its fallback.
        if askFlagOn(env["CONN_ASKS_FROM_STORE"]) || AppModel.defaults.bool(forKey: "conn.asks.fromStore") {
            let feed = OpenAskStore.StoreFeed(feedURL: OpenAsksSource.storeFeedURL(environment: env), spoolURL: OpenAsksSource.storeSpoolURL(environment: env),
                                              fallback: NativeAsksSource.make(reader: nativeReader) ?? { @MainActor [web] in await web.fetchOpenAsks(loadIfNeeded: false) })   // a loaded page only: the flag's point is that Conn holds no reader page for its asks
            return OpenAskStore(storeFeed: feed, herdrSession: herdrSession, defaults: AppModel.defaults, readKey: readKey)
        }
        return OpenAskStore(source: NativeAsksSource.make(reader: nativeReader) ?? { @MainActor [web] in await web.fetchOpenAsks() }, herdrSession: herdrSession, defaults: AppModel.defaults, readKey: readKey)
    }

    /// A flag value that means on: `1`, `true`, `yes`, `on` (any case).
    static func askFlagOn(_ value: String?) -> Bool { ["1", "true", "yes", "on"].contains((value ?? "").lowercased()) }

    /// The Reader pane's row of starred sessions: open this conversation in the reader (the pin path an agent selection uses,
    /// so the reader loads it with its `#s=` address). The one on screen is left alone: opening it again would reload the page.
    func openStarred(_ conv: String) {
        if watchOn { watch.open(session: conv); return }
        guard !StarSelection.matches(conv: conv, shown: readerShownSession) else { return }
        if webTab != .reader { webTab = .reader }
        // Leaving another machine's view puts the native column back, and its appear pin would take the reader to the selected agent again: hold it, as an ask row does.
        if nativeReaderOn && readerShowsFar { pinWork?.cancel(); askPane = selectedRef }
        showInReader(conv)
    }

    /// The agent that runs the conversation a session id belongs to: the agent whose `agent_session` is that id, or any other id of the same conversation (a column or a star can hold an
    /// older id from before a `/clear`, while Herdr names the newest). Chains come from the reader's glance feed; without it ids match as they are.
    func agent(forSession session: String) -> Agent? {
        if let far = farSessions.conversation(session) { return farAgent(running: far) }
        let chains = stars.chains
        if let a = fleet.agents.first(where: { a in a.sessionID.map { chains.same($0, session) } ?? false }) { return a }
        // An agent Herdr names no session for runs the conversation the reader's feed says its pane does (`ReaderPanes`): found by the pane's name, and only when one agent has it.
        guard let pane = stars.panes.pane(runningSession: session), pane.herdr == endpoint.session, pane.machine == .local else { return nil }
        let named = primarySnapshot.agents.filter { $0.name == pane.label }
        return named.count == 1 && named[0].sessionID == nil ? named[0] : nil
    }

    /// The agent of another machine that runs a conversation the reader lists for that machine: the one Herdr names any of its ids for, else the one whose open ask names one.
    private func farAgent(running far: FarSessions.Conversation) -> Agent? {
        let agents = fleet.agents.filter { $0.machine == far.machine }, asks = openAsks.listed()
        return agents.first { $0.sessionID.map(far.matches) ?? false } ?? agents.first { asks[$0.id].map { far.matches($0.session) } ?? false }
    }

    /// Names of the agents by session id, for the starred sessions an agent runs now.
    var agentNamesBySession: [String: String] {
        Dictionary(fleet.agents.compactMap { a in
            a.sessionID.flatMap { id in (farSessions.conversation(id)?.machine ?? a.machine) == a.machine ? (id, a.name) : nil }
        }, uniquingKeysWith: { first, _ in first })
    }

    /// The starred reader sessions no agent runs, in the order of the row, named as the chips are: Cmd+K and the Watch bar offer them, because the sidebar lists agents and has no
    /// row to click for one (a Craft Anything build runs Claude Code in no Herdr pane). A star an agent runs is placed through the agent.
    var starredWithoutAgent: [StarredChoice] {
        let names = agentNamesBySession
        return StarredChoices.withoutAgent(order: stars.order, hasAgent: { agent(forSession: $0) != nil }, label: { stars.label(for: $0, agentNames: names) })
    }

    func reloadWeb() { web.allBoxes.forEach { $0.reload() }; watch.reloadAll() }

    // MARK: Watch

    /// Watch was turned on (a `--watch` launch) before Herdr's first snapshot arrived: the columns are filled when it does.
    private var watchSeedPending = false

    private func watchChanged() {
        watch.active = watchOn
        if watchOn {
            pinWork?.cancel()
            // Watch opens on the setup it was left in: kept while another view was shown, and across launches (`WatchModel.setups`). A
            // session that no longer exists leaves its column free, and only free columns the person did not choose (none at all, or
            // the ones that session left) are filled from the sidebar's order; a column the person closed stays closed.
            let gone = watch.pruneGone()
            if !gone.isEmpty { toastWatchGone(gone) }
            let needsFill = watch.layout.openCount == 0 || !gone.isEmpty
            watchSeedPending = needsFill && watchCandidates().isEmpty
            if needsFill { watch.fill(with: watchCandidates()) }
        } else {
            watchSeedPending = false
        }
        syncSessions()
        if !watchOn { pinReader() }
        objectWillChange.send()
    }

    /// The sessions Watch opens on, best first: the selected agent (else Herdr's focused one), then the agents in the sidebar's order (needs you first).
    func watchCandidates() -> [String] {
        ((selectedAgent ?? snapshot.agent(snapshot.focusedPaneID)).flatMap(watchConversation).map { [$0] } ?? []) + agentOrder.compactMap(watchConversation)
    }

    /// The reader conversation an agent shows in a Watch column: the session its open ask names (the reader's own id for the pane's
    /// conversation, which can be a later session of a /clear chain than the one Herdr names, and is the one the asking reply is in),
    /// else the session Herdr names for it.
    private func watchConversation(_ a: Agent) -> String? {
        let ask = openAsks.listed()[a.id]?.session
        if isOnAnotherMachine(a) { return farHeld(ask, on: a.machine) ?? farHeld(a.sessionID, on: a.machine) }
        return ownHeld(ask) ?? ownHeld(a.sessionID) ?? ownHeld(feedSession(for: a))
    }

    /// An agent chosen while Watch is on. An agent with no conversation in the reader (neither Herdr nor an open ask names a session
    /// for it) has nothing to show in a column.
    private func watchOpen(_ a: Agent) {
        guard let sid = watchConversation(a) else {
            toast(isOnAnotherMachine(a) ? "No transcript from \(machineLabel(a.machine)) here yet" : "\(privacy ? "That agent" : a.name) has no conversation in the reader")
            return
        }
        if watch.open(session: sid) == nil { toast("That conversation cannot be opened in a column") }
    }

    /// Choose how many columns Watch has (1 to 4, remembered). More columns are filled from the sidebar's order.
    /// Each count opens on its own last setup (`WatchSetups`); a count never used is filled from the sidebar's order, as are the columns
    /// of a remembered setup whose session no longer exists.
    func setWatchCount(_ n: Int) {
        let change = watch.setCount(n)
        if !change.gone.isEmpty { toastWatchGone(change.gone) }
        if watchOn && ((change.grew && !change.restored) || !change.gone.isEmpty) { watch.fill(with: watchCandidates()) }
    }

    // MARK: history view (the toggle that stands in for scrollback)

    func history(for slot: PaneSlot) -> PaneHistory? { slot == .primary ? primaryHistory : secondaryHistory }

    private func ref(for slot: PaneSlot) -> AgentRef? { slot == .primary ? selectedRef : compareRef }

    /// Swap the live pane for its history, or back. The stream keeps running underneath, so going back is instant.
    func toggleHistory(_ slot: PaneSlot = .primary) {
        if history(for: slot) != nil { closeHistory(slot) } else { openHistory(slot) }
    }

    func openHistory(_ slot: PaneSlot = .primary) {
        guard !privacy, mode == .agent, history(for: slot) == nil, let id = ref(for: slot), let a = fleet.agent(id) else { return }
        let h = PaneHistory(ref: id, agentName: a.name)
        if slot == .primary { primaryHistory = h } else { secondaryHistory = h }
        loadHistory(h)
    }

    func closeHistory(_ slot: PaneSlot = .primary) {
        if slot == .primary { primaryHistory = nil } else { secondaryHistory = nil }
        // Back to live: SwiftTerm draws from a display-link tick, so ask for the draw now instead of waiting for one.
        (( slot == .primary ? primary : secondary).engine as? SwiftTermEngine)?.view.nudgeDisplay()
    }

    func refreshHistory(_ slot: PaneSlot = .primary) {
        guard let h = history(for: slot) else { return }
        h.phase = .loading
        loadHistory(h)
    }

    /// `pane.read` with source recent, plain text, the newest 3000 lines (scrollback plus the screen). Read-only.
    private func loadHistory(_ h: PaneHistory) {
        guard let pane = streamPane(h.ref), let m = machine(h.ref.machine) else { h.phase = .failed("This agent's machine is not in the fleet"); return }
        let c = HerdrClient(endpoint: m.endpoint)
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak h] in
            let r: Result<String, Error> = Result { try c.readPane(pane, source: .recent, ansi: false, lines: 3000) }
            DispatchQueue.main.async {
                guard let self = self, let h = h, !self.privacy, self.primaryHistory === h || self.secondaryHistory === h else { return }
                switch r {
                case .success(let t): h.phase = .ready(t); h.loadedAt = Date()
                case .failure(let e): h.phase = .failed("\(e)")
                }
            }
        }
    }

    // MARK: compose: the one write path

    var composeText: String { compose.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Why the text in the box cannot be sent, if it cannot (shown under the box).
    var composeProblem: String? { composeText.isEmpty ? nil : ComposePolicy.problem(for: composeText) }

    /// Moves the text into a short undo window, then delivers it with `pane.send_input` (text, then Enter).
    func send() {
        guard selectedWritesEnabled else { toast("Writes to \(sendingName(selectedMachine.id)) are off"); return }
        let text = composeText
        if let why = ComposePolicy.problem(for: text) { if !text.isEmpty { toast(why) }; return }
        guard let a = selectedAgent else { return }
        guard writesEnabled(for: a.id) else { toast("Sending to \(a.name) is off"); return }
        compose = ""
        let h = HeldMessage(text: text, agentName: a.name, agent: a.id, secondsLeft: holdSeconds, phase: .held)
        heldTimer?.invalidate()
        if holdSeconds <= 0 { held = h; deliver(h); return }
        held = h
        heldTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self = self, var h = self.held, h.phase == .held else { t.invalidate(); return }
                h.secondsLeft -= 1
                self.held = h
                if h.secondsLeft <= 0 { t.invalidate(); self.deliver(h) }
            }
        }
    }

    func undoHeld() {
        guard var h = held, h.phase == .held else { return }
        heldTimer?.invalidate()
        compose = h.text
        h.phase = .undone
        held = h
        clearHeld(after: 2)
    }

    private func deliver(_ h: HeldMessage) {
        var m = h
        m.phase = .sending
        held = m
        // The client of the machine the message was written for, as its policy is now: sending turned off during the undo window refuses it.
        let c = machine(h.agent.machine)?.client
        // The message ends with Enter, which can answer the dialog on the agent's screen: the line under the answer strip is withdrawn as for a key.
        let watch = machine(h.agent.machine)?.promptWatch
        watch?.holdChoice(of: h.agent.pane)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: Result<Void, Error> = Result {
                guard let c = c else { throw HerdrError.unreachable("its machine is not in Conn") }
                try c.sendInput(pane: h.agent.pane, text: h.text, keys: ["Enter"])
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let watch = watch { self.releaseEnterChoice(watch, agent: h.agent) }
                switch result {
                case .success:
                    m.phase = .sent
                    self.held = m
                    self.clearHeld(after: 2.5)
                case .failure(let e):
                    // Nothing is lost: the text goes back into the box.
                    if self.compose.isEmpty { self.compose = h.text }
                    // Name the machine as the person knows it, never the tunnel's own session name.
                    if let refusal = e as? HerdrError, case .writeRefused = refusal { m.phase = .failed("sending to \(self.sendingName(h.agent.machine)) is off") }
                    else { m.phase = .failed("\(e)") }
                    self.held = m
                    self.clearHeld(after: 8)
                }
            }
        }
    }

    private func clearHeld(after s: Double) {
        let snapshot = held
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in if self?.held == snapshot { self?.held = nil } }
    }

    // MARK: pane text size

    func zoomPane(_ direction: Int) { setPaneZoom(PaneFit.stepZoom(paneZoom, direction: direction)) }
    func resetPaneZoom() { setPaneZoom(1) }

    func setPaneZoom(_ z: Double, remember: Bool = true) {
        let z = PaneFit.clampedZoom(z)
        guard z != paneZoom else { return }
        paneZoom = z
        if remember { Self.defaults.set(z, forKey: Self.zoomKey) }
        toast(z == 1 ? "Text fits the pane" : "Text \(Int((z * 100).rounded()))% of the fit")
    }

    func toast(_ s: String, detail: String? = nil) {
        toastText = s
        toastDetail = detail
        DispatchQueue.main.asyncAfter(deadline: .now() + (detail == nil ? 2.2 : 3.0)) { [weak self] in
            if self?.toastText == s { self?.toastText = nil; self?.toastDetail = nil }
        }
    }

    // MARK: Editor: folders and files from outside

    /// Paths from the `conn` command, Finder (Open With, a drop on the Dock icon), a drop on the window or a menu: the Editor view
    /// shows them (README "Opening a folder from the terminal").
    func openFromOutside(_ urls: [URL]) {
        mode = .editor
        editor.openFromOutside(urls)
        // The Reader column stays beside what was asked for (the owner, 2026-11-07: `conn .` "should open the current window and keep the reader view,
        // not closing it"). The width rule would otherwise send it aside the moment the Explorer shows (at 1459 pt the editor is 476 pt wide), so a
        // request from outside shows it the way the Reader toggle does when it is stepped aside: kept until the room is back. A Reader the person
        // turned off stays off.
        if showWeb { readerForced = true; updateReaderLayout() }
    }

    /// A click on a file the reader's page names (`.file-ref[data-path]`): the Editor view opens it in this window, as `conn <path>` would. A path that is not absolute,
    /// is gone or is not a regular file opens nothing and says so in a notice.
    func openReaderFile(_ path: String) {
        switch ReaderFileRef.check(path) {
        case .open(let url): openFromOutside([url])
        case .refused(let name, let reason):
            let n = ReaderFileRef.notice(name: name, reason: reason)
            toast(n.title, detail: n.detail)
        }
    }

    /// Right-click an agent: its working folder in the Explorer.
    func openWorkingFolder(of agent: Agent) {
        guard let folder = localFolder(of: agent) else { return }
        openFromOutside([URL(fileURLWithPath: folder)])
    }

    /// The window's width changed, or something that decides whether the Reader has room (the view, the Explorer, the sidebar).
    func updateReaderLayout(windowWidth w: CGFloat? = nil) {
        if let w = w { windowWidth = w }
        let needsRoom = mode == .editor && !watchOn && showWeb
            && ExplorerLayout.readerStepsAside(windowWidth: Double(windowWidth), sidebarVisible: sidebarVisible, explorerVisible: explorerVisible,
                                               explorerWidth: explorerWidth, readerWidth: Double(webWidth))
        let aside = needsRoom && !readerForced
        if aside != readerSteppedAside { readerSteppedAside = aside }
        if !needsRoom && readerForced { readerForced = false }
    }

    // MARK: footprint line shown in the status bar

    func updateStats() {
        var pids: [(String, pid_t)] = [("app", getpid())]
        if let p = primary.processID { pids.append(("pane", p)) }
        if let p = secondary.processID { pids.append(("pane", p)) }
        for b in web.allBoxes + Array(watch.boxes.values) { if let p = b.pid { pids.append(("web", p)) } }
        var parts: [String: UInt64] = [:]
        for (label, pid) in pids { if let u = ProcessUsage.read(pid) { parts[label, default: 0] += u.footprint } }
        let c = cpu.sample(pids: pids.map { $0.1 }, minWindow: 2)
        if c > 0 || lastCPUPercent == 0 { lastCPUPercent = c }
        func mb(_ v: UInt64?) -> String { String(format: "%.0f MB", Double(v ?? 0) / ProcessUsage.mebibyte) }
        var line = "app \(mb(parts["app"]))"
        if let p = parts["pane"] { line += " · pane streams \(mb(p))" }
        if let w = parts["web"] { line += " · web content \(mb(w))" }
        line += String(format: " · CPU %.1f%%", lastCPUPercent)
        // The line says where the trial's memory log goes, or, when the live page was asked for, that there is none (`ReaderPage.footprintStatus`).
        if let said = ReaderPage.footprintStatus(logPath: footprintLogPath, setting: readerLivePageSetting, scripted: config.isScriptedLaunch) { line += " · " + said }
        statsLine = line
        logFootprint(app: parts["app"] ?? 0, web: parts["web"] ?? 0)
        refreshLadder()
        Task { await memoryLine.beat() }
        privacyWatch.beat()
    }

    /// The footprint log (README "The Reader view on the live page", the week's trial): one line every `CONN_FOOTPRINT_LOG_EVERY` seconds (default 600: WebKit frees the pages it leaves late and at irregular times, so
    /// one reading an hour is not the level) with the Reader view's web process footprint and CPU time, to the file `CONN_FOOTPRINT_LOG` names or, for an app opened from the Dock or Finder (which carries no shell
    /// variable), the saved preference `conn.reader.footprintLog`. With the live-page flag on or off (the day on the embedded page is the baseline), never in a scripted launch; it appends numbers, never page text,
    /// and the file is made readable by its owner alone. The status bar says which file it writes (or, with the flag on, that there is none), so a week is not spent with no log.
    var footprintLogPath: String? {
        ReaderPage.footprintLogPath(environment: ProcessInfo.processInfo.environment["CONN_FOOTPRINT_LOG"], saved: UserDefaults.standard.string(forKey: ReaderPage.footprintLogKey), scripted: config.isScriptedLaunch)
    }

    private func logFootprint(app: UInt64, web: UInt64) {
        guard let path = footprintLogPath else { return }
        let every = Double(ProcessInfo.processInfo.environment["CONN_FOOTPRINT_LOG_EVERY"] ?? "") ?? 600
        let now = Date()
        if let last = footprintLoggedAt, now.timeIntervalSince(last) < every { return }
        footprintLoggedAt = now
        let reader = self.web.readerBox
        let pid = reader?.pid
        let usage = pid.flatMap { ProcessUsage.read($0) }
        let line = ReaderPage.footprintLine(epoch: Int(now.timeIntervalSince1970), live: self.web.livePage, readerPID: pid, readerBytes: usage?.footprint, readerCPUNanos: usage?.cpuNanos,
                                            webBytes: web, appBytes: app, shownSession: reader?.shownSession)
        ReaderPage.appendFootprint(line, to: path)
    }
    private var footprintLoggedAt: Date?

    /// Start the Herdr client pane. Its config is checked first (`HerdrClientConfig.resolve`); a config that fails the check
    /// stops the attach and says why, rather than starting a client that would read some other file.
    func attachHerdrClient() {
        lens.stoppedByPerson = false; lens.endedByItself = false      // Attach is the owner's word to start again
        // A remote machine's client is `attachRemoteClient`'s, from its own button: nothing attaches here, and nothing waits to.
        guard !endpoint.isRemote else { herdrClientError = "A remote machine's client view starts from its own Attach button"; return }
        // With no session connected there is nothing to attach to: a person's launch attaches as soon as one is chosen.
        guard sessionPhase == .connected else { attachWhenConnected = true; return }
        do {
            let clientConfig = try HerdrClientConfig.resolve(hideSidebar: hideHerdrSidebar, custom: config.clientConfigPath)
            herdrClientError = nil
            do { herdrKeymap = try HerdrClientKeymap.load(configPath: clientConfig); herdrKeymapProblem = nil }
            catch { herdrKeymap = nil; herdrKeymapProblem = "\(error)" }
            fallback.start(endpoint: endpoint, theme: terminalTheme, clientConfig: clientConfig)
            if !fallback.running { lens.endedByItself = true }      // no binary, a bad session name: not tried again until the view is hidden and shown again, or Attach
            DispatchQueue.main.async { [weak self] in self?.objectWillChange.send() }      // the menus (Take the Keyboard, Fit Fleet) are enabled by a running client
            // A new client opens on the workspace and tab Herdr last focused: show that in the sidebar.
            clientFocus.reset()
            // A sidebar click that brought the lens back moves the client once it is up, so the opening position is not adopted over it.
            if lens.pendingMove == nil { followHerdrClientFocus(adopt: true) }
        } catch {
            herdrClientError = "\(error)"
            lens.endedByItself = true          // a config Herdr would reject is shown and not retried by every later lens event
        }
    }

    // MARK: Herdr client navigation

    /// True while the Herdr client view is showing and the client of the selected agent's machine takes keys: the sidebar then
    /// moves that client instead of switching to the Agent view.
    var herdrClientDriving: Bool { mode == .herdr && !watchOn && clientTerminal(for: selectedMachine)?.takesNavigation == true }

    /// A click on a space in the sidebar.
    func sidebarOpenWorkspace(_ id: String) {
        guard herdrClientDriving else { selectWorkspace(id); return }
        ext.leaveCentre()
        let shown = selectedMachine        // the sidebar's spaces are this machine's
        moveHerdrClient(to: .workspace(id), label: shown.shownSnapshot.workspace(id)?.label ?? id, workspace: id, pane: nil, on: shown)
    }

    /// A click on an agent in the sidebar: its tab.
    /// A row with an open ask also opens the reader column on the reply that asks; a row without one does what it always did. `sheet`: the address of the ask's answer sheet, which the reader column shows
    /// instead of the reply (the system-wide key brings the captain to where the ask is answered).
    func sidebarOpenAgent(_ a: Agent, sheet: URL? = nil) {
        ext.leaveCentre()
        if a.machine == primaryMachineID { markSeen(a.pane) }
        let asking = ask(for: a)
        let target = machine(a.machine) ?? primaryMachine
        if mode == .herdr && !watchOn && clientTerminal(for: target)?.takesNavigation == true {
            moveHerdrClient(to: .tab(a.tabID), label: a.name, workspace: a.workspaceID, pane: a.id, on: target)
            // The reader follows the selection here too (a row with an ask opens it on the ask just below).
            if asking == nil { askPane = nil; pinReader() }
        } else {
            select(a.id, pin: asking == nil)
        }
        // Opening the ask is reading it. One that cannot be opened (another machine's, on a conversation the reader's list does not hold) leaves the row to open as any other.
        if let asking = asking {
            if let sheet = sheet, asking.machine == primaryMachineID { openAskSheet(asking, at: sheet); openAsks.markRead(asking) }
            else if openAsk(asking) { openAsks.markRead(asking) } else { askPane = nil; pinReader() }
        }
    }

    // MARK: waiting on a macOS prompt

    var macOSPromptWatchOn: Bool { PrivacyPromptWatch.isOn(Self.defaults) }

    /// Whether the agent's command waits on a macOS privacy dialog. The log that says so is this Mac's, so only the first machine's agents can.
    func isWaitingOnMacOS(_ agent: Agent) -> Bool { agent.machine == primaryMachineID && privacyWatch.panes.contains(agent.pane) }

    /// Start reading macOS's privacy log when the setting is on. A person's launch runs the real log program (or the stand-in `CONN_PRIVACY_LOG` names); a scripted launch runs only a stand-in, so no check
    /// reads this Mac's own log. A log that cannot start ends the watch quietly.
    func startPrivacyWatch() {
        privacyWatch.stop()
        guard macOSPromptWatchOn else { return }
        let stand = ProcessInfo.processInfo.environment["CONN_PRIVACY_LOG"].flatMap { $0.isEmpty ? nil : $0 }
        if config.runsInBackground || config.isScriptedLaunch { guard let stand = stand else { return }; privacyWatch.start(program: stand, arguments: PrivacyLog.streamArguments) }
        else { privacyWatch.start(program: stand ?? PrivacyLog.program, arguments: PrivacyLog.streamArguments) }
    }

    func setMacOSPromptWatch(_ on: Bool) {
        Self.defaults.set(on, forKey: PrivacyPromptWatch.settingKey)
        objectWillChange.send()
        if on { startPrivacyWatch() } else { privacyWatch.stop() }
    }

    // MARK: the system-wide key to the newest ask

    static let newestAskKeySetting = "conn.newestAsk.key"
    private static func savedNewestAskKey() -> NewestAskKey? { defaults.string(forKey: newestAskKeySetting).flatMap { NewestAskKey(defaultsString: $0) } }

    /// What the key did (a check reads it).
    enum NewestAskOutcome: Equatable {
        /// The newest unread ask of a live pane was opened; `sheet`: on its answer sheet.
        case ask(OpenAsk, sheet: Bool)
        /// No unread ask of this Mac, so the next agent waiting on the person was opened (Cmd+J's rule).
        case waiting
        case nothing
    }

    /// Whether this key may be the system-wide key now: Command held, not one of macOS's keys, not one of Conn's own.
    func verdict(for key: NewestAskKey) -> NewestAskKey.Verdict { key.validate(system: SystemShortcuts.reserved(), conn: ConnOwnKeys.all()) }

    /// Make the registration with the system match the setting: registered while a key is chosen, given back when it is off. A scripted launch never registers the person's saved key (the system's keys
    /// are the person's, not a test's); a check passes `scripted: true` for the one key of its own.
    func applyNewestAskKey(scripted: Bool = false) {
        guard let key = newestAskKey, scripted || !config.runsInBackground else { globalKey.unregister(); newestAskKeyOutcome = nil; return }
        newestAskKeyOutcome = globalKey.register(key) { [weak self] in self?.lastNewestAsk = self?.bringToNewestAsk() }
    }

    /// Choose the key, or nil to turn it off. A key another app holds is refused and the setting stays as it was; the outcome says so.
    @discardableResult
    func setNewestAskKey(_ key: NewestAskKey?, scripted: Bool = false) -> GlobalHotKey.Outcome? {
        let before = newestAskKey
        newestAskKey = key
        applyNewestAskKey(scripted: scripted)
        if let outcome = newestAskKeyOutcome, outcome != .registered {
            newestAskKey = before
            applyNewestAskKey(scripted: scripted)
            return outcome
        }
        if let key = key { Self.defaults.set(key.defaultsString, forKey: Self.newestAskKeySetting) } else { Self.defaults.removeObject(forKey: Self.newestAskKeySetting) }
        return newestAskKeyOutcome
    }

    /// The menu's line about the key.
    var newestAskKeyLine: String {
        guard let key = newestAskKey else { return "Key: off" }
        switch newestAskKeyOutcome {
        case .registered?: return "Key: \(key.display)"
        case .taken?: return "Key: \(key.display) (another app has it)"
        case .failed?: return "Key: \(key.display) (the system refused it)"
        case nil: return "Key: \(key.display)"
        }
    }

    /// The key went down. Bring Conn to the front (unless this is a background launch or `activate` is false), then open the newest unread ask of a live pane the way a click on its row does: the agent is selected,
    /// the ask is read, and the reader column shows the reply that asks, or the answer sheet when the ask has one. Only this Mac's asks: the reader column cannot open another machine's conversation. With no
    /// unread ask of this Mac the next agent that waits on the person opens (any machine), as Cmd+J does; with none a notice says so.
    @discardableResult
    func bringToNewestAsk(activate: Bool = true) -> NewestAskOutcome {
        if activate && !config.runsInBackground {
            NSApp.unhide(nil)
            NSApp.activate(ignoringOtherApps: true)
            if let w = Capture.mainWindow() ?? NSApp.windows.first(where: { $0.canBecomeMain }) { if w.isMiniaturized { w.deminiaturize(nil) }; w.makeKeyAndOrderFront(nil) }
        }
        if let ask = NewestAsk.pick(openAsks.visible().filter { $0.key.machine == primaryMachineID }, livePanes: Set(fleet.agents.map(\.id))), let agent = fleet.agent(ask.ref) {
            let sheet = ask.hasAnswerSheet && !watchOn && !nativeReaderOn ? ReaderPage.sheetAddress(besides: web.baseURL(.reader), session: ask.session) : nil
            sidebarOpenAgent(agent, sheet: sheet)
            return .ask(ask, sheet: sheet != nil)
        }
        if nextWaitingTarget() != nil { jumpToNextWaiting(); return .waiting }
        toast("Nothing is waiting on you")
        return .nothing
    }

    /// Type the keys that move the embedded client to `target` and confirm it got there (the sidebar, the lens and the Watch bar). The embedded client is the first
    /// machine's, so the move goes to that machine.
    func moveHerdrClient(to target: HerdrClientNavigation.Target, label: String, workspace: String, pane: AgentRef?) {
        guard let m = machine(primaryMachineID) else { return }
        moveHerdrClient(to: target, label: label, workspace: workspace, pane: pane, on: m)
    }

    /// Type the keys that move the embedded client of `machine` to `target` and confirm it got there, both from that machine's
    /// snapshot. Only that client moves: the keys go to its pty, and Herdr's session-wide focus commands are never called. The
    /// highlight moves at once and goes back if the client did not confirm, unless that would show another machine's client.
    private func moveHerdrClient(to target: HerdrClientNavigation.Target, label: String, workspace: String, pane: AgentRef?, on machine: Machine) {
        lens.pendingMove = nil; lens.pendingTask?.cancel()      // the newest click wins, also over one still waiting for the client to draw
        let other = machine.tunnel != nil ? remoteClients[machine.id] : nil
        // A move that cannot be planned still selects an agent of another machine than the one shown: the view follows the selection, so that
        // machine's client stays reachable.
        func selectAcrossMachines() {
            guard let p = pane, p.machine != selectedMachine.id else { return }
            selectedWorkspaceID = workspace
            selectedRef = p
            askPane = nil; pinReader()
        }
        guard let fb = clientTerminal(for: machine), let keymap = machine.tunnel == nil ? herdrKeymap : other?.keymap else {
            selectAcrossMachines()
            toast((machine.tunnel == nil ? herdrKeymapProblem : other?.keymapProblem) ?? "The Herdr client has not started."); return
        }
        let stages: [HerdrClientNavigation.Stage]
        do { stages = try HerdrClientNavigation.plan(to: target, in: machine.shownSnapshot, keymap: keymap) } catch { selectAcrossMachines(); toast("\(error)"); return }
        if !herdrNavigating { herdrHighlightBeforeNav = (selectedWorkspaceID, selectedRef) }
        let shownLabel = privacy ? "that item" : label
        selectedWorkspaceID = workspace
        if let p = pane { selectedRef = p }
        let reader = HerdrClient(endpoint: machine.endpoint)
        let readFocus: @Sendable () async -> HerdrClientNavigator.Focus? = {
            await Task.detached { (try? reader.snapshot()).map { HerdrClientNavigator.Focus(workspaceID: $0.focusedWorkspaceID, tabID: $0.focusedTabID) } }.value
        }
        let navigator = HerdrClientNavigator(send: { bytes in await MainActor.run { _ = fb.sendNavigation(bytes) } }, readFocus: readFocus)
        // The latest click wins, but a stage already typed finishes first, so two sequences never interleave in the pty.
        let previous = herdrNavTask
        previous?.cancel()
        herdrNavigating = true
        let task = Task { [weak self] in
            await previous?.value
            let outcome = await navigator.run(stages)
            guard let self = self, !Task.isCancelled else { return }
            self.herdrNavigating = false
            self.herdrNavEndedAt = Date()
            if outcome == .landed, pane == nil, let tab = await readFocus()?.tabID, let a = machine.shownSnapshot.agent(inTab: tab), a.workspaceID == workspace,
               self.selectedRef.map({ $0.machine == a.machine }) ?? true {
                self.selectedRef = a.id    // a space opens on its own current tab: highlight that tab's agent
            }
            if case .failed(_, _, let reason) = outcome {
                if let before = self.herdrHighlightBeforeNav, before.pane.map({ $0.machine == machine.id }) ?? true,
                   self.selectedRef.map({ $0.machine == machine.id }) ?? true {
                    if self.selectedWorkspaceID == workspace { self.selectedWorkspaceID = before.workspace }
                    if let p = pane, self.selectedRef == p { self.selectedRef = before.pane; self.askPane = nil; self.pinReader() }
                }
                self.toast("The Herdr client did not switch to \(shownLabel). \(reason).")
            }
        }
        herdrNavTask = task
    }

    /// Keep the sidebar in step with the client. Herdr reports one focus pointer for the whole session (the workspace and tab
    /// last selected by any attached client), not a position per client, so the sidebar follows a change only when the person
    /// just typed or clicked in the embedded client, or when the client has just attached. A change made on another screen
    /// while they are not using this client is left alone.
    private func followHerdrClientFocus(adopt requested: Bool = false) {
        // Only the client of this Mac is followed: the pointer read here is this session's.
        guard herdrClientDriving, selectedMachine === primaryMachine else { return }
        // A client attached at launch starts before the first snapshot has arrived: its opening position is adopted once there is one.
        if requested { herdrAdoptPending = true }
        let adopt = herdrAdoptPending
        if adopt && primarySnapshot.focusedWorkspaceID != nil && primarySnapshot.focusedTabID != nil { herdrAdoptPending = false }
        let settled = !herdrNavigating && (herdrNavEndedAt.map { Date().timeIntervalSince($0) > 1.5 } ?? true)
        // The lens is the only Herdr client (decision P2), so it follows every change of the pointer (a click inside the screen, a key, another tool's focus call); a scripted launch keeps the older rule.
        guard let at = clientFocus.observe(workspace: primarySnapshot.focusedWorkspaceID, tab: primarySnapshot.focusedTabID, adopt: adopt, follow: lens.managed ? .always : .afterInput,
                                           settled: settled, userActive: fallback.hadUserInput(within: 2)) else { return }
        selectedWorkspaceID = at.workspace
        if let a = primarySnapshot.agent(inTab: at.tab), a.id != selectedRef {
            selectedRef = a.id
            askPane = nil; pinReader()      // the reader follows the highlight, whoever moved it
        }
    }

    func shutdown() {
        nativeReader.flushOpenState()   // the folds a reader left open, if the last change is still waiting for its write
        dictation.shutdown()
        sleepRefreshTimer?.invalidate()
        transcriptTimer?.invalidate()
        focus.shutdown()          // the session ends, the marker goes, Conn Focus is switched off (waiting a few seconds for it)
        planUsage.stop()
        ext.shutdown()
        lens.timer?.invalidate(); lens.pendingTask?.cancel()
        store.stop(); primary.stop(); secondary.stop(); fallback.stop(); promptWatch.stop()
        stopRemoteClients()       // every `herdr --remote` client of this copy
        fleetShutdown()           // the other machines' stores, watches and tunnels
        remote?.stop()            // the tunnel's ssh and its socket go with the app
        privacyWatch.stop()       // its `log stream` child ends with Conn
    }
}
