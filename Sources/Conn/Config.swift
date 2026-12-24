// Launch options. They come from CONN_ARGS (see run.sh) as well as argv: AppKit treats stray argv words as files to
// open, which stops SwiftUI from opening its first window, so run.sh passes options through the environment.
import Foundation
import ConnCore

enum RendererKind: String { case swiftTerm = "swiftterm", grid = "grid" }

struct AppConfig {
    /// The preferences domain every scripted launch reads and writes ("dev.local.conn.test"), so a check never touches the person's own settings.
    /// Launches that run at the same time (several worktrees, a test harness) share it and overwrite each other's sidebar, folder and open files;
    /// `CONN_TEST_DEFAULTS=name` gives one launch a domain of its own.
    static var testDefaultsSuite: String {
        let named = ProcessInfo.processInfo.environment["CONN_TEST_DEFAULTS"] ?? ""
        return named.isEmpty ? "dev.local.conn.test" : named
    }
    /// `--session NAME`: the Herdr session this launch opens, and the only way to skip the chooser's rules. nil: Conn takes the session chosen last time if it is running, else the only
    /// running one, else asks (`SessionChoice`). There is no built-in name.
    var session: String?
    /// `--remote ID=ALIAS:SESSION[:FARSOCKET]`: this copy's one endpoint is a remote machine's Herdr session, reached through a Conn-managed ssh tunnel (README "A remote Herdr session"). A value that is not allowed leaves
    /// `remoteProblem` (nothing starts, the status bar says why). A remote launch ignores `--session`.
    var remote: RemoteMachineSpec?
    var remoteProblem: String?
    var isRemote: Bool { remote != nil || remoteProblem != nil }
    /// `--session-pick NAME[,NAME]`: a scripted launch's hook. Two seconds after launch, and then every two seconds, it picks each name through the chooser's own path
    /// (`AppModel.chooseSession`), so a lab can drive a switch between real or stand-in sessions without a click.
    var sessionPicks: [String] = []
    var socketDir: String?
    var herdrBin: String?
    var writeSessions: String?
    var fixture = false
    /// `--fixture-machines N` (a scripted launch with `--fixture` only): N stand-in machines, this Mac's `fake` session and `fake-m2` to `fake-mN` in the same socket folder, which `run.sh` starts
    /// (multi-machine slice H3a). 1 is no extra machine. A person's own launch ignores it, so a stray flag can never add a machine there.
    var fixtureMachines = 1
    var fixtureUsage = false
    /// Decision B2: SwiftTerm. The captain looked at it on a real screen and it draws; `--renderer grid` selects the cell-grid view.
    var renderer = RendererKind.swiftTerm
    var mode: CenterMode?
    /// `--agent-view` / `--no-agent-view`: the Agent-view flag for this launch (nil: CONN_AGENT_VIEW, then the saved preference).
    var agentViewRequested: Bool?
    /// `--reader-live-page` / `--no-reader-live-page`: the Reader view on the reader's live page instead of the embedded one, for this launch (nil: CONN_READER_LIVE_PAGE, then the saved preference, then whether the reader has links).
    var readerLivePageRequested: Bool?
    var nativeReaderRequested: Bool?
    /// `--native-reader-writes` / `--no-native-reader-writes`: the native reader may write through the reader's own routes, for this launch (nil: CONN_NATIVE_READER_WRITES, then the saved preference, then off).
    var nativeReaderWritesRequested: Bool?
    var select: Int?
    var showWeb: Bool?
    var dark = false
    var light = false
    var privacy = false
    var openFiles: [String] = []
    var selftest: Double?
    var quitAfter: Double?
    var shot: String?
    var shotDelay = 8.0
    var tour: String?
    var holdSeconds = 3
    var sendTest: String?
    /// Test hook: attach the Herdr client pane at launch against a stand-in Herdr. A person's own launch attaches by itself
    /// (see `LaunchPlan`); a scripted launch never does.
    var startFallback = false
    /// A Herdr client config file for the Herdr client pane (`--client-config PATH` or CONN_HERDR_CLIENT_CONFIG). Checked by
    /// `HerdrClientConfig.validate` before every attach; without it the pane writes its own hidden-sidebar config.
    var clientConfig: String?
    var probeDraw = false
    var compare = false
    var uiTour = false
    var webTab: WebKind?
    /// `--watch [1|2|3|4]`: open on the Watch view with that many columns (3 without a number), for screenshots and measurements.
    var watch: Int?
    /// Force the text path (`pane.read` polling) instead of the stream: for testing it against real Herdr, or if a stream misbehaves.
    var textPanes = false
    /// The options of this launch that belong to an optional part, by name (`ConnExtension.flags`), and whether one of them makes this a scripted launch.
    var extensionFlags: [String: String] = [:]
    var extensionScripted = false
    /// `--focus-check`: run only the Conn Focus steps of `--ui-check` (README "Focus sessions"): a hand-moved clock, stand-ins for the sound, `shortcuts`, the Focus and the panel.
    var focusCheck = false
    /// `--focus-show-panel`: in a `--foreground` scripted launch, let the eye-break panel really show (silent, with stand-ins for everything else), so a person can look at it.
    var focusShowPanel = false
    /// Test hook: open FILE in the editor, type into the text view as a user would, save, and report.
    var editorTest: String?
    /// Content size of the window in points (`--window 1100x700`), for screenshots of a small and a large window.
    var windowSize: CGSize?
    /// Open the selected pane's history view once the pane is up (for screenshots).
    var openHistory = false
    /// Test mode: the app never takes focus, shows no Dock icon or menu-bar item, and its windows are invisible and inert.
    /// Every scripted or diagnostic launch is a background launch (`--foreground` or CONN_FOREGROUND=1 opts out, for a
    /// person who wants to look at the window); a plain `./run.sh` is not.
    var background = false
    var foreground = false
    /// `--menu-bar`: keep Conn's menu-bar item in a background launch (an accessory app that never takes focus), so a check can look at the real item. A person's own launch has it anyway.
    var menuBar = false

