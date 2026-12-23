// The Herdr client pane: Herdr's own screen in a terminal view.
//
// This runs a real Herdr client (`herdr session attach <session>`) in a pty, so it works whatever the stream protocol
// is, and it is interactive: keys typed here go to Herdr, and as the attached client it sets the size of every agent. For both reasons only a person's own launch starts it:
// the lens attaches it while the Herdr client view shows and detaches it after the view has been hidden (`ClientLensAttach`, `AppModel+HerdrLens.swift`), a failed start is
// shown with its reason and not retried, and a scripted launch never attaches it by itself.
//
// Keys and mouse events typed into this pty steer only this client (its own workspace and tab), but Herdr's socket API
// focus commands (`workspace focus`, `tab focus`, `pane focus`) move every attached client. Nothing here calls them.
//
// The keyboard is locked until the owner takes it (`ClientKeyboardLock`, ROADMAP N5): the local event monitor below drops every key and mouse event aimed at this
// view while locked, before the view sees it, because the client would pass them on to the focused agent. Command chords are never dropped. Conn's own typed bytes
// (`sendNavigation`) are not events and never pass the filter. `ClientScreenHost` holds the view at the fleet's grid.
//
// Conn's sidebar moves this client the same way: by typing Herdr's own keys into this pty (see HerdrClientNavigation), which
// moves only this client. `lastUserInput` records when the person last typed or clicked in the client (not the keys Conn
// types for them), so the app can tell a switch they made inside the client from one made on another screen.
//
// The client may start with its own config file (`HERDR_CONFIG_PATH`, see HerdrClientConfig) so it can draw without
// Herdr's sidebar. Herdr reads that file only when the client starts; this code never asks a running server to reload.
//
// The client view of another machine (README "Herdr client mode") is a second controller of this class, one per machine, running
// `herdr --remote <ssh alias> --session <far session>`. Herdr owns that SSH and its sign-in prompts. Only a person's click on that
// machine's Attach button starts it.
import AppKit
import SwiftTerm
import ConnCore

@MainActor
public final class FallbackTerminalController: NSObject, LocalProcessTerminalViewDelegate {
    public let view: LocalProcessTerminalView
    public private(set) var running = false
    /// When the person last typed or clicked in the client.
    public private(set) var lastUserInput: Date?
    private var inputMonitor: Any?
    public private(set) var exitCode: Int32?
    /// The client config the running (or last) client was started with; nil when it read Herdr's own config.
    public private(set) var clientConfig: URL?
    /// What the client printed when it failed to start (no running session, nested Herdr, a config Herdr rejects); nil when the
    /// last run was stopped from here, ran for a while, or ended cleanly. It is Herdr's own error text from the first seconds, never
    /// the screen of a client that was in use.
    public private(set) var failureText: String?
    private var startedAt: Date?
    private var stopRequested = false
    /// A client that ends this soon after starting did not get going.
    public static let quickExitSeconds: TimeInterval = 8
    public var onStateChange: (() -> Void)?
    /// Called when the client's process ends; `byItself` is false for a Stop (or a detach) from here.
    public var onEnded: ((_ byItself: Bool) -> Void)?
    /// The keyboard of the client: locked at every start and every end, taken only by the owner.
    public private(set) var lock = ClientKeyboardLock()
    public var onLockChange: (() -> Void)?
    /// Where each mouse button went down (the client or not): a drag or a release belongs to the view its press began in, wherever the pointer is by then. Left, right, other.
    private var pressAimedAtClient: [Int: Bool] = [:]
    private var updateObserver: Any?
    /// The area that holds the view at the fleet's grid; the pane shows this, not the bare terminal view. Made on first use, and then it owns the terminal view (a test that
    /// puts the bare view in a window of its own never asks for it).
    public private(set) var hostIfCreated: ClientScreenHost?
    public var host: ClientScreenHost {
        if let h = hostIfCreated { return h }
        let h = ClientScreenHost(controller: self)
        hostIfCreated = h
        return h
    }

