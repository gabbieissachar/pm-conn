// `--ui-check` steps for dictation in the reader's message box (README "Dictation in the reader's message box"): the app model's own controller, on a Watch column's
// invented lite page (`Resources/fixture/fixture-lite.html`, whose message bar is the reader's own ids with an `<input>` for the box). The audio is a recorded clip (`say`
// makes it in a temporary folder) played by a file source into the real on-device recognizer: the microphone is never opened, so no permission prompt can appear. The page's
// events are dispatched inside the page, the chord's key events are `NSEvent` objects handed to the controller; nothing is synthesised at the window server.
//
//   CONN_UI_CHECK_ONLY=dictation CONN_TEST_DEFAULTS=<name> ./run.sh --fixture --ui-check        (also part of the full --ui-check)
//   CONN_UI_CHECK_SHOT_DIR=<folder> collects the pictures (idle, listening, the cleanup card; light and dark)
//
// Hands-free (a tap of the chord or a click on the mic keeps listening, the next tap stops it) has its own block of steps: the chord's events carry timestamps made by the check, so a tap and
// a hold are exact; the mic button's down and up are dispatched inside the page 80 ms apart by the page's own clock; every way a press ends asserts that the audio source was stopped,
// which is the call that closes the real microphone and puts the menu-bar indicator out.
//
// What it cannot see: the real microphone and its permission prompt, the real reader's textarea (`tools/dictation-browser-check.js` draws the script on the reader's
// own page in a browser), and how it feels at the keyboard. README lists those for the owner.
import SwiftUI
import AVFoundation
import WebKit
import ConnCore
import ConnDictation

struct StandInPass: CleanupPass {
    let id: CleanupPassID
    let title: String
    let answer: @Sendable (String) throws -> String
    var delay: Double = 0
    func availability() async -> CleanupAvailability { .available }
    func clean(_ text: String, names: [String]) async throws -> String {
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        return try answer(text)
    }
}

struct NoKeychain: KeychainReading {
    func exists(service: String, account: String) -> Bool { false }
    func read(service: String, account: String) -> String? { nil }
}

/// A recorded clip as the audio source that counts its starts and stops, so a check can say the source's `stop()` ran (the call that closes the real microphone).
final class CountingSource: DictationAudioSource, @unchecked Sendable {
    private let inner: FileAudioSource
    private let lock = NSLock()
    private var starts = 0, stops = 0, last = ""
    init(url: URL) { inner = FileAudioSource(url: url, paced: true) }
    var startCount: Int { lock.withLock { starts } }
    var stopCount: Int { lock.withLock { stops } }
    /// True when the last thing that happened to the source was a start.
    var isRunning: Bool { lock.withLock { last == "start" } }
    func start(deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void, ended: @escaping @Sendable () -> Void) async throws {
        lock.withLock { starts += 1; last = "start" }
        try await inner.start(deliver: deliver, ended: ended)
    }
    func stop() { lock.withLock { stops += 1; last = "stop" }; inner.stop() }
}

/// A source that cannot start because the microphone is off for Conn: the engine reports it as the "cannot use the microphone" failure. No microphone is opened.
private final class DeniedSource: DictationAudioSource, @unchecked Sendable {
    func start(deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void, ended: @escaping @Sendable () -> Void) async throws { throw DictationAudioError.microphoneDenied }
    func stop() {}
}

final class SourceLog: @unchecked Sendable {
    var all: [CountingSource] = []
}

@MainActor
enum DictationCheck {
    /// A clip of `text` made with `say` (16 kHz mono WAV) in a temporary folder of this process.
    static func clip(_ text: String, voice: String, name: String) -> URL? {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("conn-dictation-check-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(name).wav")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-v", voice, "-o", url.path, "--file-format=WAVE", "--data-format=LEI16@16000", text]
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        return p.terminationStatus == 0 ? url : nil
    }

    static func seconds(_ url: URL) -> Double {
        guard let f = try? AVAudioFile(forReading: url) else { return 0 }
        return Double(f.length) / f.processingFormat.sampleRate
    }