    static func parse(_ a: [String]) -> AppConfig {
        var c = AppConfig()
        var i = 1
        func next() -> String? { i += 1; return i < a.count ? a[i] : nil }
        while i < a.count {
            switch a[i] {
            case "--session": if let v = next() { c.session = v.isEmpty ? nil : v }
            case "--remote": if let v = next() { switch RemoteMachineSpec.parse(flag: v) { case .success(let spec): c.remote = spec; case .failure(let why): c.remoteProblem = why.reason } }
            case "--session-pick": c.sessionPicks = (next() ?? "").split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            case "--socket-dir": c.socketDir = next()
            case "--herdr-bin": c.herdrBin = next()
            case "--write": c.writeSessions = next()
            case "--fixture": c.fixture = true
            case "--fixture-machines": if let n = next().flatMap(Int.init) { c.fixtureMachines = min(max(n, 1), Fleet.maxMachines) }
            case "--fixture-usage": c.fixtureUsage = true
            case "--renderer": if let v = next(), let r = RendererKind(rawValue: v) { c.renderer = r }
            case "--mode": if let v = next(), let m = CenterMode.parse(v) { c.mode = m }
            case "--agent-view": c.agentViewRequested = true
            case "--no-agent-view": c.agentViewRequested = false
            case "--reader-live-page": c.readerLivePageRequested = true
            case "--no-reader-live-page": c.readerLivePageRequested = false
            case "--native-reader": c.nativeReaderRequested = true
            case "--no-native-reader": c.nativeReaderRequested = false
            case "--native-reader-writes": c.nativeReaderWritesRequested = true
            case "--no-native-reader-writes": c.nativeReaderWritesRequested = false
            case "--select": c.select = next().flatMap(Int.init)
            case "--web": c.showWeb = (next() ?? "on") != "off"
            case "--dark": c.dark = true
            case "--light": c.light = true
            case "--privacy": c.privacy = true
            case "--open": if let v = next() { c.openFiles.append(v) }
            case "--selftest": c.selftest = next().flatMap(Double.init) ?? 10
            case "--quit-after": c.quitAfter = next().flatMap(Double.init)
            case "--shot": c.shot = next()
            case "--shot-delay": c.shotDelay = next().flatMap(Double.init) ?? 8
            case "--tour": c.tour = next()
            case "--hold": c.holdSeconds = next().flatMap(Int.init) ?? 3
            case "--send-test": c.sendTest = next()
            case "--start-fallback": c.startFallback = true
            case "--client-config": c.clientConfig = next()
            case "--probe-draw": c.probeDraw = true
            case "--compare": c.compare = true
            case "--ui-check": c.uiTour = true
            case "--watch":
                // The number is optional: a following option is not swallowed.
                if i + 1 < a.count, let n = Int(a[i + 1]) { c.watch = WatchLayout.clamped(n); i += 1 } else { c.watch = WatchLayout.defaultCount }
            case "--web-tab": c.webTab = (next() ?? "") == "organizer" ? .organizer : .reader
            case "--text-panes": c.textPanes = true
            case "--focus-check": c.focusCheck = true
            case "--focus-show-panel": c.focusShowPanel = true
            case "--editor-test": c.editorTest = next()
            case "--window":
                let parts = (next() ?? "").split(separator: "x").compactMap { Double($0) }
                if parts.count == 2, parts[0] >= 400, parts[1] >= 300 { c.windowSize = CGSize(width: parts[0], height: parts[1]) }
            case "--history": c.openHistory = true
            case "--background": c.background = true
            case "--foreground": c.foreground = true
            case "--menu-bar": c.menuBar = true
            case let name:
                guard let flag = ConnExtension.allFlags[name] else { break }
                c.extensionFlags[name] = flag.takesValue ? next() ?? "" : ""
                if flag.scripted { c.extensionScripted = true }
            }
            i += 1
        }
        return c
    }

