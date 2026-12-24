// Dictation in Conn (README "Dictation in the reader's message box"). One controller holds the engine, the settings, the names and the replacement table, and
// speaks to the pages of the Reader pane and of every Watch column through a script message handler (`DictationPage`, `Resources/dictation/page.js`). The engine
// (`ConnDictation`) knows nothing of pages or windows; this file is the glue.
//
// What it never does: send a message (the words land in the box and the page's own Send stays the only way out), start the microphone in a scripted launch, keep audio,
// or write the dictated words, a name or a key to a log.
import SwiftUI
import AppKit
import ConnCore
import ConnDictation

/// What the app knows that the recognizer should be told, ranked by `DictationNames`.
struct DictationNameSources {
    var selected: String?
    var agents: [String] = []
    var sessions: [String] = []
    var projects: [String] = []
}

private struct EventBox: @unchecked Sendable { let event: NSEvent? }

/// Conn's settings store (the standard domain, or a scripted launch's test domain) as the engine module sees it.
final class DictationDefaults: DictationSettings {
    let defaults: UserDefaults
    init(_ defaults: UserDefaults) { self.defaults = defaults }
    func settingData(forKey key: String) -> Data? { defaults.data(forKey: key) }
    func setSettingData(_ data: Data?, forKey key: String) { if let d = data { defaults.set(d, forKey: key) } else { defaults.removeObject(forKey: key) } }
}

@MainActor
final class DictationController: ObservableObject {
    static let appleKey = "conn.dictation.cleanup.apple"
    static let haikuKey = "conn.dictation.cleanup.haiku"
    static let keyKey = "conn.dictation.key"

    private let defaults: UserDefaults
    private let settings: DictationDefaults
    private let environment: [String: String]
    private let keychain: KeychainReading
    private let engine = AppleDictationEngine()

    /// A scripted or background launch must never open the microphone (a test build that asks for it raises a permission prompt): its source refuses, and a check that
    /// drives a press sets this to a file source.
    var makeSource: () throws -> DictationAudioSource
    /// What the recognizer is told, for the page that is dictating (its conversation's agent first). Set by the app model.
    var nameSources: (_ shownSession: String?) -> DictationNameSources = { _ in DictationNameSources() }
    /// The surface a key press belongs to: the one that has the keyboard focus (a web page's message box or a native bar). A check replaces it.
    var focusedBox: () -> (any DictationSurface)? = { nil }
    /// A person's launch starts a press from a page only when Conn is the active app and the page's window has the keyboard, so a page cannot open the microphone while Conn is in the
    /// background. A scripted launch has no key window, so it does not ask (it never opens the real microphone anyway).
    var requiresKeyWindow: Bool
    /// A check's events are made by script and so are not "trusted" by the browser; this tells the pages to accept them. Always false in a person's launch.
    var acceptsSyntheticEvents = false { didSet { if acceptsSyntheticEvents != oldValue { broadcastConfig() } } }
    /// Replaces the two real passes (a check's stand-ins); nil uses Apple's model and Claude Haiku.
    var passesOverride: [CleanupPass]?
    /// The "Open System Settings" button on the microphone note: the Privacy page for the microphone. A scripted launch must never open System Settings (a window that takes the focus), so its
    /// opener does nothing; a check replaces it and counts.
    var openSettings: () -> Void
    /// What the system says about the microphone, read when Conn comes back to the front (it never asks). A check replaces it.
    var microphoneAccess: () -> MicrophoneAccess = { MicrophoneAccess.current() }
    /// Test hook: how many times a page asked for System Settings.
    private(set) var settingsRequests = 0

    /// Which key starts a press from the keyboard: the chord (the default) or the right Command key alone. One at a time; the Dictation menu chooses. Saved in the settings.
    @Published var key: DictationKey {
        didSet {
            guard key != oldValue else { return }
            defaults.set(key.rawValue, forKey: Self.keyKey)
            machine.key = key
            gate.reset()
            broadcastConfig()
        }
    }