    /// A key event. `at` is its own time (the machine tells a tap from a hold by the events' times, so a check gives them exactly); now when it is not given.
    static func key(_ type: NSEvent.EventType, _ code: UInt16, _ chars: String, flags: NSEvent.ModifierFlags, repeats: Bool = false, at: TimeInterval? = nil) -> NSEvent? {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: at ?? ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                         characters: chars, charactersIgnoringModifiers: chars, isARepeat: repeats, keyCode: code)
    }

    /// The right Command key going down or up as the system reports it: a flags-changed event for key code 54, whose device flag 0x10 (the right Command bit) says which Command key it is.
    private static func rightCommand(down: Bool, at t: TimeInterval, extra: NSEvent.ModifierFlags = []) -> NSEvent? {
        var raw = extra.rawValue
        if down { raw |= NSEvent.ModifierFlags.command.rawValue | 0x10 }
        return NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: raw), timestamp: t, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 54)
    }

    /// Shift joining the right Command key that is down: a flags-changed event for the left Shift key (code 56), with Command's device flag still set.
    private static func shiftJoins(at t: TimeInterval) -> NSEvent? {
        let raw = NSEvent.ModifierFlags.command.rawValue | NSEvent.ModifierFlags.shift.rawValue | 0x10
        return NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: raw), timestamp: t, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56)
    }

    private static func leftClick(at t: TimeInterval) -> NSEvent? {
        NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [.command], timestamp: t, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.endpoint.isStandIn, let win = Capture.mainWindow() else { print("ui-check: SKIP dictation (needs the stand-in Herdr and a window)"); return }
        let controller = model.dictation
        guard controller.supported else { print("ui-check: SKIP dictation (this system has no speech API: macOS 26 or later)"); return }
        let saved = (count: model.watch.count, mode: model.mode, web: model.showWeb, tab: model.webTab, size: win.contentView?.frame.size ?? NSSize(width: 1500, height: 900), appearance: model.appearance)
        let ids = model.snapshot.prioritized.compactMap(\.sessionID).prefix(2).map { $0 }
        guard ids.count == 2 else { report("dictation: two agents with a conversation", false, "agents=\(ids.count)"); return }
        defer {
            controller.makeSource = { throw DictationAudioError.disabled("The microphone is off in a scripted launch.") }
            controller.passesOverride = nil
            controller.cleanupApple = false; controller.cleanupHaiku = false
            controller.forgetLearnedWords()
            controller.focusedBox = { nil }
            controller.acceptsSyntheticEvents = false
            controller.pressLimitSeconds = 120
            controller.finishGraceSeconds = 15
            model.watchOn = false; model.watch.forgetEverything(); model.watch.forgetWidths()
            model.setWatchCount(saved.count); model.mode = saved.mode; model.showWeb = saved.web; model.webTab = saved.tab; model.appearance = saved.appearance
            win.setContentSize(saved.size)
        }
        controller.cleanupApple = false; controller.cleanupHaiku = false
        controller.forgetLearnedWords()
        win.setContentSize(NSSize(width: 1500, height: 900))
        model.mode = .agent; model.showWeb = true; model.webTab = .reader
        model.watch.openAskTurnID = { _ in nil }
        model.watch.forgetEverything(); model.watch.forgetWidths()
        model.setWatchCount(1); model.watchOn = true; await WatchFocusCheck.settle(model, wait: wait)
        model.watch.emptyColumns()
        model.watch.open(session: ids[0])
        await WatchFocusCheck.settle(model, wait: wait)
        guard let column = model.watch.layout.slots[0], let box = model.watch.boxes[column.id] else { report("dictation: a Watch column with its page", false, "no column"); return }
        func js(_ s: String) async -> String { await ReaderPinCheck.js(box, s) }
        // The page's own world is a different JavaScript world from the script's, but the DOM is shared, so what the script draws is read from the page's side.
        func value() async -> String { await js("document.getElementById('dock-text').value") }
        func sent() async -> String { await js("String((window.__sent || []).length)") }
        func micState() async -> String { await js("(function(){var m=document.getElementById('conn-dict-mic'); return m ? (m.getAttribute('data-on')+'/'+m.getAttribute('data-wait')) : 'none'})()") }
        func idle() async -> Bool { await micState() == "0/0" }
        func until(_ secs: Double, _ cond: () async -> Bool) async -> Bool {
            var t = 0.0
            while t < secs { if await cond() { return true }; await wait(0.1); t += 0.1 }
            return await cond()
        }
        func setBox(_ v: String, caret: Int? = nil) async {
            _ = await js("(function(){var b=document.getElementById('dock-text'); b.value=\(String(reflecting: v)); b.focus(); var c=\(caret.map { String($0) } ?? "b.value.length"); b.setSelectionRange(c,c); return 1})()")
        }
        func noteText() async -> String { await js("(function(){var n=document.getElementById('conn-dict-note'); return n && !n.hidden ? n.textContent : ''})()") }

        // 1. The script is in the page: a mic and an EN chip beside the box, which says the chord.
        let ok = await until(15) { await js("String(!!document.getElementById('conn-dict-mic') && !!document.getElementById('dock-text'))") == "true" }
        let chip = await js("(document.getElementById('conn-dict-lang') || {}).textContent || ''")
        let micTitle = await js("(document.getElementById('conn-dict-mic') || {}).title || ''")
        report("dictation: the script is in a Watch column's page with a mic and an EN chip beside the box, and the mic says the chord", ok && chip == "EN" && micTitle.contains(PushToTalk.chordLabel), "mic=\(ok) chip=\(chip) title=\(micTitle)")
        guard ok else { return }
        await WatchFocusCheck.shot("dictation-idle.png")

        // 2. Defaults: both cleanup passes off, the learned table empty, English; Haiku is unavailable with no key anywhere.
        let bare = DictationController(defaults: UserDefaults(suiteName: "conn.dictation.check.\(UUID().uuidString)")!, environment: [:], keychain: NoKeychain(), scripted: true)
        await bare.refresh()
        report("dictation: both cleanups start off, no word is learned, the language is EN, and Claude Haiku is unavailable with no key in the environment or the Keychain",
               !bare.cleanupApple && !bare.cleanupHaiku && bare.replacements.count == 0 && bare.language == .english && !bare.haikuAvailability.isAvailable && bare.haikuAvailability.reason?.contains("No key") == true,
               "apple=\(bare.cleanupApple) haiku=\(bare.cleanupHaiku) learned=\(bare.replacements.count) lang=\(bare.language) haikuAvailability=\(bare.haikuAvailability)")

        // 3. A scripted launch never opens the microphone: the default source refuses and the page says so.
        let before = controller.presses
        controller.beginPress(in: box)
        await wait(0.6)
        let refusal = await noteText()
        report("dictation: in a scripted launch the microphone source refuses and the page says so", controller.presses == before && !controller.pressing && !refusal.isEmpty, "presses=\(controller.presses - before) note=\(refusal)")

        // 3b. A page's own script cannot start the microphone: an event made by script is not trusted, so the mic ignores it, and a person's launch (which asks for the key window) also
        // ignores a message when Conn is not the active app.
        controller.makeSource = { FileAudioSource(url: URL(fileURLWithPath: "/nonexistent.wav"), paced: false) }
        let beforeForged = controller.presses
        _ = await js("(function(){var m=document.getElementById('conn-dict-mic'); m.dispatchEvent(new PointerEvent('pointerdown',{button:0,pointerId:3,bubbles:true})); m.dispatchEvent(new KeyboardEvent('keydown',{key:' ',bubbles:true})); document.getElementById('conn-dict-lang').click(); return 1})()")
        await wait(0.5)
        let forgedLang = controller.language
        let guarded = DictationController(defaults: UserDefaults(suiteName: "conn.dictation.check.\(UUID().uuidString)")!, environment: [:], keychain: NoKeychain(), scripted: false)
        guarded.makeSource = { throw DictationAudioError.disabled("not in a check") }
        guarded.handle(.start, from: box)
        await wait(0.3)
        report("dictation: a press forged by the page's own script (events it made) does not start the microphone or flip the language, and in a person's launch a message needs the active app and the key window",
               controller.presses == beforeForged && !controller.pressing && forgedLang == .english && guarded.requiresKeyWindow && guarded.presses == 0 && !controller.requiresKeyWindow, "presses=\(controller.presses - beforeForged) language=\(forgedLang) guardedPresses=\(guarded.presses)")
        controller.acceptsSyntheticEvents = true
        await wait(0.4)

        guard let english = clip("Ask leader demo to rebase onto main and rerun the tests.", voice: "Samantha", name: "en-rebase") else { report("dictation: a test clip", false, "say failed"); return }
        let length = seconds(english)
        let state = await AppleDictationEngine().assetState(for: .english)
        guard state == .installed else { print("ui-check: SKIP the dictation press steps (the English speech model is not installed: \(state))"); return }
        controller.makeSource = { FileAudioSource(url: english, paced: true) }
        let many = (0..<150).map { "agent-name-\($0)" }
        controller.nameSources = { _ in DictationNameSources(selected: "checkout-flow-fix", agents: many, sessions: ["fake"], projects: ["conn", "base"]) }
        controller.focusedBox = { box }

        /// One press by the mic button: down, the clip plays, up; returns what the box showed while it ran and when it ended.
        struct Sample { var value: String; var mirror: String; var fill: String; var liveOpacity: String; var mic: String }
        func sample() async -> Sample {
            let raw = await js("""
            (function(){ var b=document.getElementById('dock-text'), m=document.querySelector('.conn-dict-mirror'), l=m && m.querySelector('.cd-live'), mic=document.getElementById('conn-dict-mic');
              return JSON.stringify({v:b.value, m:m?m.textContent:'', f:getComputedStyle(b).webkitTextFillColor, o:l?getComputedStyle(l).opacity:'', mic:mic.getAttribute('data-on')+'/'+mic.getAttribute('data-wait')}); })()
            """)
            let d = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: String] ?? [:]
            return Sample(value: d["v"] ?? "", mirror: d["m"] ?? "", fill: d["f"] ?? "", liveOpacity: d["o"] ?? "", mic: d["mic"] ?? "")
        }
        func pressByButton(hold: Double, shot: String? = nil) async -> [Sample] {
            _ = await js("(function(){var m=document.getElementById('conn-dict-mic'); m.dispatchEvent(new PointerEvent('pointerdown',{button:0,pointerId:7,bubbles:true})); return 1})()")
            var samples: [Sample] = []
            var t = 0.0
            var shotTaken = shot == nil
            while t < hold {
                await wait(0.15); t += 0.15; samples.append(await sample())
                // A picture while the words are still coming in: some settled, some live (dimmed).
                if !shotTaken, t >= hold * 0.7, let name = shot, samples.last.map({ !$0.mirror.isEmpty && $0.mic == "1/0" }) == true { shotTaken = true; await WatchFocusCheck.shot(name) }
            }
            _ = await js("(function(){var m=document.getElementById('conn-dict-mic'); m.dispatchEvent(new PointerEvent('pointerup',{button:0,pointerId:7,bubbles:true})); return 1})()")
            _ = await until(60) { await idle() && !controller.pressing }
            await wait(0.3)
            return samples
        }

        // 3c. A press needs a box to go into, and the page says whether it has one: yes with its message box shown, no while the box is hidden, yes again after. (The chord and the menu start
        // only for a page that said yes, so a page with nowhere to put the words never opens the microphone.)
        let readyAtLoad = controller.isReady(box)
        _ = await js("(function(){ var d=document.getElementById('dock'); window.__dockShown = d.style.display; d.style.display='none'; document.dispatchEvent(new Event('focusout',{bubbles:true})); return 1 })()")
        let notReady = await until(3) { !controller.isReady(box) }
        _ = await js("(function(){ document.getElementById('dock').style.display = window.__dockShown || ''; document.dispatchEvent(new Event('focusout',{bubbles:true})); return 1 })()")
        let readyAgain = await until(3) { controller.isReady(box) }
        report("dictation: the page tells Conn whether a press has a box to go into (yes with its message box shown, no while it is hidden, yes again after)", readyAtLoad && notReady && readyAgain,
               "atLoad=\(readyAtLoad) hidden=\(notReady) again=\(readyAgain)")

        // 3d. The microphone is off for Conn: the note carries an Open System Settings button, a click on it asks Conn once (the check's opener counts; real System Settings is never opened),
        // a page that was not shown the note cannot ask, the note stays while access is off, and goes when Conn comes back to the front with access on.
        let savedOpener = controller.openSettings, savedAccess = controller.microphoneAccess
        var opened = 0
        controller.openSettings = { opened += 1 }
        controller.microphoneAccess = { .denied }
        controller.handle(.openSettings, from: box)
        let forgedAsk = opened
        controller.makeSource = { DeniedSource() }
        controller.beginPress(in: box)
        let deniedNote = await until(15) { await js("(function(){var b=document.querySelector('#conn-dict-note button'); return b ? b.textContent : ''})()") == "Open System Settings" }
        let deniedText = await noteText()
        _ = await js("(function(){var b=document.querySelector('#conn-dict-note button'); b.click(); return 1})()")
        _ = await until(3) { opened == 1 }
        controller.recheckMicrophone()
        await wait(0.3)
        let stillThere = await noteText()
        controller.microphoneAccess = { .authorized }
        controller.recheckMicrophone()
        let cleared = await until(3) { await noteText().isEmpty }
        controller.openSettings = savedOpener; controller.microphoneAccess = savedAccess
        controller.makeSource = { FileAudioSource(url: english, paced: true) }
        report("dictation: a denied microphone shows its note with an Open System Settings button that asks Conn once, a page not shown the note cannot ask, and the note goes when access is on",
               forgedAsk == 0 && deniedNote && deniedText.contains("cannot use the microphone") && opened == 1 && stillThere.contains("cannot use the microphone") && cleared && !controller.pressing && controller.settingsRequests >= 1,
               "forged=\(forgedAsk) button=\(deniedNote) note=\(deniedText) opened=\(opened) stayed=\(!stillThere.isEmpty) cleared=\(cleared)")
        _ = await until(5) { !controller.pressing }

        // 4. A press by the mic button at the end of existing text: live words appear dimmed over the box, settle, and nothing is sent.
        await setBox("Note:")
        await wait(0.2)
        let p0 = controller.presses
        let samples = await pressByButton(hold: length + 0.8, shot: "dictation-listening.png")
        let after = await value()
        let listening = samples.filter { $0.mic == "1/0" }
        let mirrored = samples.filter { !$0.mirror.isEmpty }
        let dimmed = samples.contains { $0.liveOpacity != "" && (Double($0.liveOpacity) ?? 1) < 0.9 }
        let hidden = mirrored.allSatisfy { $0.fill.contains("0, 0, 0, 0") || $0.fill.lowercased().contains("transparent") }
        let words = after.lowercased()
        report("dictation: a press by the mic button streams live words over the box (the live ones dimmed), and the box ends with the heard words after the text it had",
               controller.presses == p0 + 1 && !listening.isEmpty && !mirrored.isEmpty && dimmed && hidden && after.hasPrefix("Note: ") && words.contains("main") && words.contains("test"),
               "presses=\(controller.presses - p0) listeningSamples=\(listening.count) mirrored=\(mirrored.count) dimmed=\(dimmed) boxTextHidden=\(hidden) value=\(after)")
        let mirrorGone = await js("String(document.querySelectorAll('.conn-dict-mirror').length)")
        let fillBack = await js("getComputedStyle(document.getElementById('dock-text')).webkitTextFillColor")
        let sentNow = await sent(), idleNow = await idle()
        report("dictation: after the press the mirror is gone, the box shows its own text again, nothing was sent, and the mic is idle",
               mirrorGone == "0" && !fillBack.contains("0, 0, 0, 0") && sentNow == "0" && idleNow, "mirrors=\(mirrorGone) fill=\(fillBack) sent=\(sentNow)")
        let names = controller.lastNames
        report("dictation: the recognizer was given at most 100 names, the conversation's agent first, from the app's own sources",
               names.count == 100 && names.first == "checkout-flow-fix" && names.contains("agent-name-0"), "count=\(names.count) first=\(names.first ?? "-")")

        // 5. A press by the chord, with the caret in the middle of text: the words land between the two halves and a chord outside a box is not taken.
        await setBox("alpha omega", caret: 6)
        controller.focusedBox = { nil }
        let down = key(.keyDown, 49, " ", flags: [.command, .shift])!
        report("dictation: the chord outside a reader message box is left to the system", DictationController.monitorResult(controller, down) === down && controller.presses == p0 + 1, "presses=\(controller.presses - p0)")
        controller.focusedBox = { box }
        let other = key(.keyDown, 40, "k", flags: [.command])!
        report("dictation: another chord passes through", DictationController.monitorResult(controller, other) === other, "")
        let consumed = DictationController.monitorResult(controller, down) == nil
        var held = 0.0
        while held < length + 0.8 { await wait(0.15); held += 0.15 }
        let repeatKey = key(.keyDown, 49, " ", flags: [.command, .shift], repeats: true)!
        let repeatConsumed = DictationController.monitorResult(controller, repeatKey) == nil
        let released = DictationController.monitorResult(controller, key(.keyUp, 49, " ", flags: [.command, .shift])!) == nil
        _ = await until(60) { await idle() && !controller.pressing }
        await wait(0.3)
        let mid = await value().lowercased()
        report("dictation: the chord begins a press, its repeats and key up are consumed, and the words land at the caret between the two halves",
               consumed && repeatConsumed && released && controller.presses == p0 + 2 && mid.hasPrefix("alpha ") && mid.hasSuffix(" omega") && mid.contains("main"),
               "consumed=\(consumed) repeat=\(repeatConsumed) up=\(released) value=\(mid)")

        // 6. Escape during a press throws the words away and gives the box back.
        await setBox("keep this")
        _ = DictationController.monitorResult(controller, down)
        await wait(1.6)
        let esc = key(.keyDown, 53, "\u{1b}", flags: [.command, .shift])!
        let escConsumed = DictationController.monitorResult(controller, esc) == nil
        _ = await until(20) { await idle() && !controller.pressing }
        _ = DictationController.monitorResult(controller, key(.keyUp, 49, " ", flags: [.command, .shift])!)
        let kept = await value(), sentAfterEsc = await sent()
        report("dictation: Escape during a press gives the box back as it was", escConsumed && kept == "keep this" && sentAfterEsc == "0", "value=\(kept)")

        // 6b. The page is loaded again while the mic button is held (a Watch column moving to another conversation does that): Conn lets go of the microphone at once, and the next press works.
        // (Code review finding: the press was tied to the button, not to the page, so a reload left the microphone open and every later press refused.)
        await setBox("")
        _ = await js("(function(){var m=document.getElementById('conn-dict-mic'); m.dispatchEvent(new PointerEvent('pointerdown',{button:0,pointerId:11,bubbles:true})); return 1})()")
        let heldOn = await until(20) { controller.pressing }
        await wait(0.8)
        box.reload()
        let letGo = await until(20) { !controller.pressing }
        await ReaderPinCheck.settled(box, wait: wait)
        let mounted = await until(20) { await js("String(!!document.getElementById('conn-dict-mic') && !!document.getElementById('dock-text'))") == "true" }
        _ = await until(5) { (await micState()) == "0/0" }
        await setBox("")
        _ = await pressByButton(hold: length + 0.8)
        let afterReload = (await value()).lowercased()
        report("dictation: loading the page again during a press lets go of the microphone at once, and the next press works", heldOn && letGo && mounted && afterReload.contains("main"), "held=\(heldOn) letGo=\(letGo) mounted=\(mounted) value=\(afterReload)")

        // 6c. A press nobody ends (the release was lost) is cut after the limit, the box given back.
        controller.pressLimitSeconds = 2
        await setBox("keep this")
        _ = await js("(function(){var m=document.getElementById('conn-dict-mic'); m.dispatchEvent(new PointerEvent('pointerdown',{button:0,pointerId:12,bubbles:true})); return 1})()")
        _ = await until(20) { controller.pressing }
        let cutOff = await until(20) { !controller.pressing }
        _ = await until(10) { await idle() }
        _ = await js("(function(){var m=document.getElementById('conn-dict-mic'); m.dispatchEvent(new PointerEvent('pointerup',{button:0,pointerId:12,bubbles:true})); return 1})()")
        controller.pressLimitSeconds = 120
        let keptAfterLimit = await value(), idleAfterLimit = await idle()
        report("dictation: a press nobody ends is cut after the limit and the box is given back", cutOff && idleAfterLimit && keptAfterLimit == "keep this", "cut=\(cutOff) idle=\(idleAfterLimit) value=\(keptAfterLimit)")

        // 6d. In a hidden Watch column (Watch focus blurs every child of the page's body but leaves the message bar sharp) the live words stay readable: the mirror lives in the bar.
        _ = model.watch.toggleHidden(column: 0)
        await WatchFocusCheck.settle(model, wait: wait)
        await setBox("")
        _ = await js("(function(){var m=document.getElementById('conn-dict-mic'); m.dispatchEvent(new PointerEvent('pointerdown',{button:0,pointerId:13,bubbles:true})); return 1})()")
        _ = await until(60) { await js("String(!!document.querySelector('.conn-dict-mirror .cd-live') && document.querySelector('.conn-dict-mirror').textContent.length > 0)") == "true" }
        let probe = await js("(function(){var m=document.querySelector('.conn-dict-mirror'); if(!m) return ''; var f=getComputedStyle(m).filter, p=m.parentNode.id, inert=!!m.closest('[inert]'); return p+'|'+f+'|'+inert})()")
        _ = await js("(function(){var m=document.getElementById('conn-dict-mic'); m.dispatchEvent(new PointerEvent('pointerup',{button:0,pointerId:13,bubbles:true})); return 1})()")
        _ = await until(60) { await idle() && !controller.pressing }
        _ = model.watch.toggleHidden(column: 0)
        await WatchFocusCheck.settle(model, wait: wait)
        report("dictation: in a hidden Watch column the live words are in the message bar, sharp and not inert", probe == "dock|none|false", "mirror=\(probe)")

        // 6e. Hands-free (README "Dictation in the reader's message box"): a tap of the chord, or a click on the mic, keeps listening after the release and the next tap or click stops it.
        // The chord's events carry times made here (a tap is 80 ms), the mic button's down and up are dispatched in the page by its own clock, and every way a press ends asserts that
        // the audio source was stopped (the call that closes the real microphone and puts the menu-bar indicator out).
        let sources = SourceLog()
        controller.makeSource = { let source = CountingSource(url: english); sources.all.append(source); return source }
        controller.focusedBox = { box }
        let chordFlags: NSEvent.ModifierFlags = [.command, .shift]
        /// The chord pressed and let go `secs` apart by the events' own times; true when the controller consumed both (nil from the key monitor).
        func tapChord(_ secs: Double = 0.08) -> Bool {
            let t = ProcessInfo.processInfo.systemUptime
            let d = DictationController.monitorResult(controller, key(.keyDown, 49, " ", flags: chordFlags, at: t)!) == nil
            let u = DictationController.monitorResult(controller, key(.keyUp, 49, " ", flags: chordFlags, at: t + secs)!) == nil
            return d && u
        }
        func handsAttr() async -> String { await js("(document.getElementById('conn-dict-mic') || { getAttribute: function () { return 'none' } }).getAttribute('data-hands')") }
        func lastSource() -> CountingSource? { sources.all.last }
        /// Hands-free is on, the recognizer is listening and the page shows both.
        func handsFreeListening() async -> Bool {
            await until(30) {
                if !controller.handsFree { return false }
                if await micState() != "1/0" { return false }
                return await handsAttr() == "1"
            }
        }
        func sourceStopped() -> Bool { lastSource().map { $0.stopCount >= 1 && !$0.isRunning } ?? false }
        func releasedSoon() async -> Bool { await until(10) { sourceStopped() } }
        func over() async -> Bool { await until(60) { await idle() && !controller.pressing } }
        /// A click on the mic: down and up in one script call, the up's own time set exactly `holdMs` after the down's (the page measures the two events' times, so a busy Mac cannot make a tap a hold).
        func buttonTap(_ pointer: Int, holdMs: Int = 80) async {
            _ = await js("(function(){var m=document.getElementById('conn-dict-mic'); var d=new PointerEvent('pointerdown',{button:0,pointerId:\(pointer),bubbles:true}); var u=new PointerEvent('pointerup',{button:0,pointerId:\(pointer),bubbles:true}); Object.defineProperty(u,'timeStamp',{value:d.timeStamp+\(holdMs)}); m.dispatchEvent(d); m.dispatchEvent(u); return 1})()")
        }
        func heard(_ word: String) async -> Bool { await until(40) { (await value()).lowercased().contains(word) } }

        // A tap of the chord starts it, and it stays on after the release (and after the clip ran out), with the page showing it.
        await setBox("Note:")
        let hp = controller.presses
        let startedByTap = tapChord()
        let isOn = await handsFreeListening()
        let hint = await noteText()
        let ring = await handsAttr()
        let micName = await js("document.getElementById('conn-dict-mic').getAttribute('aria-label')")
        let sawMain = await heard("main")
        await WatchFocusCheck.shot("dictation-handsfree.png")
        await wait(1.0)
        let stillOn = controller.pressing && controller.handsFree
        report("dictation: tapping the chord starts hands-free: the tap's keys are consumed, it keeps listening after the release and after the clip ran out, the mic is lit with the hands-free ring and says Stop, a note says how to stop, and the words keep coming",
               startedByTap && isOn && hint.lowercased().contains("hands-free") && ring == "1" && micName == "Stop dictation" && sawMain && stillOn && controller.presses == hp + 1,
               "tap=\(startedByTap) on=\(isOn) note=\(hint) ring=\(ring) label=\(micName) heard=\(sawMain) stillOn=\(stillOn) presses=\(controller.presses - hp)")
        // The next tap stops it the way a release does.
        let stoppedByTap = tapChord()
        let overAfterTap = await over()
        await wait(0.3)
        let afterTap = (await value()).lowercased()
        let ringAfter = await handsAttr()
        let hintAfter = await noteText()
        let sentAfterTap = await sent()
        let releasedAfterTap = await releasedSoon()
        report("dictation: tapping again stops hands-free as a release does: the words land after the text that was there, nothing is sent, the mic, its ring and its note go out, and the audio source was stopped",
               stoppedByTap && overAfterTap && !controller.handsFree && afterTap.hasPrefix("note: ") && afterTap.contains("main") && sentAfterTap == "0" && ringAfter == "0" && !hintAfter.lowercased().contains("hands-free") && releasedAfterTap,
               "tap=\(stoppedByTap) over=\(overAfterTap) handsFree=\(controller.handsFree) value=\(afterTap) ring=\(ringAfter) note=\(hintAfter) released=\(releasedAfterTap)")

        // Two quick taps: the second comes while the first is still starting up (a tap during start-up, then a stop racing the recognizer becoming ready). It ends cleanly.
        await setBox("")
        let q0 = ProcessInfo.processInfo.systemUptime
        let quick = [key(.keyDown, 49, " ", flags: chordFlags, at: q0)!, key(.keyUp, 49, " ", flags: chordFlags, at: q0 + 0.05)!, key(.keyDown, 49, " ", flags: chordFlags, at: q0 + 0.2)!, key(.keyUp, 49, " ", flags: chordFlags, at: q0 + 0.25)!]
        let quickConsumed = quick.map { DictationController.monitorResult(controller, $0) == nil }
        let quickOver = await over()
        let quickReleased = await releasedSoon()
        let quickRing = await handsAttr()
        report("dictation: a second tap while the first is still starting up ends the press cleanly: the press finishes, the audio source is stopped, nothing stays on",
               quickConsumed.allSatisfy { $0 } && quickOver && !controller.handsFree && quickReleased && quickRing == "0", "consumed=\(quickConsumed) over=\(quickOver) released=\(quickReleased) ring=\(quickRing)")

        // Escape through the key monitor cancels hands-free when the keyboard is in the page that is dictating; with the keyboard anywhere else it is not taken.
        await setBox("keep this")
        let escElsewhereEvent = key(.keyDown, 53, "\u{1b}", flags: [])!
        _ = tapChord()
        let onForEsc = await handsFreeListening()
        controller.focusedBox = { nil }
        let escLeftAlone = DictationController.monitorResult(controller, escElsewhereEvent) === escElsewhereEvent && controller.handsFree
        controller.focusedBox = { box }
        let escTaken = DictationController.monitorResult(controller, key(.keyDown, 53, "\u{1b}", flags: [])!) == nil
        let escOver = await over()
        let escValue = await value()
        let escReleased = await releasedSoon()
        let escRing = await handsAttr()
        report("dictation: Escape cancels hands-free when the keyboard is in the page that is dictating (and is left to the pane anywhere else): the box is given back and the audio source is stopped",
               onForEsc && escLeftAlone && escTaken && escOver && !controller.handsFree && escValue == "keep this" && escReleased && escRing == "0",
               "on=\(onForEsc) leftAlone=\(escLeftAlone) taken=\(escTaken) over=\(escOver) value=\(escValue) released=\(escReleased)")
        // The tap that stops hands-free works wherever the keyboard is in Conn (a press is never stranded by the keyboard moving to another pane), and a chord pressed while the mic button holds
        // the press is not the chord's (code review finding).
        await setBox("elsewhere")
        _ = tapChord()
        let onForAnywhere = await handsFreeListening()
        controller.focusedBox = { nil }
        let anywhereTap = tapChord()
        let anywhereOver = await over()
        let anywhereValue = (await value()).lowercased()
        let anywhereReleased = await releasedSoon()
        report("dictation: the second tap stops hands-free even when the keyboard is not in a reader box",
               onForAnywhere && anywhereTap && anywhereOver && !controller.handsFree && anywhereValue.hasPrefix("elsewhere") && anywhereReleased, "on=\(onForAnywhere) tap=\(anywhereTap) over=\(anywhereOver) value=\(anywhereValue) released=\(anywhereReleased)")
        controller.focusedBox = { box }
        await setBox("")
        _ = await js("(function(){var m=document.getElementById('conn-dict-mic'); m.dispatchEvent(new PointerEvent('pointerdown',{button:0,pointerId:24,bubbles:true})); return 1})()")
        _ = await until(20) { controller.pressing }
        let beforeChord = controller.presses
        let chordWhileHeld = key(.keyDown, 49, " ", flags: chordFlags)!
        let chordPassed = DictationController.monitorResult(controller, chordWhileHeld) === chordWhileHeld
        await wait(0.5)
        _ = await js("(function(){var m=document.getElementById('conn-dict-mic'); m.dispatchEvent(new PointerEvent('pointerup',{button:0,pointerId:24,bubbles:true})); return 1})()")
        let heldByButtonOver = await over()
        report("dictation: the chord pressed while the mic button holds the press is not taken and starts nothing",
               chordPassed && controller.presses == beforeChord && heldByButtonOver && !controller.handsFree, "passed=\(chordPassed) presses=\(controller.presses - beforeChord) over=\(heldByButtonOver)")
        // The page's own Escape handler (the one the held button uses) does the same.
        await setBox("keep this too")
        _ = tapChord()
        let onForPageEsc = await handsFreeListening()
        _ = await js("(function(){window.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true,cancelable:true})); return 1})()")
        let pageEscOver = await over()
        let pageEscValue = await value()
        let pageEscReleased = await releasedSoon()
        report("dictation: Escape in the page cancels hands-free too: the box is given back, the controller lets go and the audio source is stopped",
               onForPageEsc && pageEscOver && !controller.handsFree && pageEscValue == "keep this too" && pageEscReleased, "on=\(onForPageEsc) over=\(pageEscOver) value=\(pageEscValue) released=\(pageEscReleased)")

        // 6f. The key picker (README "Dictation in the reader's text boxes"): the right Command key alone stands in for the chord. Its events carry their own times and the gate's tick is made by hand with
        // the events' time (no real timer runs), so a tap, a hold and a shortcut are exact. A modifier change is never taken from the app.
        controller.key = .rightCommand
        controller.scheduleLoneKeyTick = { _ in }
        let keySaved = AppModel.defaults.string(forKey: DictationController.keyKey)
        func lone(_ isDown: Bool, _ at: Double, extra: NSEvent.ModifierFlags = []) -> Bool {
            guard let e = rightCommand(down: isDown, at: at, extra: extra) else { return false }
            return DictationController.monitorResult(controller, e) === e
        }
        func loneTap(_ at: Double, _ secs: Double = 0.08) -> Bool { let d = lone(true, at); let u = lone(false, at + secs); return d && u }
        let chordDown = key(.keyDown, 49, " ", flags: chordFlags)!
        let k0 = controller.presses
        let chordOff = DictationController.monitorResult(controller, chordDown) === chordDown && controller.presses == k0 && !controller.pressing
        _ = DictationController.monitorResult(controller, key(.keyUp, 49, " ", flags: chordFlags)!)
        report("dictation: with the right Command key chosen the choice is saved and the chord does nothing (it passes to the system)", controller.key == .rightCommand && keySaved == "rightCommand" && chordOff, "saved=\(keySaved ?? "nil") chordOff=\(chordOff)")
        // A tap starts hands-free (its flag changes are not taken); the page says how to stop in the key's words; the next tap stops it.
        await setBox("Note:")
        var tk = ProcessInfo.processInfo.systemUptime
        let loneStart = loneTap(tk)
        let loneOn = await handsFreeListening()
        let loneHint = await noteText()
        let loneStarted = controller.presses == k0 + 1
        _ = await heard("main")
        _ = loneTap(tk + 5)
        let loneOver = await over()
        let loneValue = (await value()).lowercased()
        let loneReleased = await releasedSoon()
        report("dictation: a tap of the right Command key starts hands-free (nothing is taken from the app), the page names the key, and the next tap stops it and lands the words",
               loneStart && loneOn && loneStarted && loneHint.contains("Right \u{2318}") && loneOver && !controller.handsFree && loneValue.hasPrefix("note: ") && loneValue.contains("main") && loneReleased,
               "start=\(loneStart) on=\(loneOn) presses=\(controller.presses - k0) hint=\(loneHint) over=\(loneOver) value=\(loneValue) released=\(loneReleased)")
        // A hold begins when the wait is over and ends at the key's release: push to talk, by the key's own length.
        await setBox("")
        tk = ProcessInfo.processInfo.systemUptime
        _ = lone(true, tk)
        let notYet = !controller.pressing
        controller.loneKeyTick(at: tk + 0.249)
        let stillNot = !controller.pressing
        controller.loneKeyTick(at: tk + 0.26)
        let began = await until(10) { controller.pressing } && !controller.handsFree
        let heldHeard = await heard("main")
        _ = lone(false, tk + 1.5)
        let heldOver = await over()
        let heldValue = (await value()).lowercased()
        report("dictation: holding the key is push to talk: nothing for the first quarter second, the press begins when the wait is over, and the release lets it land",
               notYet && stillNot && began && heldHeard && heldOver && !controller.handsFree && heldValue.contains("main"), "notYet=\(notYet) stillNot=\(stillNot) began=\(began) heard=\(heldHeard) over=\(heldOver)")
        // A shortcut with the key never starts a press: a key or a click or another modifier inside the wait, however long the key is held.
        await setBox("untouched")
        let sc0 = controller.presses
        tk = ProcessInfo.processInfo.systemUptime
        _ = lone(true, tk)
        let cmdC = key(.keyDown, 8, "c", flags: [.command], at: tk + 0.1)!
        let cmdCPassed = DictationController.monitorResult(controller, cmdC) === cmdC
        controller.loneKeyTick(at: tk + 0.4)
        _ = lone(false, tk + 0.5)
        tk += 2
        _ = lone(true, tk)
        let click = leftClick(at: tk + 0.05)!
        let clickPassed = DictationController.monitorResult(controller, click) === click
        controller.loneKeyTick(at: tk + 0.4)
        _ = lone(false, tk + 0.6)
        tk += 2
        _ = lone(true, tk)
        let shiftEvent = shiftJoins(at: tk + 0.1)!
        let shiftPassed = DictationController.monitorResult(controller, shiftEvent) === shiftEvent       // Shift joins: Cmd+Shift is a chord of someone else's
        controller.loneKeyTick(at: tk + 0.4)
        _ = lone(false, tk + 0.5)
        await wait(0.3)
        let shortcutValue = await value()
        report("dictation: Cmd+C, a Cmd-click and Cmd+Shift with the key never start a press, and the keys and the click reach the app", cmdCPassed && clickPassed && shiftPassed && controller.presses == sc0 && !controller.pressing && !controller.handsFree && shortcutValue == "untouched",
               "cmdC=\(cmdCPassed) click=\(clickPassed) presses=\(controller.presses - sc0) value=\(shortcutValue)")
        // Another key after the press began (held longer than the wait) takes the press back and the box is left as it was.
        tk = ProcessInfo.processInfo.systemUptime
        _ = lone(true, tk)
        controller.loneKeyTick(at: tk + 0.26)
        let beganThenShortcut = await until(10) { controller.pressing }
        let late = key(.keyDown, 8, "c", flags: [.command], at: tk + 0.4)!
        let latePassed = DictationController.monitorResult(controller, late) === late
        let lateEnded = await over()
        _ = lone(false, tk + 0.6)
        let lateReleased = await releasedSoon()
        let slowShortcutValue = await value()
        report("dictation: a key pressed after the press began (a slow Cmd+C) takes the press back, passes the key on and lets go of the microphone", beganThenShortcut && latePassed && lateEnded && !controller.handsFree && slowShortcutValue == "untouched" && lateReleased,
               "began=\(beganThenShortcut) passed=\(latePassed) over=\(lateEnded) value=\(slowShortcutValue) released=\(lateReleased)")
        // Not ours without a reader box: a hold with the keyboard elsewhere starts nothing, and a tap that stops hands-free works wherever the keyboard is.
        controller.focusedBox = { nil }
        let n0 = controller.presses
        tk = ProcessInfo.processInfo.systemUptime
        _ = lone(true, tk); controller.loneKeyTick(at: tk + 0.3); _ = lone(false, tk + 0.5)
        _ = loneTap(tk + 3)
        let elsewhereQuiet = controller.presses == n0 && !controller.pressing
        controller.focusedBox = { box }
        await setBox("elsewhere too")
        _ = loneTap(tk + 6)
        let loneOn2 = await handsFreeListening()
        controller.focusedBox = { nil }
        _ = loneTap(tk + 9)
        let loneAnywhere = await over()
        controller.focusedBox = { box }
        report("dictation: the key starts nothing unless a reader box has the keyboard, and its tap stops hands-free wherever the keyboard is", elsewhereQuiet && loneOn2 && loneAnywhere && !controller.handsFree,
               "quiet=\(elsewhereQuiet) on=\(loneOn2) stopped=\(loneAnywhere)")
        // Back to the chord: the key does nothing, the chord works as before, and the choice is saved.
        controller.key = .chord
        let c0 = controller.presses
        tk = ProcessInfo.processInfo.systemUptime
        _ = lone(true, tk); controller.loneKeyTick(at: tk + 0.3); _ = lone(false, tk + 0.5)
        let loneOff = controller.presses == c0 && !controller.pressing
        await setBox("")
        let chordBack = tapChord()
        let chordOn = await handsFreeListening()
        let chordHint = await noteText()
        _ = tapChord()
        let chordOver = await over()
        report("dictation: back on the chord the key does nothing, the chord starts and stops hands-free again with its own name on the page, and the choice is saved",
               controller.key == .chord && loneOff && chordBack && chordOn && chordHint.contains(PushToTalk.chordLabel) && chordOver && AppModel.defaults.string(forKey: DictationController.keyKey) == "chord",
               "loneOff=\(loneOff) chord=\(chordBack) on=\(chordOn) hint=\(chordHint) over=\(chordOver) saved=\(AppModel.defaults.string(forKey: DictationController.keyKey) ?? "nil")")
        report("dictation: the lone key is an app key by the keyboard rule (it carries Command)", KeyRule.route(KeyChord("rightcommand", [.command])) == .app, "")

        // The mic button: a click toggles hands-free on, a second click off; a hold is still push to talk.
        await setBox("")
        await buttonTap(21)
        let btnOn = await handsFreeListening()
        let btnHeard = await heard("main")
        await buttonTap(22)
        let btnOver = await over()
        await wait(0.3)
        let btnValue = (await value()).lowercased()
        let btnReleased = await releasedSoon()
        let btnSent = await sent()
        report("dictation: a click on the mic toggles hands-free on, the words keep coming, and a second click toggles it off and lands them",
               btnOn && btnHeard && btnOver && !controller.handsFree && btnValue.contains("main") && btnReleased && btnSent == "0", "on=\(btnOn) heard=\(btnHeard) over=\(btnOver) value=\(btnValue) released=\(btnReleased)")
        await setBox("")
        _ = await js("(function(){var m=document.getElementById('conn-dict-mic'); m.dispatchEvent(new PointerEvent('pointerdown',{button:0,pointerId:23,bubbles:true})); return 1})()")
        _ = await until(20) { controller.pressing }
        await wait(0.8)
        let heldIsFree = controller.handsFree
        _ = await js("(function(){var m=document.getElementById('conn-dict-mic'); m.dispatchEvent(new PointerEvent('pointerup',{button:0,pointerId:23,bubbles:true})); return 1})()")
        let holdOver = await over()
        let holdReleased = await releasedSoon()
        report("dictation: pressing and holding the mic is still push to talk: it is not hands-free while held and it ends on release",
               !heldIsFree && holdOver && !controller.handsFree && holdReleased, "heldHandsFree=\(heldIsFree) over=\(holdOver) released=\(holdReleased)")

        // The Dictation menu starts and stops hands-free (the box with the keyboard is the target).
        await setBox("")
        controller.toggleHandsFree()
        let menuOn = await handsFreeListening()
        controller.toggleHandsFree()
        let menuOver = await over()
        let menuReleased = await releasedSoon()
        report("dictation: the Dictation menu's item starts hands-free in the box with the keyboard and stops it again",
               menuOn && menuOver && !controller.handsFree && menuReleased, "on=\(menuOn) over=\(menuOver) released=\(menuReleased)")

        // The automatic stops. The page loading again ends hands-free (its page is gone), and the next press works.
        await setBox("")
        _ = tapChord()
        let reloadOn = await handsFreeListening()
        box.reload()
        let reloadLetGo = await until(20) { !controller.pressing }
        let reloadNotFree = !controller.handsFree
        let reloadReleased = await releasedSoon()
        await ReaderPinCheck.settled(box, wait: wait)
        let remounted = await until(20) { await js("String(!!document.getElementById('conn-dict-mic') && !!document.getElementById('dock-text'))") == "true" }
        _ = await until(5) { (await micState()) == "0/0" }
        await setBox("")
        _ = tapChord()
        let againOn = await handsFreeListening()
        _ = tapChord()
        let againOver = await over()
        report("dictation: loading the page again during hands-free lets go of the microphone at once, and a tap starts hands-free again afterwards",
               reloadOn && reloadLetGo && reloadNotFree && reloadReleased && remounted && againOn && againOver && !controller.handsFree,
               "on=\(reloadOn) letGo=\(reloadLetGo) notFree=\(reloadNotFree) released=\(reloadReleased) remounted=\(remounted) againOn=\(againOn) againOver=\(againOver)")
        // The app going inactive stops hands-free and keeps its words; it cancels a held press, as it always did.
        await setBox("")
        _ = tapChord()
        let inactiveOn = await handsFreeListening()
        let inactiveHeard = await heard("ask")
        controller.appResigned()
        let inactiveNote = await until(10) { (await noteText()).lowercased().contains("hands-free stopped when conn went to the background") }
        let inactiveOver = await over()
        let inactiveValue = (await value()).lowercased()
        let inactiveReleased = await releasedSoon()
        report("dictation: the app going inactive during hands-free stops it, says so under the box, keeps the words heard so far and lets go of the microphone",
               inactiveOn && inactiveHeard && inactiveNote && inactiveOver && !controller.handsFree && inactiveValue.contains("ask") && inactiveReleased, "on=\(inactiveOn) note=\(inactiveNote) over=\(inactiveOver) value=\(inactiveValue) released=\(inactiveReleased)")
        // A stop that was already asked for is not undone by the app going inactive a moment later (code review finding): the words land.
        await setBox("")
        _ = tapChord()
        let lateOn = await handsFreeListening()
        let lateHeard = await heard("ask")
        _ = tapChord()
        controller.appResigned()
        let lateOver = await over()
        let lateValue = (await value()).lowercased()
        report("dictation: the app going inactive just after the tap that stops hands-free does not throw the words away", lateOn && lateHeard && lateOver && lateValue.contains("ask"), "on=\(lateOn) over=\(lateOver) value=\(lateValue)")
        // A finish that never ends is given up on after the grace time and the box is given back (the recognizer here finishes, so the grace is made shorter than any finish can be).
        controller.finishGraceSeconds = 0.001
        await setBox("keep this")
        _ = tapChord()
        let graceOn = await handsFreeListening()
        _ = tapChord()
        let graceOver = await over()
        let graceValue = await value()
        let graceReleased = await releasedSoon()
        controller.finishGraceSeconds = 15
        report("dictation: a stop whose words do not land within the grace time is given up on: the box is given back and the audio source is stopped",
               graceOn && graceOver && graceValue == "keep this" && graceReleased, "on=\(graceOn) over=\(graceOver) value=\(graceValue) released=\(graceReleased)")
        await setBox("keep held")
        _ = DictationController.monitorResult(controller, key(.keyDown, 49, " ", flags: chordFlags)!)
        let heldPressOn = await until(20) { controller.pressing }
        controller.appResigned()
        let heldPressOver = await over()
        _ = DictationController.monitorResult(controller, key(.keyUp, 49, " ", flags: chordFlags)!)
        let heldPressValue = await value()
        report("dictation: the app going inactive during a held press cancels it and gives the box back, as before hands-free existed",
               heldPressOn && heldPressOver && heldPressValue == "keep held", "on=\(heldPressOn) over=\(heldPressOver) value=\(heldPressValue)")
        // The time limit stops hands-free and keeps its words (a limit of 5 s lets the clip's words in first). The limit is 120 s in a person's launch.
        controller.pressLimitSeconds = 5
        await setBox("")
        _ = tapChord()
        let limitOn = await until(20) { controller.handsFree }
        let limitNote = await until(30) { (await noteText()).lowercased().contains("hands-free stopped at its time limit") }
        let limitOver = await until(60) { !controller.pressing }
        _ = await until(60) { await idle() }
        controller.pressLimitSeconds = 120
        let limitValue = (await value()).lowercased()
        let limitReleased = await releasedSoon()
        report("dictation: the time limit stops hands-free, says so under the box, keeps the words and lets go of the microphone",
               limitOn && limitNote && limitOver && !controller.handsFree && limitValue.contains("main") && limitReleased, "on=\(limitOn) note=\(limitNote) over=\(limitOver) value=\(limitValue) released=\(limitReleased)")

        // While hands-free is on, Enter in the box and the page's Send stop it and keep the words; nothing is sent. Without hands-free they do what the page always did.
        for (name, trigger) in [("Enter", "document.getElementById('dock-text').dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',bubbles:true,cancelable:true}))"),
                                ("Send", "document.getElementById('dock-send').click()")] {
            await setBox("")
            _ = tapChord()
            let on = await handsFreeListening()
            let said = await heard("ask")
            _ = await js("(function(){\(trigger); return 1})()")
            let stopped = await over()
            await wait(0.3)
            let kept = (await value()).lowercased()
            let nothingSent = await sent()
            report("dictation: \(name) while hands-free is on stops it and keeps the words, and the message is not sent",
                   on && said && stopped && !controller.handsFree && kept.contains("ask") && nothingSent == "0", "on=\(on) said=\(said) stopped=\(stopped) value=\(kept) sent=\(nothingSent)")
        }
        await setBox("plain words")
        _ = await js("(function(){document.getElementById('dock-text').dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',bubbles:true,cancelable:true})); return 1})()")
        let plainSent = await sent()
        _ = await js("(function(){window.__sent = []; return 1})()")
        report("dictation: with hands-free off, Enter does what the page always did", plainSent == "1", "sent=\(plainSent)")
        controller.makeSource = { FileAudioSource(url: english, paced: true) }

        // 7. The replacement table: a real edit of dictated text, settled by a press on Send, is learned; the next press applies it. An edit the page's own script makes is not.
        await setBox("")
        _ = await pressByButton(hold: length + 0.8)
        let landed = await value()
        // The heard words for a name ("leader demo") corrected to the name with its dash, as a person would: a recognizer mistake over a name, which the learner keeps.
        let edited = landed.replacingOccurrences(of: "leader,? demo", with: "leader-demo", options: [.regularExpression, .caseInsensitive])
        let editJS = "(function(){var b=document.getElementById('dock-text'); b.value=\(String(reflecting: edited)); b.dispatchEvent(new Event('input',{bubbles:true})); document.getElementById('dock-send').dispatchEvent(new PointerEvent('pointerdown',{bubbles:true})); return 1})()"
        controller.acceptsSyntheticEvents = false
        await wait(0.3)
        _ = await js(editJS)
        await wait(0.6)
        let forgedLearn = controller.replacements.count
        controller.acceptsSyntheticEvents = true
        await wait(0.3)
        _ = await js(editJS)
        _ = await until(5) { controller.replacements.count == 1 }
        let sentAfterLearn = await sent()
        let learnedNote = await until(5) { (await noteText()).contains("Learned") }
        report("dictation: an edit made by the page's own script teaches nothing, a real edit of dictated text settled by a press on Send is learned as an exact replacement and said so (and Send itself was not pressed)",
               forgedLearn == 0 && controller.replacements.entries.values.contains("leader-demo") && edited != landed && sentAfterLearn == "0" && learnedNote, "forged=\(forgedLearn) table=\(controller.replacements.entries) note=\(await noteText())")
        await setBox("")
        _ = await pressByButton(hold: length + 0.8)
        let again = await value()
        report("dictation: the next press applies the learned replacement", again.contains("leader-demo") && !again.lowercased().contains("leader demo"), "value=\(again)")

        // 8. The EN/VI chip: a click switches the next press to Vietnamese and a second click back; the controller holds the language.
        _ = await js("(function(){document.getElementById('conn-dict-lang').click(); return 1})()")
        _ = await until(3) { controller.language == .vietnamese }
        let viChip = await js("document.getElementById('conn-dict-lang').textContent")
        _ = await js("(function(){document.getElementById('conn-dict-lang').click(); return 1})()")
        _ = await until(3) { controller.language == .english }
        report("dictation: the EN/VI chip switches the next press's language and back", viChip == "VI" && controller.language == .english, "chip=\(viChip) language=\(controller.language)")
        if await AppleDictationEngine().assetState(for: .vietnamese) == .installed, let vi = clip("Xin chào, hôm nay chúng ta kiểm tra bản mới của ứng dụng.", voice: "Linh", name: "vi-hello") {
            controller.makeSource = { FileAudioSource(url: vi, paced: true) }
            _ = await js("(function(){document.getElementById('conn-dict-lang').click(); return 1})()")
            _ = await until(3) { controller.language == .vietnamese }
            await setBox("")
            _ = await pressByButton(hold: seconds(vi) + 0.8)
            let heard = (await value()).lowercased()
            report("dictation: a Vietnamese press (vi-VN) hears the clip", heard.contains("chào"), "value=\(heard)")
            _ = await js("(function(){document.getElementById('conn-dict-lang').click(); return 1})()")
            _ = await until(3) { controller.language == .english }
            controller.makeSource = { FileAudioSource(url: english, paced: true) }
        } else {
            print("ui-check: SKIP the Vietnamese press (the vi-VN speech model is not installed here; the menu offers its install)")
        }

        // 9. Cleanup: each pass shows a diff against the dictated words; Use applies it; one Undo restores them; an edit while a suggestion waits drops it; a failing pass says why.
        controller.forgetLearnedWords()
        controller.passesOverride = [
            StandInPass(id: .apple, title: "Apple Intelligence, on this Mac", answer: { $0.replacingOccurrences(of: "main", with: "./main.sh") }),
            StandInPass(id: .haiku, title: "Claude Haiku", answer: { _ in throw CleanupFailure.failed("Claude Haiku could not be reached.") }),
        ]
        controller.cleanupApple = true; controller.cleanupHaiku = true
        await setBox("")
        _ = await pressByButton(hold: length + 0.8)
        let dictated = await value()
        let cardUp = await until(15) { await js("String(document.querySelectorAll('.conn-dict-card').length)") == "1" }
        let diffHas = await js("(function(){var c=document.querySelector('.conn-dict-card'); return c ? (c.querySelectorAll('ins').length+'/'+c.querySelectorAll('del').length) : ''})()")
        let failNote = await until(10) { (await noteText()).contains("Claude Haiku") }
        let holdsDictated = await value() == dictated, noteNow = await noteText()
        report("dictation: with both cleanups on, the working pass shows its diff against the dictated words and the failing pass says why, and the box still holds the dictated words",
               cardUp && diffHas == "1/1" && failNote && holdsDictated, "card=\(cardUp) ins/del=\(diffHas) note=\(noteNow)")
        await WatchFocusCheck.shot("dictation-card.png")
        _ = await js("(function(){document.querySelector('.conn-dict-card .cd-use').click(); return 1})()")
        let used = await value()
        let undoShown = await js("(function(){var n=document.getElementById('conn-dict-note'); return n && !n.hidden && n.textContent.indexOf('Undo')>=0 ? 'yes':'no'})()")
        _ = await js("(function(){var bs=document.querySelectorAll('#conn-dict-note button'); bs[bs.length-1].click(); return 1})()")
        let undone = await value()
        report("dictation: Use it applies the cleanup, and one Undo brings the dictated words back", used.contains("./main.sh") && undoShown == "yes" && undone == dictated, "used=\(used) undone=\(undone)")
        // An edit while a suggestion waits makes it stale.
        await setBox("")
        _ = await pressByButton(hold: length + 0.8)
        _ = await until(15) { await js("String(document.querySelectorAll('.conn-dict-card').length)") == "1" }
        _ = await js("(function(){var b=document.getElementById('dock-text'); b.value=b.value+' extra'; b.dispatchEvent(new Event('input',{bubbles:true})); return 1})()")
        report("dictation: an edit while a suggestion waits drops the suggestion", (await js("String(document.querySelectorAll('.conn-dict-card').length)")) == "0", "")
        // Undo gives nothing back once the box changed: it never writes over what was typed after the cleanup was used.
        await setBox("")
        _ = await pressByButton(hold: length + 0.8)
        _ = await until(15) { await js("String(document.querySelectorAll('.conn-dict-card').length)") == "1" }
        _ = await js("(function(){document.querySelector('.conn-dict-card .cd-use').click(); return 1})()")
        _ = await js("(function(){var b=document.getElementById('dock-text'); b.value=b.value+' typed after'; b.dispatchEvent(new Event('input',{bubbles:true})); return 1})()")
        let undoLeft = await js("(function(){var n=document.getElementById('conn-dict-note'); return n && !n.hidden && n.textContent.indexOf('Undo')>=0 ? 'yes':'no'})()")
        let typedValue = await value()
        report("dictation: after typing, Undo is off and the typed words stay", undoLeft == "no" && typedValue.hasSuffix("typed after"), "undo=\(undoLeft)")

        // A cleanup that answers after the next press began is dropped: its card would sit over the new words and its end would take them away.
        // (Code review finding: the answer carried no press number.)
        controller.passesOverride = [StandInPass(id: .apple, title: "Apple Intelligence, on this Mac", answer: { $0.replacingOccurrences(of: "main", with: "./main.sh") }, delay: 4)]
        controller.cleanupHaiku = false
        if let second = clip("Please pause the dictation research worker.", voice: "Samantha", name: "en-pause") {
            await setBox("")
            _ = await pressByButton(hold: length + 0.8)
            let firstWords = await value()
            controller.makeSource = { FileAudioSource(url: second, paced: true) }
            _ = await pressByButton(hold: seconds(second) + 0.8)
            await wait(7)
            let both = (await value()).lowercased()
            let strayCards = await js("String(document.querySelectorAll('.conn-dict-card').length)")
            controller.makeSource = { FileAudioSource(url: english, paced: true) }
            report("dictation: a cleanup that answers after the next press began is dropped (no card over the new words, and the new words stay)",
                   both.hasPrefix(firstWords.lowercased()) && both.contains("worker") && strayCards == "0", "cards=\(strayCards) value=\(both)")
        } else { print("ui-check: SKIP the stale-cleanup step (say could not make the second clip)") }
        controller.cleanupApple = false; controller.cleanupHaiku = false
        controller.passesOverride = nil

        // 10. Dark mode picture, and the page without the engine's note left behind.
        model.appearance = .dark
        await wait(0.8)
        await WatchFocusCheck.shot("dictation-idle-dark.png")
        model.appearance = saved.appearance
        report("dictation: nothing was ever sent by dictation", (await sent()) == "0", "sent=\(await sent())")
    }
}