    /// True for an explicit `--background` / CONN_BACKGROUND=1, and for every launch that runs a self-test, a check, a
    /// capture or any other scripted hook, unless it asks to be `--foreground` (or CONN_FOREGROUND=1).
    var runsInBackground: Bool {
        let env = ProcessInfo.processInfo.environment
        if foreground || env["CONN_FOREGROUND"] == "1" { return false }
        if background || env["CONN_BACKGROUND"] == "1" { return true }
        return hasScriptedHook
    }

    /// Whether the menu-bar item is inserted: always for a person's launch, and in a background launch only when asked for (`--menu-bar`).
    var showsMenuBarItem: Bool { !runsInBackground || menuBar }

    private var hasScriptedHook: Bool {
        uiTour || extensionScripted || focusCheck || selftest != nil || shot != nil || tour != nil || probeDraw || editorTest != nil || sendTest != nil || startFallback || quitAfter != nil || !sessionPicks.isEmpty
    }

    /// A launch driven by a script or a test rather than a person: any scripted hook, a background launch (whether or not it
    /// opted back into `--foreground`), the fixture, or an option that only makes sense on the Agent view (`--select`,
    /// `--compare`, `--history`). It never attaches the Herdr client by itself.
    var isScriptedLaunch: Bool {
        background || ProcessInfo.processInfo.environment["CONN_BACKGROUND"] == "1" || hasScriptedHook || fixture || select != nil || compare || openHistory || watch != nil
    }

    /// Whether the Agent view exists in this launch (see `ViewPolicy`). Off by default. A test launch reads the preference from its
    /// own test domain, so a person's saved setting never changes what a check sees.
    var agentViewEnabled: Bool {
        // A remote machine's Herdr client starts only from a click on Attach, so the Agent view (its sidebar rows open a text pane there) is on for it.
        if isRemote { return true }
        let saved = (runsInBackground ? UserDefaults(suiteName: AppConfig.testDefaultsSuite) ?? .standard : .standard).object(forKey: ViewPolicy.defaultsKey) as? Bool
        return ViewPolicy.agentViewFlag(launch: agentViewRequested, environment: ProcessInfo.processInfo.environment["CONN_AGENT_VIEW"], saved: saved)
    }

    /// Where this launch can be told about the live page: the launch flag, the variable and the saved preference. A test launch reads the preference from its
    /// own test domain, as the Agent-view flag does.
    private var readerLivePageTold: (launch: Bool?, environment: String?, saved: Bool?) {
        let defaults = runsInBackground ? UserDefaults(suiteName: AppConfig.testDefaultsSuite) ?? .standard : .standard
        // A saved value wins however it was written: a `-bool NO`, or the text "NO" that `defaults write` stores without `-bool`.
        let saved = defaults.object(forKey: ReaderPage.defaultsKey) == nil ? nil : defaults.bool(forKey: ReaderPage.defaultsKey)
        return (readerLivePageRequested, ProcessInfo.processInfo.environment["CONN_READER_LIVE_PAGE"], saved)
    }

    /// What this launch was told about the live page (`ReaderPage.setting`); nil when none of the three says.
    var readerLivePageSetting: Bool? {
        let told = readerLivePageTold
        return ReaderPage.setting(launch: told.launch, environment: told.environment, saved: told.saved)
    }