    @Published var cleanupApple: Bool { didSet { defaults.set(cleanupApple, forKey: Self.appleKey) } }
    @Published var cleanupHaiku: Bool { didSet { defaults.set(cleanupHaiku, forKey: Self.haikuKey) } }
    @Published private(set) var language = DictationLanguage.default
    @Published private(set) var replacements: ReplacementTable
    @Published private(set) var appleAvailability = CleanupAvailability.unavailable("Checking…")
    @Published private(set) var haikuAvailability = CleanupAvailability.unavailable("Checking…")
    @Published private(set) var modelStates: [DictationLanguage: DictationAssetState] = [:]
    @Published private(set) var installing: DictationLanguage?
    @Published private(set) var installNote: String?
    /// A press is running (the mic is open or its words are being finished).
    @Published private(set) var pressing = false
    /// A press is running in hands-free mode: it listens until a tap, a click, the menu or Escape stops it (README "Dictation in the reader's message box"). The Dictation menu shows it.
    @Published private(set) var handsFree = false

    private struct WeakBox { weak var box: (any DictationSurface)? }
    private var boxes: [ObjectIdentifier: WeakBox] = [:]
    private var registered: [ObjectIdentifier: [String]] = [:]
    /// The pages that said a press has a box to go into (their message box, or a registered box with the keyboard focus). The chord and the menu start only on such a page.
    private var readyPages: Set<ObjectIdentifier> = []
    /// The pages that were shown the "cannot use the microphone" note, so it can be taken away once access is on.
    private var deniedPages: Set<ObjectIdentifier> = []
    /// What the last press on a box wrote and replaced, for the learning that follows an edit.
    private var landings: [ObjectIdentifier: [ReplacementTable.Applied]] = [:]
    private var session: DictationSession?
    private var pressBox: (any DictationSurface)?
    /// The number of the press that is running or ran last, and the last one on each page: a cleanup's answer for an older press is dropped.
    private var pressSerial = 0
    private var latestSerial: [ObjectIdentifier: Int] = [:]
    private var engineUsed = false
    /// How long a press may run before Conn lets go of the microphone itself (the page has the same limit, but a page that is gone cannot keep it).
    var pressLimitSeconds = 120.0
    /// How long a stop may take to land its words before Conn gives up on a recognizer that never finishes and lets go of the press (the words are then lost). A stop the person asked for is
    /// never cancelled by the app going inactive or by the limit; this is the one bound on how long finishing may take.
    var finishGraceSeconds = 15.0
    /// The one state machine for how a press starts and stops (chord, mic button, menu): it decides, and the controller carries out what it says (`perform`).
    private var machine = PushToTalk() {
        didSet { let free = machine.mode == .handsFree; if free != handsFree { handsFree = free } }
    }
    /// The right Command key's gate (README "Dictation in the reader's text boxes"): it believes the key only after a quarter second alone.
    private var gate = LoneKeyGate()
    /// How the gate's one tick is asked for: the wait, then `loneKeyTick`. A check replaces it with nothing and ticks by hand, with the events' own times.
    var scheduleLoneKeyTick: (TimeInterval) -> Void = { _ in }
    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?

    /// Test hooks.
    private(set) var presses = 0
    private(set) var lastNames: [String] = []

    init(defaults: UserDefaults, environment: [String: String] = ProcessInfo.processInfo.environment, keychain: KeychainReading = SystemKeychain(), scripted: Bool) {
        self.defaults = defaults
        self.environment = environment
        self.keychain = keychain
        cleanupApple = defaults.bool(forKey: Self.appleKey)
        cleanupHaiku = defaults.bool(forKey: Self.haikuKey)
        key = DictationKey(rawValue: defaults.string(forKey: Self.keyKey) ?? "") ?? .chord
        settings = DictationDefaults(defaults)
        replacements = ReplacementStore.load(from: settings)
        makeSource = scripted ? { throw DictationAudioError.disabled("The microphone is off in a scripted launch.") } : { MicrophoneSource() }
        openSettings = scripted ? {} : { DictationController.openMicrophoneSettings() }
        requiresKeyWindow = !scripted
        focusedBox = { [weak self] in self?.boxWithKeyboardFocus() }
        machine.key = key
        scheduleLoneKeyTick = { [weak self] wait in
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { MainActor.assumeIsolated { self?.loneKeyTick(at: ProcessInfo.processInfo.systemUptime) } }
        }
        Task { await refresh() }
    }