    /// Every event type the lock looks at.
    static let filteredEvents: NSEvent.EventTypeMask = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
                                                        .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged, .mouseMoved, .scrollWheel]

    private let clientView: ClientTerminalView
    /// The running (or last) client is one of another machine (`startRemote`).
    private var isRemote = false
    /// The last client of another machine ended and nothing here stopped it.
    public private(set) var endedByItself = false

    public override init() {
        let v = ClientTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        clientView = v
        view = v
        super.init()
        // The keyboard lock, and a note of when the person last typed or clicked in the client. Keys that `sendNavigation` types go straight to the pty and never pass here.
        inputMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.filteredEvents) { [weak self] event in
            MainActor.assumeIsolated { self.map { $0.filter(event) } ?? event }
        }
        view.processDelegate = self
        view.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        // A Tab can give a locked view the keyboard without an event the filter would see first; the next pass of the window's update lets it go (a menu Paste must not find it).
        updateObserver = NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.releaseKeyboardIfLocked(note.object as? NSWindow) }
        }
    }

    /// The only command this pane runs for a session of this Mac.
    public static func command(for endpoint: HerdrEndpoint) -> (executable: String, args: [String])? {
        guard HerdrEndpoint.validSession(endpoint.session), let bin = endpoint.binaryPath, !bin.isEmpty else { return nil }
        return (bin, ["session", "attach", endpoint.session])
    }

    /// The environment the client runs in: the app's own, with the terminal type set, the session selector removed (the
    /// explicit argument is the only one) and, when `clientConfig` is a checked path, Herdr pointed at that config file.
    static let paneContextKeys = ["HERDR_ENV", "HERDR_PANE_ID", "HERDR_TAB_ID", "HERDR_WORKSPACE_ID", "HERDR_SOCKET_PATH"]

    public static func environment(base: [String: String], endpoint: HerdrEndpoint, clientConfig: URL?) -> [String: String] {
        var env = clientEnvironment(base: base, clientConfig: clientConfig)
        env["CONN_HERDR_SOCKET_DIR"] = endpoint.socketDirectory
        return env
    }

    /// What every client gets, of this Mac or of another machine: `environment` without this Mac's socket folder.
    public static func clientEnvironment(base: [String: String], clientConfig: URL?) -> [String: String] {
        var env = base
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env.removeValue(forKey: "HERDR_SESSION")   // the explicit session argument is the only selector
        // An app started from inside a Herdr pane inherits that pane's markers, and Herdr then refuses to run ("nested herdr is
        // disabled by default") and would aim at that pane's socket. The client is a top-level client of the named session.
        for key in paneContextKeys { env.removeValue(forKey: key) }
        if let clientConfig = clientConfig { env["HERDR_CONFIG_PATH"] = clientConfig.path }
        return env
    }

    /// The only command the client view of another machine runs. nil unless the executable is an absolute path and both values pass the tunnel's own checks
    /// (`RemoteTunnel`), so neither can be read as an option. An argument list, never a shell string.
    public static func remoteCommand(executable: String, alias: String, farSession: String) -> (executable: String, args: [String])? {
        guard executable.hasPrefix("/"), RemoteTunnel.validAlias(alias), RemoteTunnel.validFarSession(farSession) else { return nil }
        return (executable, ["--remote", alias, "--session", farSession])
    }

    /// Which `herdr` runs the client of another machine. A person's own launch runs the installed one and ignores the variable; a scripted launch runs only the
    /// stand-in it names, and without one it runs nothing, so a check can never reach the real `herdr` and its SSH.
    public static func remoteBinary(scripted: Bool, standIn: String?, installed: String?,
                                    isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        if !scripted { return installed }
        guard let path = standIn, path.hasPrefix("/"), isExecutable(path) else { return nil }
        return path
    }

    /// `clientConfig` must already have passed `HerdrClientConfig.validate` (the app gets it from `HerdrClientConfig.resolve`).
    public func start(endpoint: HerdrEndpoint, theme: TerminalTheme, clientConfig: URL? = nil) {
        guard !running, let cmd = Self.command(for: endpoint) else { return }
        isRemote = false
        launch(cmd, environment: Self.environment(base: ProcessInfo.processInfo.environment, endpoint: endpoint, clientConfig: clientConfig),
               theme: theme, clientConfig: clientConfig)
    }

    /// Start the client of another machine (`remoteCommand`). `base` is the app's environment: the person's own ssh agent is in it.
    public func startRemote(executable: String, alias: String, farSession: String, theme: TerminalTheme, clientConfig: URL?, base: [String: String]) {
        guard !running, let cmd = Self.remoteCommand(executable: executable, alias: alias, farSession: farSession) else { return }
        isRemote = true
        // A full reset: what an earlier run drew is never read as this run's last words.
        view.feed(text: "\u{1b}c")
        launch(cmd, environment: Self.clientEnvironment(base: base, clientConfig: clientConfig), theme: theme, clientConfig: clientConfig)
    }

    private func launch(_ cmd: (executable: String, args: [String]), environment env: [String: String], theme: TerminalTheme, clientConfig: URL?) {
        view.installColors(theme.swiftTermPalette)
        view.nativeBackgroundColor = theme.bg
        view.nativeForegroundColor = theme.fg
        exitCode = nil
        failureText = nil
        endedByItself = false
        stopRequested = false
        startedAt = Date()
        self.clientConfig = clientConfig
        setLocked()          // every attach starts locked
        hostIfCreated?.applyTheme()
        hostIfCreated?.prepareForStart()
        running = true
        view.startProcess(executable: cmd.executable, args: cmd.args, environment: env.map { "\($0.key)=\($0.value)" })
        onStateChange?()
    }

    public func stop() {
        if running { stopRequested = true; view.terminate() }
    }

    /// Runs after the client has ended: at once when it is not running, else when its process has exited (it ends a moment after `stop()`). A switch to another session uses it to
    /// start the client again against the new one, which `start` refuses while the old process is still counted as running.
    private var afterExit: [() -> Void] = []
    public func stop(then next: @escaping () -> Void) {
        guard running else { next(); return }
        afterExit.append(next)
        stop()
    }

    /// The reason to show for a client that failed to start: the last few non-empty lines it drew, trimmed, or nil when it drew none.
    public static func failureReason(fromRows rows: [String]) -> String? {
        let lines = rows.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.suffix(6)
        guard !lines.isEmpty else { return nil }
        let text = lines.joined(separator: "\n")
        return text.count > 400 ? String(text.prefix(400)) + "…" : text
    }

    /// The last non-empty line of a screen, as `failureReason` trims it.
    public static func lastLine(fromRows rows: [String]) -> String? {
        failureReason(fromRows: rows)?.split(separator: "\n").last.map(String.init)
    }

    /// Keys typed now reach Herdr. A client of this Mac: whenever it runs. A client of another machine: only once it draws on the alternate screen, because
    /// before that the pty may hold ssh's sign-in or host key question, which must never be answered by keys Conn types.
    public var takesNavigation: Bool { running && (!isRemote || view.terminalInputStateSnapshot()?.isAlternateBuffer == true) }

    /// Type bytes into the client, as if the person had typed them. Returns false (typing nothing) when it takes no keys (`takesNavigation`).
    @discardableResult
    public func sendNavigation(_ bytes: [UInt8]) -> Bool {
        guard takesNavigation else { return false }
        view.send(bytes)
        return true
    }

    // MARK: the keyboard lock

    /// What an event is to the lock, and whether it is aimed at the client's view: a key is aimed at it while it (or a view inside it) has the keyboard, a pointer or wheel event
    /// while the pointer is over it. nil for an event of another window or a kind the lock does not look at.
    func classify(_ event: NSEvent) -> (input: ClientInput, onClient: Bool)? {
        guard let window = view.window, event.window === window else { return nil }
        switch event.type {
        case .keyDown, .keyUp, .flagsChanged:
            let responder = window.firstResponder
            let on = responder === view || ((responder as? NSView)?.isDescendant(of: view) ?? false)
            return (.key(command: event.modifierFlags.contains(.command)), on)
        case .scrollWheel, .mouseMoved:
            return (event.type == .scrollWheel ? .wheel : .pointer, pointerIsOverView(event, in: window))
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let on = pointerIsOverView(event, in: window)
            pressAimedAtClient[Self.button(of: event.type)] = on
            return (.pointer, on)
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let b = Self.button(of: event.type)
            return (.pointer, pressAimedAtClient[b] ?? pointerIsOverView(event, in: window))
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            let b = Self.button(of: event.type)
            let on = pressAimedAtClient[b] ?? pointerIsOverView(event, in: window)
            pressAimedAtClient[b] = nil
            return (.pointer, on)
        default:
            return nil
        }
    }

    private static func button(of type: NSEvent.EventType) -> Int {
        switch type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged: return 0
        case .rightMouseDown, .rightMouseUp, .rightMouseDragged: return 1
        default: return 2
        }
    }

    /// Whether the pointer is over the client's view. The cheap test first (the view's rectangle in window coordinates): this runs for every move of the pointer in the app.
    private func pointerIsOverView(_ event: NSEvent, in window: NSWindow) -> Bool {
        let p = event.locationInWindow
        guard view.convert(view.bounds, to: nil).contains(p), let hit = window.contentView?.hitTest(p) else { return false }
        return hit === view || hit.isDescendant(of: view)
    }

    /// A locked view does not hold the keyboard. It is made to let go at every event of its window and every window update, not only when the lock is set: a Tab can put it back,
    /// and Command chords pass the lock (the menu takes them), so a menu Paste would reach a locked view that held the keyboard.
    private func releaseKeyboardIfLocked(_ window: NSWindow?) {
        guard running, !lock.taken, let window, window === view.window else { return }
        let responder = window.firstResponder
        if responder === view || ((responder as? NSView)?.isDescendant(of: view) ?? false) { window.makeFirstResponder(nil) }
    }

    /// The local monitor's answer for one event: the event itself, or nil when the keyboard is locked and the event is aimed at the client (the event is then consumed, so neither the
    /// view nor Herdr's client ever sees it). A passed event aimed at the client counts as the person using it.
    public func filter(_ event: NSEvent) -> NSEvent? {
        // The monitor sees every event of the app: with no client there is nothing to lock (an ended client is locked again), and a taken keyboard drops nothing, so only the
        // events that count as the person using the client are looked at (a hit test per mouse move would be work for nothing).
        guard running else { return event }
        if lock.taken {
            if event.type == .keyDown || event.type == .leftMouseDown || event.type == .leftMouseUp, let c = classify(event), c.onClient { noteUserEvent(event) }
            return event
        }
        guard let c = classify(event) else { return event }
        let drop = lock.decide(c.input, onClient: c.onClient) == .drop
        releaseKeyboardIfLocked(view.window)           // after the classification: a key typed while the view held the keyboard is still aimed at it
        if drop { return nil }
        if c.onClient { noteUserEvent(event) }
        return event
    }

    private func noteUserEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown, .leftMouseDown, .leftMouseUp: lastUserInput = Date()
        default: break
        }
    }

    /// The owner takes the keyboard: keys and mouse go to the focused agent through the client, and the view gets the keyboard.
    public func takeKeyboard() {
        guard running, !lock.taken else { return }
        lock.take()
        clientView.dropsMouseReports = false
        view.window?.makeFirstResponder(view)
        onLockChange?()
    }

    /// The keyboard is Conn's again: the view lets go of it.
    public func giveKeyboardBack() { if lock.taken { setLocked(); onLockChange?() } }

    /// Locked, with the keyboard away from the view. Used at every start and every end of the client too.
    private func setLocked() {
        lock = ClientKeyboardLock()
        clientView.dropsMouseReports = true
        pressAimedAtClient.removeAll()
        if let window = view.window, window.firstResponder === view { window.makeFirstResponder(nil) }
    }

    // MARK: the grid

    /// One cell of the client's font and the fixed width the view keeps beside its grid (a legacy scroller), measured from the view itself: nil before it has a grid.
    public func gridMetrics() -> (cellWidth: CGFloat, cellHeight: CGFloat, extraWidth: CGFloat)? {
        let d = view.terminalDimensions
        guard d.cols > 0, d.rows > 0 else { return nil }
        let optimal = view.getOptimalFrameSize()
        let extra: CGFloat = view.scrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        return ((optimal.width - extra) / CGFloat(d.cols), optimal.height / CGFloat(d.rows), extra)
    }

    /// Size the view to exactly `grid` (whole cells; every pty size change is one window-size change for every agent of the session). Corrects up to four times; true when the
    /// view reports the grid. During a live window resize SwiftTerm applies a size later, so the frame is set once and the grid is taken as reached.
    @discardableResult
    public func setGrid(_ grid: ClientGrid) -> Bool {
        guard let m = gridMetrics() else { return false }
        var size = NSSize(width: CGFloat(grid.cols) * m.cellWidth + m.extraWidth + 0.5, height: CGFloat(grid.rows) * m.cellHeight + 0.5)
        if view.inLiveResize { view.setFrameSize(size); return true }
        for _ in 0..<4 {
            view.setFrameSize(size)
            let d = view.terminalDimensions
            if d.cols == grid.cols && d.rows == grid.rows { return true }
            size.width += CGFloat(grid.cols - d.cols) * m.cellWidth
            size.height += CGFloat(grid.rows - d.rows) * m.cellHeight
        }
        return false
    }

    /// The grid the client's view reports now.
    public var grid: ClientGrid { let d = view.terminalDimensions; return ClientGrid(cols: d.cols, rows: d.rows) }

    deinit {
        if let m = inputMonitor { NSEvent.removeMonitor(m) }
        if let o = updateObserver { NotificationCenter.default.removeObserver(o) }
    }

    /// True when the person typed or clicked in the client within the last `seconds`.
    public func hadUserInput(within seconds: TimeInterval) -> Bool {
        lastUserInput.map { Date().timeIntervalSince($0) <= seconds } ?? false
    }

    /// How many times the client's terminal was resized (each one is a window-size change Herdr redraws its whole screen for): a test hook, because leaving the Herdr client
    /// view and coming back must not resize it.
    public private(set) var resizes = 0
    nonisolated public func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        DispatchQueue.main.async { [weak self] in self?.resizes += 1 }
    }
    nonisolated public func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    nonisolated public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated public func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let byItself = !self.stopRequested
            self.running = false
            self.setLocked()
            self.exitCode = exitCode
            let quick = self.startedAt.map { Date().timeIntervalSince($0) < Self.quickExitSeconds } ?? false
            self.endedByItself = self.isRemote && !self.stopRequested
            let screen = { self.view.visibleRowsText(0..<self.view.terminalDimensions.rows) }
            if self.endedByItself && exitCode != 0 && self.view.terminalInputStateSnapshot()?.isAlternateBuffer != true {
                // A client of another machine can end long after it started (a slow sign-in, a lost link). Its last line is shown only off the
                // alternate screen, where Herdr draws: never the screen of a client that was in use.
                self.failureText = Self.lastLine(fromRows: screen())
            } else if !self.isRemote && !self.stopRequested && quick && exitCode != 0 {
                self.failureText = Self.failureReason(fromRows: screen())
            } else {
                self.failureText = nil
            }
            self.onStateChange?()
            self.onEnded?(byItself)
            self.onLockChange?()
            let waiting = self.afterExit
            self.afterExit = []
            for next in waiting { next() }
        }
    }
}
