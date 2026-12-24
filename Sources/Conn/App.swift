// Conn: a native Mac workspace app and a client of one Herdr session (`herdr server` stays the backend).
import SwiftUI
import AppKit
import ConnCore
import ConnDictation
import ConnTerminal

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor func applicationDidFinishLaunching(_ n: Notification) {
        let cfg = Runtime.config, model = Runtime.model
        if cfg.runsInBackground {
            // Test mode: no Dock icon, never activated, never key, nothing the person at the keyboard can see or click.
            NSApplication.shared.setActivationPolicy(.accessory)
            Background.keepWindowsInert()
        } else {
            NSApplication.shared.setActivationPolicy(.regular)
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        if cfg.dark { model.appearance = .dark } else if cfg.light { model.appearance = .light }
        if let t = cfg.webTab { model.webTab = t }
        if let n = cfg.watch { model.setWatchCount(n); model.watchOn = true }
        model.privacy = cfg.privacy
        // Conn Focus: remove a marker whose Conn is gone, switch the Focus off if the last run left it on, start the eye clock if its switch is on.
        model.focus.launch()
        // The first view was set when the model was made (`LaunchPlan`). A person's own launch on the Herdr client view
        // attaches the client here, so the view is ready without a click; a scripted launch never does.
        if cfg.launchPlan.attachesClient { model.lensChanged() }      // the lens rule attaches it: the view shows and the window is visible
        if let size = cfg.windowSize { DispatchQueue.main.async { Capture.mainWindow()?.setContentSize(size) } }
        model.editor.restoreSession()
        for f in cfg.openFiles { model.editor.openFromOutside([URL(fileURLWithPath: f)]) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            let list = model.agentOrder
            if let i = cfg.select, i < list.count { model.select(list[i].id) }
            if cfg.compare, model.compareRef == nil { model.toggleCompare() }
            if cfg.openHistory { DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { model.openHistory() } }
        }
        if let dir = cfg.tour { Task { @MainActor in try? await Task.sleep(nanoseconds: 3_000_000_000); await Tour.run(dir: URL(fileURLWithPath: dir), model: model); model.shutdown(); NSApplication.shared.terminate(nil) } }
        if let path = cfg.shot {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(cfg.shotDelay * 1_000_000_000))
                await Capture.window(to: URL(fileURLWithPath: path))
                model.shutdown(); NSApplication.shared.terminate(nil)
            }
        }
        if let file = cfg.editorTest {
            Task { @MainActor in await EditorSelfTest.run(file: file, model: model) }
        }
        if cfg.uiTour { Task { @MainActor in await UICheck.run(model: model) } }
        if cfg.focusCheck { Task { @MainActor in await FocusCheck.runAlone(model: model) } }
        model.ext.launched(model)
        if cfg.probeDraw { Task { @MainActor in await DrawProbe.run(model: model) } }
        if cfg.startFallback {
            // The Herdr client pane is an interactive second client: this test hook may only run when both the socket
            // directory and the herdr executable are a stand-in's, never attach to a real session without a click.
            // Looked at where the attach happens: without `--session` the launch rule picks the session after launch, and it could pick a real one.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if model.sessionPhase == .connected && model.endpoint.isStandIn {
                    model.mode = .herdr; model.attachHerdrClient()
                } else {
                    FileHandle.standardError.write("conn: --start-fallback refused: it would attach a second client to a real Herdr session, or to none\n".data(using: .utf8)!)
                }
            }
        }
        if let text = cfg.sendTest {
            // End-to-end check of the compose path without clicking: type the text into the box and send it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { model.compose = text; model.send() }
        }
        if !cfg.sessionPicks.isEmpty { Task { @MainActor in await model.runSessionPicks(cfg.sessionPicks) } }
        if let secs = cfg.selftest { Task { @MainActor in await SelfTest.run(after: secs, model: model) } }
        if let q = cfg.quitAfter { DispatchQueue.main.asyncAfter(deadline: .now() + q) { model.shutdown(); NSApplication.shared.terminate(nil) } }
        // Push to talk (hold) and hands-free (tap) by a chord (README "Dictation in the reader's message box"). A background launch gets no key events, so it does not watch for them.
        if !cfg.runsInBackground { model.dictation.startKeyMonitor() }
        // The system-wide key to the newest ask, when the person chose one (off by default; a scripted launch never registers it).
        model.applyNewestAskKey()
        // macOS's privacy log, when the person turned the mark on (a scripted launch runs only a stand-in).
        model.startPrivacyWatch()
        model.updateStats()
    }

    @MainActor func application(_ application: NSApplication, open urls: [URL]) {
        // Finder's Open With, a drop on the Dock icon, and the `conn` command (through `open -a`): folders and files.
        Runtime.model.openFromOutside(urls)
    }

    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Runtime.model.editor.confirmQuit() ? .terminateNow : .terminateCancel
    }

    @MainActor func applicationWillTerminate(_ n: Notification) {
        Runtime.model.shutdown()
        // Last, so the windows stay inert while Conn shuts down.
        Background.stopKeepingWindowsInert()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Test mode (`--background`): every window is made fully transparent and click-through the moment AppKit first updates it,
/// and any window that becomes key gives it up again. Nothing in the app calls `activate` or `makeKeyAndOrderFront` in this
/// mode, and the process is an accessory (no Dock icon), so it cannot take the keyboard or the pointer from another app.
/// Views still lay out and draw, so the in-process checks and captures work.
@MainActor
enum Background {
    /// Held for the life of the process: without it App Nap throttles timers and layout of a window nobody can see.
    private static var activity: NSObjectProtocol?
    private static var keeper: InertWindowKeeper?

    static func keepWindowsInert() {
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Conn test mode: keep timers, layout and streams running in an inert window")
        keeper = InertWindowKeeper()
        keeper?.start()
    }

    /// Takes the observers and the timer down as the app quits, so neither fires into a process that is going away.
    static func stopKeepingWindowsInert() {
        keeper?.stop()
        keeper = nil
    }
}

/// Makes every window of a test-mode launch inert. AppKit calls it by selector, on the main thread, and in this package's
/// Swift 5 mode that entry checks no executor. Keep it so: these were two blocks that entered through
/// `MainActor.assumeIsolated`, whose check read a stale executor record and crashed the app with a segmentation fault.
@MainActor
private final class InertWindowKeeper: NSObject {
    private var timer: Timer?

    func start() {
        let nc = NotificationCenter.default
        for name in [NSWindow.didUpdateNotification, NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didExposeNotification] {
            nc.addObserver(self, selector: #selector(windowChanged(_:)), name: name, object: nil)
        }
        // Windows that exist before the first notification.
        timer = Timer.scheduledTimer(timeInterval: 0.05, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        timer?.invalidate()
        timer = nil
    }

    @objc private func windowChanged(_ n: Notification) {
        if let w = n.object as? NSWindow { inert(w) }
    }

    @objc private func tick() {
        for w in NSApp.windows { inert(w) }
    }

    private func inert(_ w: NSWindow) {
        if w.animationBehavior != .none { w.animationBehavior = .none }
        if w.alphaValue != 0 { w.alphaValue = 0 }
        if !w.ignoresMouseEvents { w.ignoresMouseEvents = true }
        if w.isKeyWindow { w.resignKey() }
    }
}

enum TextFinderCommand {
    /// Sends the standard text-finder action down the responder chain, as the Find menu items of a text app do.
    @MainActor @discardableResult
    static func send(_ action: NSTextFinder.Action, to target: Any? = nil) -> Bool {
        let item = NSMenuItem()
        item.tag = action.rawValue
        return NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: target, from: item)
    }
}

struct ConnCommands: Commands {
    @ObservedObject var app: AppModel
    @ObservedObject var focus: FocusCoordinator
    @ObservedObject var dictation: DictationController

    /// Whether a Close All action has a tab to close from the open tab (the menu items are off in the other views and when only pinned tabs are on that side).
    private func closable(_ scope: TabCloseScope) -> Bool {
        guard app.mode == .editor, let d = app.editor.current else { return false }
        return app.editor.canClose(scope, around: d)
    }

    private func movable(_ step: TabStep) -> Bool {
        guard app.mode == .editor, let d = app.editor.current else { return false }
        return app.editor.canMove(d, step)
    }

    /// A menu line that says why when the pass is not available.
    private func dictationLabel(_ title: String, _ availability: CleanupAvailability) -> String {
        availability.reason.map { "\(title) (\($0))" } ?? title
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Document") { app.mode = .editor; app.editor.newDocument() }.keyboardShortcut("n")
            Button("New Markdown File…") { app.mode = .editor; app.editor.showNewMarkdownPanel(startingIn: app.selectedLocalFolder) }.keyboardShortcut("n", modifiers: [.command, .option])
            Button("Open…") { app.mode = .editor; app.editor.showOpenPanel(startingIn: app.selectedLocalFolder) }.keyboardShortcut("o")
            Button("Open Folder…") { app.mode = .editor; app.editor.showOpenFolderPanel(startingIn: app.selectedLocalFolder) }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Menu("Open Recent") {
                let folders = RecentFolders.existing(app.editor.recentFolders)
                let recents = NSDocumentController.shared.recentDocumentURLs
                ForEach(folders, id: \.self) { path in
                    Button((path as NSString).lastPathComponent) { app.openFromOutside([URL(fileURLWithPath: path)]) }.help(path)
                }
                if !folders.isEmpty && !recents.isEmpty { Divider() }
                ForEach(recents, id: \.self) { url in
                    Button(url.lastPathComponent) { app.openFromOutside([url]) }.help(url.path)
                }
                if folders.isEmpty && recents.isEmpty { Text("No recent items") }
            }
            Button("Close Folder") { app.editor.closeFolder() }.disabled(app.editor.folder == nil)
        }
        // Conn has nothing to print, and Cmd+P is Go to File in the Editor view.
        CommandGroup(replacing: .printItem) {}
        // The editor's text view has a find bar, but the Edit menu SwiftUI builds has no Find items to trigger it.
        CommandGroup(after: .textEditing) {
            // A rendered markdown file is searched by Conn's own Find bar (a web view takes no text finder action); everything else by the text view's. A table has no search of its own yet: the key says so.
            Button("Find…") {
                if app.mode == .editor, app.editor.currentIsMarkdownRendered { app.editor.markdown.showFind() }
                else if app.mode == .editor, app.editor.currentIsTableRendered { app.editor.noteTableHasNoFind() }
                else { TextFinderCommand.send(.showFindInterface) }
            }.keyboardShortcut("f")
            Button("Find Next") {
                if app.mode == .editor, app.editor.currentIsMarkdownRendered { Task { await app.editor.markdown.find() } }
                else if app.mode == .editor, app.editor.currentIsTableRendered { app.editor.noteTableHasNoFind() }
                else { TextFinderCommand.send(.nextMatch) }
            }.keyboardShortcut("g")
            Button("Find Previous") {
                if app.mode == .editor, app.editor.currentIsMarkdownRendered { Task { await app.editor.markdown.find(backwards: true) } }
                else if app.mode == .editor, app.editor.currentIsTableRendered { app.editor.noteTableHasNoFind() }
                else { TextFinderCommand.send(.previousMatch) }
            }.keyboardShortcut("g", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { if let d = app.editor.current { app.editor.save(d) } }.keyboardShortcut("s").disabled(app.editor.current == nil)
            Button("Save As…") { if let d = app.editor.current { app.editor.saveAs(d) } }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(app.editor.current == nil)
            Button("Close Document") { if let d = app.editor.current { app.editor.close(d) } }.keyboardShortcut("w").disabled(app.editor.current == nil || app.mode != .editor)
            // The three Close All actions act on the open tab's side of the strip and leave the pinned tabs open (README "Editor tabs").
            Button("Close All Documents") { if let d = app.editor.current { app.editor.closeTabs(.all, around: d) } }
                .keyboardShortcut(TabKeys.closeAll.key, modifiers: TabKeys.closeAll.modifiers).disabled(!closable(.all))
            Button("Close All Documents to the Left") { if let d = app.editor.current { app.editor.closeTabs(.toTheLeft, around: d) } }.disabled(!closable(.toTheLeft))
            Button("Close All Documents to the Right") { if let d = app.editor.current { app.editor.closeTabs(.toTheRight, around: d) } }.disabled(!closable(.toTheRight))
            Divider()
            // With the Explorer focused these copy its selected row; otherwise the open file.
            Button("Copy Path") { app.editor.copyPath(relative: false) }.keyboardShortcut("c", modifiers: [.command, .option])
            Button("Copy Relative Path") { app.editor.copyPath(relative: true) }.keyboardShortcut("c", modifiers: [.command, .option, .shift])
            Divider()
            Button(app.connCommandInstallTitle) { app.showConnCommandAlert(app.installConnCommand()) }
            Button("Uninstall 'conn' Command") { app.showConnCommandAlert(app.uninstallConnCommand()) }.disabled(!app.connCommandRemovable)
        }
        CommandMenu("Agents") {
            Button("Quick Switcher…") { app.showSwitcher = true }.keyboardShortcut("k")
            Button("Choose Herdr Session…") { app.sessionChooserShown = true }.disabled(app.sessionPhase == .resolving)
            Button("Next Agent") { app.cycle(1) }.keyboardShortcut("]")
            Button("Previous Agent") { app.cycle(-1) }.keyboardShortcut("[")
            Button("Next Agent Waiting on You") { app.jumpToWaiting() }.keyboardShortcut("j")
            // A key that works from any app and brings Conn to the newest ask. No shortcut of its own here: it is the key the person records.
            // Reads macOS's own privacy log (read-only) and marks the row of an agent that waits on a macOS prompt it cannot see.
            Toggle("Mark Agents Waiting on a macOS Prompt", isOn: Binding(get: { app.macOSPromptWatchOn }, set: { app.setMacOSPromptWatch($0) }))
            Menu("Key That Brings Conn to the Newest Ask") {
                Text(app.newestAskKeyLine)
                Button("Record Key\u{2026}") { NewestAskKeyRecorder.run(model: app) }
                Button("Turn Off") { app.setNewestAskKey(nil) }.disabled(app.newestAskKey == nil)
            }
            if app.agentViewEnabled {
                Button(app.primaryHistory == nil ? "Scroll Back (Show History)" : "Back to Live Pane") { app.toggleHistory(.primary) }
                    .keyboardShortcut("y")
            }
            Divider()
            ForEach(0..<9, id: \.self) { i in
                Button("Agent \(i + 1)") { app.selectNth(i) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
            if app.agentViewEnabled {
                Divider()
                Button(app.compareRef == nil ? "Compare with Previous Agent" : "Close Comparison") { app.toggleCompare() }.keyboardShortcut("\\")
            }
        }
        // A command builder takes ten children at most, so the Reader menu (slice Q1) and the optional parts' menus share a group.
        Group {
            // The native reader's writes switch (slice Q1): checked while it can send, star, pin, hide and queue; it applies at once and is saved, as the switch in Settings is.
            if app.nativeReaderOn {
                CommandMenu("Reader") {
                    Toggle("Writes", isOn: Binding(get: { app.nativeReaderWritesOn }, set: { app.setNativeReaderWrites($0) }))
                }
            }
            ExtensionMenus(menus: app.ext.menus)
        }
        if dictation.supported {
            CommandMenu("Dictation") {
                // No menu shortcut: a menu fires once on the key going down, and dictation is a held or tapped key (the chord is handled by a key monitor, README "Keyboard ownership").
                Text(dictation.handsFree ? "Mode: hands-free, listening until you stop it"
                     : dictation.pressing ? "Mode: push to talk, in use"
                     : "Mode: ready (tap \(dictation.key.label) or the mic to keep listening, hold to talk)")
                Button(dictation.handsFree ? "Stop Hands-Free Dictation" : "Start Hands-Free Dictation") { dictation.toggleHandsFree() }
                    .disabled(dictation.pressing && !dictation.handsFree)
                // The keyboard key that starts a press: one at a time. The right Command key alone is believed only after a quarter second with nothing else (README "Dictation in the reader's text boxes").
                Picker("Key to Start Dictation", selection: $dictation.key) {
                    ForEach(DictationKey.allCases, id: \.self) { Text($0.menuName).tag($0) }
                }
                Divider()
                Toggle(dictationLabel("Clean Up on This Mac (Apple Intelligence)", dictation.appleAvailability), isOn: $dictation.cleanupApple)
                    .disabled(!dictation.appleAvailability.isAvailable && !dictation.cleanupApple)
                Toggle(dictationLabel("Clean Up with Claude Haiku (sends the words and your agent and project names to Claude)", dictation.haikuAvailability), isOn: $dictation.cleanupHaiku)
                    .disabled(!dictation.haikuAvailability.isAvailable && !dictation.cleanupHaiku)
                Divider()
                ForEach(DictationLanguage.allCases, id: \.self) { l in
                    switch dictation.modelStates[l] {
                    case .installed?: Text("\(l.name) model: installed")
                    case .downloadable?: Button("Install \(l.name) Model\u{2026}") { dictation.installModel(l) }.disabled(dictation.installing != nil)
                    case .unsupported?: Text("\(l.name): not supported on this Mac")
                    case .unavailable?, nil: Text("\(l.name) model: checking\u{2026}")
                    }
                }
                if let note = dictation.installNote { Text(note) }
                Divider()
                Text("Learned words: \(dictation.replacements.count)")
                Button("Forget Learned Words\u{2026}") { DictationMenu.confirmForget(dictation) }.disabled(dictation.replacements.count == 0)
            }
        }
        CommandMenu("Focus") {
            // No shortcuts: every Command chord that is free is already taken (README "Focus sessions").
            switch focus.session.phase {
            case .idle: Button("Start Focus Session…") { app.focusPopoverShown = true }
            case .running: Button("Pause Session") { focus.pauseSession() }
            case .paused: Button("Resume Session") { focus.resumeSession() }
            case .done: Button("Restart \(focus.session.lengthMinutes) min Session") { focus.restart() }
            }
            Button("Add 5 Minutes") { focus.extendSession() }.disabled(!focus.session.isActive)
            Button("Stop Session Early") { focus.stopEarly() }.disabled(!focus.session.isActive)
            Button("Show Focus Controls") { app.focusPopoverShown = true }
            Divider()
            Toggle("Eye Breaks (20-20-20)", isOn: Binding(get: { focus.eyeEnabled }, set: { focus.setEyeEnabled($0) }))
            Button("Skip This Eye Break") { focus.skipBreak() }.disabled(!focus.eye.isOnBreak)
            Divider()
            Button("Set Up Conn Focus…") { app.focusSetupShown = true }
            Button("Check Focus Setup") { app.focusSetupShown = true; Task { await focus.checkSetup() } }
        }
        CommandMenu("Layout") {
            // A view keeps its own number (Editor stays Opt+Cmd+3) when the Agent view is off.
            ForEach(app.viewPolicy.modes) { m in
                Button(m.rawValue) { app.mode = m }
                    .keyboardShortcut(KeyEquivalent(Character("\((CenterMode.allCases.firstIndex(of: m) ?? 0) + 1)")), modifiers: [.command, .option])
            }
            Divider()
            // The Herdr client lens: its keyboard is locked until taken (Cmd+L is the one chord KeyRule gives to "the keyboard goes to the pane"), and Fit Fleet to Window sizes every agent to the pane now.
            Button({ var l = ClientKeyboardLock(); if app.lens.keyboardTaken { l.take() }; return l.menuTitle }()) { app.toggleHerdrKeyboard() }
                .keyboardShortcut("l")
            Button("Fit Fleet to Window") { app.fitHerdrFleetToWindow() }
            Divider()
            // From another view these show the Editor first (as Open... does), then act.
            Toggle("Explorer", isOn: Binding(get: { app.explorerVisible }, set: { on in
                if app.mode != .editor { app.mode = .editor; app.explorerVisible = true } else { app.explorerVisible = on }
            })).keyboardShortcut("b")
            Button("Focus Explorer") { app.mode = .editor; app.editor.toggleExplorerFocus() }.keyboardShortcut("e", modifiers: [.command, .shift])
            Button("Go to File…") { app.mode = .editor; app.editor.showQuickOpen() }.keyboardShortcut("p")
            // A markdown file opens as formatted text with a list of contents and a CSV or TSV file as a table; this switches the open one to its text and back (one key for both), and the toggle below shows or hides the list.
            Button(app.editor.currentIsTable ? (app.editor.currentIsRendered ? "Show Text" : "Show Table") : (app.editor.currentIsRendered ? "Show Markdown Source" : "Show Rendered Markdown")) { app.mode = .editor; app.editor.toggleRenderedView() }
                .keyboardShortcut("v", modifiers: [.command, .shift]).disabled(app.mode != .editor || !app.editor.currentHasRenderedView)
            Toggle("Markdown Contents", isOn: Binding(get: { app.editor.markdownContentsShown }, set: { app.editor.markdownContentsShown = $0 })).disabled(app.mode != .editor || !app.editor.currentIsMarkdownRendered)
            Button("Next Editor Tab") { app.mode = .editor; app.editor.cycleTab(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Editor Tab") { app.mode = .editor; app.editor.cycleTab(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
            // The open tab: pinned tabs stay at the left and survive Close All; a tab moves one place among the tabs of its own kind.
            Button(app.editor.currentIsPinned ? "Unpin Tab" : "Pin Tab") { if let d = app.editor.current { app.editor.togglePin(d) } }
                .keyboardShortcut(TabKeys.pin.key, modifiers: TabKeys.pin.modifiers).disabled(app.mode != .editor || app.editor.current == nil)
            Button("Move Tab Left") { if let d = app.editor.current { app.editor.move(d, .left) } }
                .keyboardShortcut(TabKeys.moveLeft.key, modifiers: TabKeys.moveLeft.modifiers).disabled(!movable(.left))
            Button("Move Tab Right") { if let d = app.editor.current { app.editor.move(d, .right) } }
                .keyboardShortcut(TabKeys.moveRight.key, modifiers: TabKeys.moveRight.modifiers).disabled(!movable(.right))
            Divider()
            if app.agentViewEnabled {
                Button("Make Pane Text Bigger") { app.zoomPane(1) }.keyboardShortcut("=").disabled(app.mode != .agent)
                Button("Make Pane Text Smaller") { app.zoomPane(-1) }.keyboardShortcut("-").disabled(app.mode != .agent)
                Button("Pane Text Fits the Pane") { app.resetPaneZoom() }.keyboardShortcut("0").disabled(app.mode != .agent)
                Divider()
            }
            Button(app.watchOn ? "Leave Watch" : "Watch Several Sessions") { app.watchOn.toggle() }.keyboardShortcut("w", modifiers: [.command, .shift])
            Picker("Watch Columns", selection: Binding(get: { app.watch.count }, set: { app.setWatchCount($0) })) {
                ForEach(Array(WatchLayout.allowedCounts), id: \.self) { Text("\($0) \(WatchLayout.columnsNoun($0))").tag($0) }
            }
            WatchEvenWidthsMenuItem(watch: app.watch, on: app.watchOn)
            WatchPresetMenuItems(watch: app.watch)
            Divider()
            Toggle("Reader and Organizer", isOn: $app.readerToggle).keyboardShortcut("r", modifiers: [.command, .option])
            Toggle("Reader Follows Selected Agent", isOn: $app.readerFollows).keyboardShortcut("f", modifiers: [.command, .option])
            Toggle("Privacy Mode", isOn: $app.privacy).keyboardShortcut("b", modifiers: [.command, .shift])
            // Ctrl+Cmd+S is the system's own key for a sidebar (Finder, Mail); Cmd+B is the Editor's Explorer.
            Button(app.sidebarVisible ? "Hide Sidebar" : "Show Sidebar") { app.sidebarVisible.toggle() }.keyboardShortcut("s", modifiers: [.command, .control])
            Divider()
            Button("Reload Web Panes") { app.reloadWeb() }.keyboardShortcut("r")
        }
    }
}

struct ConnApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let app = MainActor.assumeIsolated { Runtime.model }
    /// Handed to the menu-bar item and the Focus menu (the countdown itself is drawn by `FocusFace`, not by this scene).
    @ObservedObject private var focus = MainActor.assumeIsolated { Runtime.model.focus }
    @ObservedObject private var dictation = MainActor.assumeIsolated { Runtime.model.dictation }

    init() {
        // Test mode: windows come and go without AppKit's show and hide animation. The show animation scales the window on the window server (to 0.98 and up to 1), and `Background`
        // makes the window transparent at once: a window that was left at 0.98 is read back through the window server when a button click is released, so a click at the
        // Editor's tab strip (380 pt from the middle of a 900 pt window) was released 7.8 pt away from where it was sent, outside the 13 pt pin button (EditorTabsCheck).
        if Runtime.config.runsInBackground { UserDefaults.standard.register(defaults: ["NSAutomaticWindowAnimationsEnabled": false]) }
    }

    var body: some Scene {
        // One window: the model and its terminal views are shared, and a second window would fight over them.
        Window("Conn", id: "main") {
            MainView()
                .environmentObject(app)
                .frame(minWidth: CGFloat(WindowColumns.windowMin), minHeight: 600)
        }
        .defaultSize(width: 1500, height: 920)
        .commands { ConnCommands(app: app, focus: focus, dictation: dictation) }

        // Conn's one menu-bar item (MenuBarViews.swift): the logo, the waiting count and, while a focus session exists, its time left. Its menu starts with a focus line.
        // One item, not a second one for the session: a second item was missing from a real menu bar while the toolbar pill showed the countdown, so the time now rides on
        // the item that is always there.
        MenuBarExtra(isInserted: .constant(Runtime.config.showsMenuBarItem)) {
            WaitingMenu(focus: focus, face: focus.face).environmentObject(app)
        } label: {
            MenuBarLabel(app: app, focus: focus, face: focus.face)
        }
        .menuBarExtraStyle(.window)

        Settings { ConnSettingsView().environmentObject(app) }
    }
}

/// The one confirmation the Dictation menu asks for.
@MainActor
enum DictationMenu {
    static func confirmForget(_ dictation: DictationController) {
        let alert = NSAlert()
        alert.messageText = "Forget the \(dictation.replacements.count) learned words?"
        alert.informativeText = "Dictation stops replacing the words you corrected by hand. It learns them again if you correct them again."
        alert.addButton(withTitle: "Forget")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { dictation.forgetLearnedWords() }
    }
}