    var supported: Bool { AppleDictationEngine.isSupported }

    // MARK: pages

    func register(_ box: any DictationSurface) {
        // A surface freed without `unregister` leaves its rows behind, and a new one can be given its address: drop them first.
        for (id, held) in boxes where held.box == nil { boxes[id] = nil; registered[id] = nil; landings[id] = nil; latestSerial[id] = nil; readyPages.remove(id); deniedPages.remove(id) }
        boxes[ObjectIdentifier(box)] = WeakBox(box: box)
    }

    func unregister(_ box: any DictationSurface) {
        let id = ObjectIdentifier(box)
        boxes[id] = nil; registered[id] = nil; landings[id] = nil; latestSerial[id] = nil; readyPages.remove(id); deniedPages.remove(id)
        if pressBox === box { cancelPress() }
    }

    /// The page in a box is a new document, or its web process ended: a press that page started has no button to be let go of, so the microphone is given back.
    func pageChanged(_ box: any DictationSurface) {
        let id = ObjectIdentifier(box)
        readyPages.remove(id); deniedPages.remove(id)
        if pressBox === box { cancelPress() }
    }

    private var liveBoxes: [any DictationSurface] { boxes.values.compactMap(\.box) }

    /// The controller hears `box` (a check asks after the Watch columns are rebuilt).
    func holds(_ box: any DictationSurface) -> Bool { boxes[ObjectIdentifier(box)]?.box === box }

    private func send(_ box: (any DictationSurface)?, _ event: DictationPageEvent) { box?.deliver(event) }

    private func broadcastConfig() { for b in liveBoxes { send(b, .config(language: language, chord: key.label, synthetic: acceptsSyntheticEvents)) } }

    /// A message from a page.
    func handle(_ message: DictationPageMessage, from box: any DictationSurface) {
        switch message {
        case .hello:
            // A script that says hello is a fresh document: a press the old one started is over, and what it said about its boxes and its notes is gone with it.
            let id = ObjectIdentifier(box)
            readyPages.remove(id); deniedPages.remove(id)
            if pressBox === box { cancelPress() }
            send(box, .config(language: language, chord: key.label, synthetic: acceptsSyntheticEvents))
        case .language(let l):
            language = l
            broadcastConfig()
        case .names(let list):
            registered[ObjectIdentifier(box)] = list
        case .start:
            // A press from a page needs the person at Conn: the app active and this page's window the key window.
            if requiresKeyWindow, !(NSApp.isActive && box.isVisible) { return }
            // Another box has the microphone.
            if let busy = pressBox, busy !== box { send(box, .state(.idle, note: "Dictation is busy with another message box.", warn: false)); return }
            // The button going down begins a press; while hands-free is on it is the click that stops it.
            perform(machine.handle(.buttonDown).command, in: box)
        case let .stop(heldFor):
            // The button going up: under the tap time it keeps the press going (hands-free), otherwise it ends it. The page measured how long it was down.
            if pressBox === box { perform(machine.handle(.buttonUp(heldFor: heldFor)).command, in: box) }
        case .finish:
            // Enter or Send in the box while hands-free is on: stop and keep the words (the page did not send the message).
            if pressBox === box { perform(machine.handle(.stopHandsFree).command, in: box) }
        case .cancel:
            if pressBox === box { cancelPress() }
        case let .settle(landed, final, start, end, cleaned, edited):
            // A native surface sends this without `decode`'s checks: a range that is backwards or past the text would trap below.
            guard start >= 0, start <= end, end <= landed.utf16.count else { return }
            learn(from: box, landed: landed, final: final, dictated: start..<end, cleaned: cleaned, edited: edited)
        case .target(let on):
            if on { readyPages.insert(ObjectIdentifier(box)) } else { readyPages.remove(ObjectIdentifier(box)) }
        case .openSettings:
            // Only the page that was shown the note may ask for it, and only while the note stands.
            guard deniedPages.contains(ObjectIdentifier(box)) else { return }
            settingsRequests += 1
            openSettings()
        }
    }