    /// Whether the Reader view loads the reader's live page (README "The Reader view on the live page"). With nothing told it follows the reader's links: on when
    /// the reader has one, so the linked machine's sessions show. Read once at launch.
    var readerLivePage: Bool {
        let told = readerLivePageTold
        let linked = ReaderPage.hasLinks(machineFile: fleetFile("machine.json", variable: "CONN_MACHINE_FILE"), linksFile: fleetFile("links.json", variable: "CONN_LINKS_FILE"))
        return ReaderPage.flag(launch: told.launch, environment: told.environment, saved: told.saved, linked: linked)
    }

    /// The bytes of a file in `~/.config/fleet/`, or of the file `variable` names. A scripted launch reads only a named file, never the owner's.
    func fleetFile(_ name: String, variable: String) -> Data? {
        if let path = ProcessInfo.processInfo.environment[variable], !path.isEmpty { return try? Data(contentsOf: URL(fileURLWithPath: path)) }
        if isScriptedLaunch || runsInBackground || fixture { return nil }
        return try? Data(contentsOf: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/fleet/" + name))
    }

    /// Whether the Reader column shows the native reader in place of the reader's web page (README "The native reader"). Off by default; read once
    /// at launch. A test launch reads the preference from its own test domain, as the other flags do.
    var nativeReader: Bool {
        let saved = (runsInBackground ? UserDefaults(suiteName: AppConfig.testDefaultsSuite) ?? .standard : .standard).object(forKey: NativeReader.defaultsKey) as? Bool
        return NativeReader.flag(launch: nativeReaderRequested, environment: ProcessInfo.processInfo.environment["CONN_NATIVE_READER"], saved: saved)
    }

    /// Whether the native reader may write through the reader's own routes (README "The native reader", "Writes"). Off by default, so a launch
    /// never changes anything in the real reader until the owner turns it on; read once at launch, a test launch from its own test domain.
    var nativeReaderWrites: Bool {
        let saved = (runsInBackground ? UserDefaults(suiteName: AppConfig.testDefaultsSuite) ?? .standard : .standard).object(forKey: NativeReader.writesKey) as? Bool
        return NativeReader.writesFlag(launch: nativeReaderWritesRequested, environment: ProcessInfo.processInfo.environment["CONN_NATIVE_READER_WRITES"], saved: saved)
    }

    /// How the native reader draws tables: the CoreText table when the preference says `drawn`, else the SwiftUI grid.
    var nativeReaderTables: String? {
        (runsInBackground ? UserDefaults(suiteName: AppConfig.testDefaultsSuite) ?? .standard : .standard).string(forKey: NativeReader.tablesKey)
    }

    var launchPlan: LaunchPlan { LaunchPlan.make(requested: mode, scripted: isScriptedLaunch, opensFiles: !openFiles.isEmpty, agentViewEnabled: agentViewEnabled, remote: isRemote) }

    /// The real ssh starts only for a person's own launch: not a scripted one, not a background one, not a fixture.
    var remoteSSHChoice: Result<RemoteSSHChoice, RemoteTunnelRefusal> {
        RemoteSSHChoice.resolve(scripted: isScriptedLaunch || runsInBackground, standIn: ProcessInfo.processInfo.environment["CONN_REMOTE_SSH"])
    }

    /// The endpoint of one Herdr session, with this launch's socket folder and `herdr` command (`--socket-dir`, `--herdr-bin`). The empty name is the endpoint of no session yet.
    func endpoint(forSession name: String) -> HerdrEndpoint {
        HerdrEndpoint(session: name, socketDirectory: socketDir, binaryPath: herdrBin)
    }

    var clientConfigPath: String? {
        clientConfig ?? ProcessInfo.processInfo.environment["CONN_HERDR_CLIENT_CONFIG"].flatMap { $0.isEmpty ? nil : $0 }
    }

    var writePolicy: WritePolicy { .parse(writeSessions ?? ProcessInfo.processInfo.environment["CONN_WRITE_SESSIONS"]) }
}

@MainActor
enum Runtime {
    static let config: AppConfig = {
        ConnMigration.migrateIfNeeded()
        // This Mac's machine id (README "Layout"): the machine file when there is a usable one, else `mac`. Set before any agent is named.
        MachineID.configure(machineFile: try? Data(contentsOf: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/fleet/machine.json")))
        let env = (ProcessInfo.processInfo.environment["CONN_ARGS"] ?? "").split(separator: " ").map(String.init)
        return AppConfig.parse(["Conn"] + env + Array(CommandLine.arguments.dropFirst()))
    }()
    static let model: AppModel = AppModel(config: config)
}