    /// Test hook: whether the page in this box has said a press has a box to go into.
    func isReady(_ box: WebBox) -> Bool { readyPages.contains(ObjectIdentifier(box)) }

    /// Whether a press on this surface has somewhere to put the words. A web page says so itself (`.target`); any other surface is a box.
    private func takesPress(_ box: any DictationSurface) -> Bool { !(box is WebBox) || readyPages.contains(ObjectIdentifier(box)) }

    /// System Settings at Privacy & Security, Microphone.
    static func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
    }

    /// Conn is the front app again: the person may have turned the microphone on in System Settings, so the note that said it was off goes away on every page that showed it.
    func recheckMicrophone() {
        guard !deniedPages.isEmpty, microphoneAccess() == .authorized else { return }
        for id in deniedPages { if let box = boxes[id]?.box { send(box, .note("", warn: false)) } }
        deniedPages.removeAll()
    }

    // MARK: a press

    /// The names for a page: its conversation's agent, the page's registered session names, Herdr's agents and session, the projects.
    func rankedNames(for box: any DictationSurface) -> [String] {
        let s = nameSources(box.shownSession)
        return DictationNames.rank(selected: s.selected, registered: registered[ObjectIdentifier(box)] ?? [], agents: s.agents, sessions: s.sessions, projects: s.projects)
    }

    func beginPress(in box: any DictationSurface) {
        guard session == nil, pressBox == nil else {
            if pressBox !== box { send(box, .state(.idle, note: "Dictation is busy with another message box.", warn: false)) }
            return
        }
        guard supported else { send(box, .state(.idle, note: "Dictation needs macOS 26 or later.", warn: true)); return }
        let source: DictationAudioSource
        do { source = try makeSource() } catch { send(box, .state(.idle, note: "The microphone is not available here.", warn: true)); return }
        presses += 1
        pressSerial += 1
        latestSerial[ObjectIdentifier(box)] = pressSerial
        pressBox = box
        pressing = true
        let names = rankedNames(for: box)
        lastNames = names
        send(box, .state(.preparing, note: nil, warn: false, handsFree: machine.mode == .handsFree))
        // A box that cannot take words cancels as it hears of the press (the native bar: a message in its Undo window, an input method composing). No microphone opens then.
        guard pressBox === box else { return }
        engineUsed = true
        let s = engine.begin(language: language, names: names, source: source)
        session = s
        Task { await refresh() }
        Task { @MainActor [weak self] in
            for await event in s.events { self?.take(event, from: s, in: box) }
            self?.ended(s)
        }
        // A press that nobody ends (the page is gone, the button's release was lost, hands-free left on) lets go of the microphone after the limit: a held press is cancelled, hands-free
        // stops and keeps the words it has.
        let limit = pressLimitSeconds
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
            if let self = self, self.session === s { self.automaticStop(.timeLimit, saying: "Hands-free stopped at its time limit. Your words are in the box.") }
        }
    }

    private func take(_ event: DictationEvent, from s: DictationSession, in box: any DictationSurface) {
        guard session === s else { return }
        switch event {
        case .preparing: break
        // Through the machine: a recognizer that becomes ready just after a stop was asked for must not tell the page it is listening again.
        case .listening: perform(machine.handle(.ready).command, in: box)
        case let .text(settled, live):
            send(box, .text(settled: replacements.apply(to: settled).text, live: replacements.apply(to: live).text))
        case let .finished(raw):
            let r = replacements.apply(to: raw)
            landings[ObjectIdentifier(box)] = r.applied
            let serial = latestSerial[ObjectIdentifier(box)] ?? 0
            send(box, .done(text: r.text, press: serial))
            finishLanding(r.text, in: box, serial: serial)
        case let .failed(failure):
            // A microphone that is off for Conn gets a button to the page that turns it on; the note stays until access is on.
            if failure == .microphoneDenied { deniedPages.insert(ObjectIdentifier(box)); send(box, .state(.idle, note: Self.message(for: failure), warn: true, settings: true)) }
            else { send(box, .state(.idle, note: Self.message(for: failure), warn: true)) }
        }
    }

    private func ended(_ s: DictationSession) {
        guard session === s else { return }
        clearPress()
    }

    /// Nothing is pressing any more: the press and the machine both go back to idle (a key that is still down keeps its own state in the machine).
    private func clearPress() {
        session = nil; pressBox = nil; pressing = false
        _ = machine.handle(.ended)
    }

    /// What the machine decided, carried out. `box` is the page a begin starts in (the others act on the press that is running).
    private func perform(_ command: PushToTalkCommand, in box: (any DictationSurface)?) {
        switch command {
        case .none: break
        case .begin:
            if let box = box { beginPress(in: box) }
            // A begin the app refused (no source, no speech API, another box busy) never became a press: the machine goes back to idle.
            if session == nil { _ = machine.handle(.ended) }
        case .handsFreeOn:
            // A tap let the press go on: the page now shows hands-free, in whatever stage the press is.
            if let box = pressBox { send(box, .state(machine.stage == .listening ? .listening : .preparing, note: nil, warn: false, handsFree: true)) }
        case .listening:
            if let box = pressBox { send(box, .state(.listening, note: nil, warn: false, handsFree: machine.mode == .handsFree)) }
        case .end: endPress()
        case .cancel: cancelPress()
        }
    }

    /// The press ran out of time, or the app is no longer the active app: hands-free stops and keeps its words, a held press is cancelled (the machine says which).
    /// A hands-free press that stops this way says why under the box: it was on without a held key, so it must not go off without a word.
    private func automaticStop(_ input: PushToTalkInput, saying why: String) {
        let outcome = machine.handle(input)
        let box = pressBox
        perform(outcome.command, in: nil)
        if outcome.command == .end, let box = box { send(box, .note(why, warn: false)) }
        // A press the machine did not know of (a check's own) is still let go of.
        if session != nil, machine.stage == .none { cancelPress() }
    }

    /// The app is no longer the active app: no key-up or pointer-up will come for a press whose button or chord was let go while Conn was away.
    func appResigned() {
        gate.reset()
        automaticStop(.appInactive, saying: "Hands-free stopped when Conn went to the background. Your words are in the box.")
    }

    /// The button went up, the chord was released, or a stop was asked for: finish with what was heard.
    func endPress() {
        guard let s = session, let box = pressBox else { return }
        send(box, .state(.finishing, note: nil, warn: false))
        Task { await s.finish() }
        // A finish that never ends (a recognizer that hangs) is given up on after a grace time. Only this bounds it: the limit and the app going inactive leave a stop alone.
        let grace = finishGraceSeconds
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(grace * 1_000_000_000))
            if let self = self, self.session === s { self.cancelPress() }
        }
    }

    /// Escape, or the keyboard was taken away mid-press. Also a box that refuses the press it is being told of, which has no session yet.
    func cancelPress() {
        guard let box = pressBox else { return }
        let running = session
        clearPress()
        send(box, .state(.idle, note: nil, warn: false))
        if let running { Task { await running.cancel() } }
    }

    /// The Dictation menu's Start and Stop Hands-Free Dictation. A start goes to the box with the keyboard, else the one reader box in sight; with neither it does nothing but beep.
    func toggleHandsFree() {
        switch machine.mode {
        case .handsFree: perform(machine.handle(.toggleHandsFree).command, in: nil)
        case .held: return
        case .idle:
            guard session == nil, let box = menuTargetBox() else { NSSound.beep(); return }
            perform(machine.handle(.toggleHandsFree).command, in: box)
        }
    }

    /// The reader box a menu start dictates into: the one with the keyboard, else the only one that is visible in the key window.
    private func menuTargetBox() -> (any DictationSurface)? {
        if let focused = focusedBox() { return focused }
        let visible = liveBoxes.filter { takesPress($0) && $0.isVisible }
        return visible.count == 1 ? visible[0] : nil
    }

    static func message(for failure: DictationFailure) -> String {
        switch failure {
        case .unsupported: return "Dictation needs macOS 26 or later."
        case .assetsMissing(let l): return "The \(l.name) speech model is not on this Mac. Dictation menu, Install \(l.name) Model."
        case .microphoneDenied: return "Conn cannot use the microphone. Allow it in System Settings, Privacy & Security, Microphone."
        case .microphoneRestricted: return "The microphone is restricted on this Mac."
        case .audio(let m), .recognizer(let m): return m
        }
    }

    // MARK: cleanup

    /// The two real passes. Building them asks the Keychain whether an item exists (a call to the security service), so it is done off the main actor.
    private nonisolated static func makePasses(environment: [String: String], keychain: KeychainReading) -> [CleanupPass] {
        [AppleFoundationCleanup(), HaikuCleanup(credentials: HaikuCredentials(environment: environment, keychain: keychain))]
    }

    /// Runs each pass that is on and available over the dictated words only, and shows what passes the rules as a diff. The page decides whether to use it.
    private func finishLanding(_ text: String, in box: any DictationSurface, serial: Int) {
        var wanted = Set<CleanupPassID>()
        if cleanupApple { wanted.insert(.apple) }
        if cleanupHaiku { wanted.insert(.haiku) }
        guard !text.isEmpty, !wanted.isEmpty else { send(box, .state(.idle, note: nil, warn: false)); clearPress(); return }
        let names = lastNames
        let override = passesOverride, env = environment, keychain = keychain
        send(box, .state(.cleaning, note: "Cleaning up\u{2026}", warn: false))
        clearPress()
        Task { @MainActor [weak self] in
            let all = await Task.detached { override ?? DictationController.makePasses(environment: env, keychain: keychain) }.value
            let passes = all.filter { wanted.contains($0.id) }
            var notes: [String] = []
            await withTaskGroup(of: (CleanupPass, Result<String, CleanupFailure>).self) { group in
                for pass in passes {
                    group.addTask {
                        let availability = await pass.availability()
                        guard availability.isAvailable else { return (pass, .failure(.unavailable(availability.reason ?? "Not available."))) }
                        do { return (pass, .success(try await pass.clean(text, names: names))) }
                        catch let f as CleanupFailure { return (pass, .failure(f)) }
                        catch { return (pass, .failure(.failed("The cleanup could not run."))) }
                    }
                }
                for await (pass, result) in group {
                    // Only the press that asked is answered: once another press has begun on this page, an older answer is dropped (it would sit over the new words).
                    guard let self = self, self.latestSerial[ObjectIdentifier(box)] == serial else { continue }
                    switch result {
                    case .failure(let f):
                        // A failure says who it is from ("Claude Haiku could not be reached."), so the title is not put in front of it again.
                        switch f { case .unavailable(let r), .failed(let r): notes.append(r) }
                    case .success(let answer):
                        switch CleanupRules.verdict(raw: text, answer: answer) {
                        case .suggest(let cleaned):
                            self.send(box, .proposal(pass: pass.id.rawValue, title: pass.title, cleaned: cleaned, diff: TextDiff.segments(from: text, to: cleaned), press: serial))
                        case .unchanged: notes.append("\(pass.title): nothing to clean up.")
                        case .rejected(let why): notes.append("\(pass.title): \(why)")
                        }
                    }
                }
            }
            // The end of this press's work: not if a newer press has begun on this page (its own words are being written, and an idle would take them away).
            guard let self = self, self.latestSerial[ObjectIdentifier(box)] == serial else { return }
            self.send(box, .state(.idle, note: notes.isEmpty ? nil : notes.joined(separator: " "), warn: !notes.isEmpty && notes.contains { !$0.hasSuffix("nothing to clean up.") }))
        }
    }

    // MARK: learning

    private func learn(from box: any DictationSurface, landed: String, final: String, dictated: Range<Int>, cleaned: Bool, edited: Bool) {
        let id = ObjectIdentifier(box)
        guard let applied = landings[id] else { return }
        landings[id] = nil
        // Only after a real dictation, only from text a person edited (real input events, which a page's own script cannot make), never after an accepted cleanup.
        guard !cleaned, edited else { return }
        let pairs = ReplacementLearner.pairs(landed: landed, final: final, dictated: dictated, applied: applied)
        guard !pairs.isEmpty else { return }
        var table = replacements
        var changed = false
        for p in pairs { changed = table.learn(raw: p.raw, to: p.to) || changed }
        guard changed else { return }
        replacements = table
        ReplacementStore.save(table, to: settings)
        // Say what was learned, so a surprise is seen at once (and Forget Learned Words is in the menu).
        let list = pairs.prefix(2).map { "\"\($0.raw)\" as \($0.to)" }.joined(separator: ", ")
        send(box, .note("Learned \(list). Dictation menu, Forget Learned Words, undoes it.", warn: false))
    }

    func forgetLearnedWords() {
        var t = replacements
        t.forgetAll()
        replacements = t
        ReplacementStore.save(t, to: settings)
    }

    // MARK: status, models

    func refresh() async {
        if let override = passesOverride {
            if let apple = override.first(where: { $0.id == .apple }) { appleAvailability = await apple.availability() }
            if let haiku = override.first(where: { $0.id == .haiku }) { haikuAvailability = await haiku.availability() }
        } else {
            let env = environment, keychain = keychain
            // The Keychain question and the model's availability are asked off the main actor.
            let answered = await Task.detached { () -> (CleanupAvailability, CleanupAvailability) in
                let passes = DictationController.makePasses(environment: env, keychain: keychain)
                return (await passes[0].availability(), await passes[1].availability())
            }.value
            appleAvailability = answered.0
            haikuAvailability = answered.1
        }
        guard supported else { return }
        var states: [DictationLanguage: DictationAssetState] = [:]
        for l in DictationLanguage.allCases { states[l] = await engine.assetState(for: l) }
        modelStates = states
    }

    /// Only ever from a menu item the owner chose: downloads the language's speech model through the system's asset inventory.
    func installModel(_ language: DictationLanguage) {
        guard installing == nil else { return }
        engineUsed = true
        installing = language
        installNote = "Downloading the \(language.name) model\u{2026}"
        Task { @MainActor in
            do { try await engine.installAssets(for: language) { _ in }; installNote = nil }
            catch { installNote = "The \(language.name) model could not be installed." }
            installing = nil
            await refresh()
        }
    }

    func shutdown() {
        if let s = session { Task { await s.cancel() } }
        clearPress()
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        // Give back the speech models this app reserved, waiting a moment so quitting does not leave them held.
        // Only if this process used the engine: a launch that never pressed has nothing reserved to give back.
        guard engineUsed else { return }
        let done = DispatchSemaphore(value: 0)
        let engine = self.engine
        Task.detached { await engine.releaseReservations(); done.signal() }
        _ = done.wait(timeout: .now() + 1.5)
    }

    // MARK: keys

    /// Starts watching the keyboard for the chord. A background launch has no key window, so it does not.
    func startKeyMonitor() {
        guard monitor == nil, supported else { return }
        // Mouse buttons are only read, never taken: a click while the right Command key is down means it was the start of a Cmd-click, not a press.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            DictationController.monitorResult(self, event)
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appResigned() }
        }
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.recheckMicrophone(); await self?.refresh() }
        }
    }

    static func input(from e: NSEvent) -> PushToTalkInput? {
        var mods: PushToTalkModifiers = []
        let f = e.modifierFlags
        if f.contains(.command) { mods.insert(.command) }
        if f.contains(.shift) { mods.insert(.shift) }
        if f.contains(.option) { mods.insert(.option) }
        if f.contains(.control) { mods.insert(.control) }
        func key() -> String? { e.keyCode == 49 ? "space" : e.keyCode == 53 ? "escape" : (e.charactersIgnoringModifiers ?? "").lowercased() }
        switch e.type {
        case .keyDown: return key().map { .keyDown(key: $0, modifiers: mods, isRepeat: e.isARepeat, at: e.timestamp) }
        case .keyUp: return key().map { .keyUp(key: $0, modifiers: mods, at: e.timestamp) }
        case .flagsChanged: return .flagsChanged(modifiers: mods, at: e.timestamp)
        default: return nil
        }
    }

    /// What the key monitor returns for an event: nil swallows it, the event passes it on. AppKit calls a local monitor on the main thread; the box only carries the event across
    /// the actor check. (`self?.handleKey(e) ?? e` would turn every "swallow" back into the event, so the nil is kept as it is.) A check calls this, not `handleKey`, so a consumed key is
    /// asserted where the monitor decides it.
    nonisolated static func monitorResult(_ controller: DictationController?, _ event: NSEvent) -> NSEvent? {
        guard let controller = controller else { return event }
        let given = EventBox(event: event)
        return MainActor.assumeIsolated { EventBox(event: controller.handleKey(given.event!)) }.event
    }

    /// The decision for one key event: nil swallows it, the event passes it on.
    func handleKey(_ e: NSEvent) -> NSEvent? {
        guard supported else { return e }
        // The lone key's events go through its gate first (a modifier change is never taken, so this never consumes); the chord's rules below are off while it is chosen (the machine's own rule).
        if key == .rightCommand { feedLoneKey(e) }
        guard let input = Self.input(from: e) else { return e }
        var target: (any DictationSurface)?
        switch input {
        case let .keyDown(key, mods, isRepeat, _) where key == PushToTalk.chordKey && mods == PushToTalk.chordModifiers && !isRepeat && !machine.isDown:
            switch machine.mode {
            case .idle:
                // The chord only starts a press when the keyboard is in a reader page or a native reader; anywhere else it is not ours. A press already running (words still being finished) keeps the
                // microphone: the chord is not ours then either.
                target = session == nil ? focusedBox() : nil
                if target == nil { return e }
            case .handsFree:
                // A tap that stops hands-free works wherever the keyboard is in Conn: a press is never stranded by the keyboard moving to another pane.
                break
            case .held:
                // The mic button holds the press.
                return e
            }
        case let .keyDown(key, _, _, _) where key == "escape" && machine.mode == .handsFree:
            // Escape cancels hands-free when the keyboard is in the page that is dictating; anywhere else it is that pane's own (a terminal needs it).
            guard let box = pressBox, focusedBox() === box else { return e }
        default:
            break
        }
        let outcome = machine.handle(input)
        perform(outcome.command, in: target)
        return outcome.consume ? nil : e
    }

    /// The right Command key, from its own events: the device flag 0x10 says which Command key went down or up (`keyCode` 54), and anything else while it is down (a key, a click, another
    /// modifier) says it was the first half of a shortcut. What comes out of the gate goes to the machine as the key's real down and up times.
    private func feedLoneKey(_ e: NSEvent) {
        let waitingBefore = gate.isWaiting
        var out: [LoneKeyEvent] = []
        switch e.type {
        case .flagsChanged:
            if e.keyCode == 54 { out = e.modifierFlags.rawValue & 0x10 != 0 ? gate.keyDown(at: e.timestamp) : gate.keyUp(at: e.timestamp) }
            else { out = gate.otherInput(at: e.timestamp) }
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown:
            out = gate.otherInput(at: e.timestamp)
        default:
            break
        }
        // One tick for each key that starts waiting; one that comes after the key is gone finds nothing to do (the gate judges by the key's own time).
        if gate.isWaiting, !waitingBefore { scheduleLoneKeyTick(LoneKeyGate.waitSeconds) }
        applyLone(out)
    }

    /// The gate's one tick: a key still down and alone after the wait is believed. The timer calls this with the clock; a check calls it with the events' own times.
    func loneKeyTick(at now: TimeInterval) {
        applyLone(gate.tick(at: now))
    }

    /// What the gate said, for the machine. A press starts only when a reader page that has a box has the keyboard, as the chord's does; a tap that stops hands-free works wherever the keyboard is.
    private func applyLone(_ events: [LoneKeyEvent]) {
        for event in events {
            let input: PushToTalkInput
            switch event {
            case .down(let at): input = .loneKeyDown(at: at)
            case .up(let at): input = .loneKeyUp(at: at)
            case .interrupted: input = .loneKeyInterrupted
            }
            var target: (any DictationSurface)?
            if case .loneKeyDown = input, machine.mode == .idle {
                target = session == nil ? focusedBox() : nil
                if target == nil { continue }
            }
            perform(machine.handle(input).command, in: target)
        }
    }

    /// The surface that has the keyboard focus, if any.
    private func boxWithKeyboardFocus() -> (any DictationSurface)? {
        // Only a surface with a box to go into (a page says so itself): a press for a page with nowhere to put the words would open the microphone and close it again.
        liveBoxes.first { $0.hasKeyboardFocus && takesPress($0) }
    }
}
