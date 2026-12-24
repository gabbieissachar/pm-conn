// `--ui-check` steps for dictation in the native reader's message bar (slice D3, README "Dictation in the reader's message box"):
//   CONN_UI_CHECK_ONLY=native-reader-dictation CONN_TEST_DEFAULTS=<id> ./run.sh --fixture --ui-check
//   CONN_UI_CHECK_SHOT_DIR=<folder>     pictures of the bar: idle, listening, hands-free and a cleanup card, light and dark
// The bar is this check's own (a recording stand-in sender, memory drafts) with the app's real dictation controller plugged in through a `BarDictationSurface`, as the app plugs
// the launch's bar. The audio is a recorded clip (`say` makes it) played by a file source into the real on-device recognizer: the microphone is never opened, so no permission
// prompt can appear. The chord's key events are `NSEvent` objects handed to the controller; nothing is synthesised at the window server. Every way a press ends asserts that the
// audio source's `stop()` ran (the call that closes the real microphone and puts the menu-bar indicator out). The speech steps are skipped, with a line, when the English model is
// not installed here.
// What it cannot see: the real microphone and its permission prompt, a real keyboard focus (a scripted launch has no key window, so the check names the focused surface itself),
// and how it feels at the keyboard. README lists those for the owner.
import SwiftUI
import AppKit
import ConnCore
import ConnReader
import ConnDictation

@MainActor
enum NativeReaderDictationCheck {
    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP dictation in the message bar (made-up conversations only; run with --fixture)"); return }
        let controller = model.dictation
        guard controller.supported else { print("ui-check: SKIP dictation in the message bar (this system has no speech API: macOS 26 or later)"); return }
        let reader = model.nativeReader
        let c = reader.controller
        let saved = (on: model.nativeReaderOn, web: model.showWeb, tab: model.webTab, appearance: model.appearance, bar: reader.bar, source: reader.source, privacy: model.privacy)
        var surface: BarDictationSurface?
        defer {
            surface?.leave()
            controller.makeSource = { throw DictationAudioError.disabled("The microphone is off in a scripted launch.") }
            controller.passesOverride = nil
            controller.cleanupApple = false; controller.cleanupHaiku = false
            controller.forgetLearnedWords()
            controller.focusedBox = { nil }
            controller.acceptsSyntheticEvents = false
            controller.pressLimitSeconds = 120
            reader.bar = saved.bar; reader.source = saved.source
            model.appearance = saved.appearance; model.privacy = saved.privacy
            model.nativeReaderOn = saved.on; model.showWeb = saved.web; model.webTab = saved.tab
        }
        let until = NativeReaderCheck.until
        /// Waits up to `secs` for `cond`, and says whether it holds.
        func waitFor(_ secs: Double, _ cond: () -> Bool) async -> Bool { _ = await until(wait, secs, cond); return cond() }

        // 1. A bar of this check's own, in a conversation, with the controller plugged in.
        model.nativeReaderOn = true
        if model.watchOn { model.watchOn = false }
        model.showWeb = true; model.webTab = .reader
        await wait(1.0)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-dictation-\(UUID().uuidString)")
        try? FakeReaderData.write(FakeReaderData.barConversations(), to: dir.appendingPathComponent("live"))
        defer { try? FileManager.default.removeItem(at: dir) }
        reader.source = FolderReaderSource(folder: dir.appendingPathComponent("live"))
        let sent = FixtureSender()
        let bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: sent, gate: OpenSendGate())
        bar.holdSeconds = 0.3
        // Plugged before the column draws the bar, as the app plugs its bars, so the mic is there from the first drawing.
        surface = BarDictationSurface.plug(into: bar, controller: controller)
        reader.bar = bar
        let a = FakeReaderData.barSessions[0], b = FakeReaderData.barSessions[1]
        reader.show(session: a)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == a }
        c.settle(); await wait(0.5)
        controller.cleanupApple = false; controller.cleanupHaiku = false
        controller.forgetLearnedWords()
        guard let surface, let m = bar.dictation?.model else { report("dictation in the message bar: the bar has dictation and a surface for the controller", false, "no extension"); return }
        surface.appear()
        controller.focusedBox = { surface }
        report("dictation in the message bar: the bar has a mic and an EN chip, and the mic says the chord",
               bar.dictation?.view(in: .afterBox, for: bar) != nil && m.languageLabel == "EN" && m.micTitle.contains(PushToTalk.chordLabel) && m.phase == .idle && !m.boxLocked,
               "chip=\(m.languageLabel) title=\(m.micTitle) phase=\(m.phase)")
        await shot(model, "native-reader-dictation-idle-light.png")
        model.appearance = .dark; await wait(0.6)
        await shot(model, "native-reader-dictation-idle-dark.png")
        model.appearance = saved.appearance; await wait(0.3)

        // 2. A scripted launch never opens the microphone: the default source refuses and the bar says so.
        let before = controller.presses
        m.micDown(); await wait(0.2); m.micUp()
        let refused = await waitFor(5) { m.note != nil }
        report("dictation in the message bar: in a scripted launch the microphone source refuses and the bar says so", controller.presses == before && !controller.pressing && refused && m.phase == .idle && m.note?.text.isEmpty == false,
               "presses=\(controller.presses - before) note=\(m.note?.text ?? "none")")
        m.reset()

        // 3. The chip switches the next press's language and back.
        m.toggleLanguage()
        _ = await until(wait, 3) { controller.language == .vietnamese }
        let viChip = m.languageLabel
        m.toggleLanguage()
        _ = await until(wait, 3) { controller.language == .english }
        report("dictation in the message bar: the EN/VI chip switches the next press's language and back", viChip == "VI" && controller.language == .english && m.languageLabel == "EN", "chip=\(viChip) language=\(controller.language)")

        // The speech steps need the English model and a recorded clip.
        guard let english = DictationCheck.clip("Ask leader demo to rebase onto main and rerun the tests.", voice: "Samantha", name: "en-rebase") else { report("dictation in the message bar: a test clip", false, "say failed"); return }
        let length = DictationCheck.seconds(english)
        guard await AppleDictationEngine().assetState(for: .english) == .installed else { print("ui-check: SKIP the dictation press steps in the message bar (the English speech model is not installed here)"); return }
        let sources = SourceLog()
        controller.makeSource = { let source = CountingSource(url: english); sources.all.append(source); return source }
        controller.acceptsSyntheticEvents = true
        controller.nameSources = { _ in DictationNameSources(selected: "checkout-flow-fix", agents: ["leader-demo"], sessions: ["fake"], projects: ["conn"]) }
        func stopped() -> Bool { sources.all.last.map { $0.stopCount >= 1 && !$0.isRunning } ?? false }
        func idle() async -> Bool { await waitFor(60) { m.phase == .idle && !controller.pressing } }
        func lowered(_ s: String) -> String { s.lowercased() }
        let chordFlags: NSEvent.ModifierFlags = [.command, .shift]
        func chordDown(at t: TimeInterval) -> Bool { DictationController.monitorResult(controller, DictationCheck.key(.keyDown, 49, " ", flags: chordFlags, at: t)!) == nil }
        func chordUp(at t: TimeInterval) -> Bool { DictationController.monitorResult(controller, DictationCheck.key(.keyUp, 49, " ", flags: chordFlags, at: t)!) == nil }

        // 4. A press by the mic, with text already in the box: the words come in at the end, the live ones dimmed, then settle; nothing is sent.
        bar.userEdit("Note:")
        let p0 = controller.presses
        let nSent0 = await sent.calls.count
        m.micDown()
        var listening = false, sawLive = false, locked = false, tookShot = false
        var t = 0.0
        while t < length + 0.8 {
            await wait(0.15); t += 0.15
            if m.phase == .listening { listening = true }
            if m.dictated?.live.isEmpty == false { sawLive = true; locked = locked || m.boxLocked }
            if sawLive, !tookShot, t >= (length + 0.8) * 0.6 { tookShot = true; await shot(model, "native-reader-dictation-listening-light.png") }
        }
        m.micUp()
        let ended = await idle()
        await wait(0.3)
        let heard = lowered(bar.text)
        report("dictation in the message bar: a press by the mic streams live words (dimmed, the box held) and the box ends with the heard words after the text it had; nothing is sent",
               ended && controller.presses == p0 + 1 && listening && sawLive && locked && bar.text.hasPrefix("Note: ") && heard.contains("main") && heard.contains("test") && nSent0 == 0 && stopped(),
               "presses=\(controller.presses - p0) listening=\(listening) live=\(sawLive) locked=\(locked) stopped=\(stopped()) text=\(bar.text)")
        let names = controller.lastNames
        report("dictation in the message bar: the recognizer was given the conversation's agent first", names.first == "checkout-flow-fix", "first=\(names.first ?? "-")")

        // 5. The chord: with the bar focused a press begins and the chord's repeat and key up are taken; with another view focused it is left to the system.
        bar.userEdit("")
        controller.focusedBox = { nil }
        let down = DictationCheck.key(.keyDown, 49, " ", flags: chordFlags)!
        report("dictation in the message bar: the chord with another view focused is left to the system", DictationController.monitorResult(controller, down) === down && controller.presses == p0 + 1, "presses=\(controller.presses - p0)")
        controller.focusedBox = { surface }
        let t0 = ProcessInfo.processInfo.systemUptime
        let consumed = chordDown(at: t0)
        var held = 0.0
        while held < length + 0.8 { await wait(0.15); held += 0.15 }
        let repeatConsumed = DictationController.monitorResult(controller, DictationCheck.key(.keyDown, 49, " ", flags: chordFlags, repeats: true)!) == nil
        let released = chordUp(at: t0 + length + 0.8)
        let over = await idle()
        await wait(0.3)
        report("dictation in the message bar: the chord begins a press, its repeats and key up are taken, and the words land in the box",
               consumed && repeatConsumed && released && over && controller.presses == p0 + 2 && lowered(bar.text).contains("main") && stopped(), "text=\(bar.text) presses=\(controller.presses - p0)")

        // 6. Hands-free: a tap keeps listening after the release (the picture), the next tap stops it, the words stay.
        bar.userEdit("")
        m.micDown(); await wait(0.08); m.micUp()
        let handsOn = await waitFor(30) { m.hands && m.phase == .listening }
        await wait(1.2)
        await shot(model, "native-reader-dictation-handsfree-light.png")
        model.appearance = .dark; await wait(0.6)
        await shot(model, "native-reader-dictation-handsfree-dark.png")
        model.appearance = saved.appearance; await wait(0.3)
        let stillListening = m.phase == .listening && controller.handsFree
        m.micDown(); await wait(0.08); m.micUp()
        let handsOver = await idle()
        report("dictation in the message bar: a tap keeps listening hands-free and the next tap stops it with the words kept", handsOn && stillListening && handsOver && !m.hands && !controller.handsFree && !bar.text.isEmpty && stopped(),
               "on=\(handsOn) still=\(stillListening) over=\(handsOver) text=\(bar.text)")

        // 6b. A press locks every bar on the conversation: the second bar (a Watch column's, on the same hold) takes nothing and sends nothing, and typing in this one is refused.
        bar.userEdit("")
        let other = MessageBarModel(drafts: bar.drafts, sender: sent, gate: OpenSendGate(), hold: bar.hold)
        BarDictationSurface.plug(into: other, controller: controller)
        other.setConversation(bar.entry)
        m.micDown(); await wait(0.08); m.micUp()
        _ = await until(wait, 30) { m.hands && m.phase == .listening }
        await wait(1.0)
        let view = bar.textView as? NSTextView
        let typingRefused = view?.shouldChangeText(in: NSRange(location: 0, length: 0), replacementString: "x") == false
        let othersLocked = other.dictatingElsewhere && !other.canSend && other.disabledReason == "Dictation is busy with another message box."
        let n2 = await sent.calls.count
        other.press()
        let pointed = other.point(DraftTarget(title: "Reply to Cart agent", pointer: "Re your reply: "))
        other.dictation?.model.micDown(); await wait(0.1); other.dictation?.model.micUp()
        let busyNote = other.dictation?.model.note?.text
        m.micDown(); await wait(0.08); m.micUp()
        _ = await idle()
        await wait(0.3)
        let n3 = await sent.calls.count
        report("dictation in the message bar: while a press is on, typing is refused and every other bar on the conversation is locked",
               typingRefused && othersLocked && !pointed && n3 == n2 && !other.isHeld && busyNote == "Dictation is busy with another message box." && other.text == bar.text,
               "typing=\(typingRefused) locked=\(othersLocked) pointed=\(pointed) sent=\(n3 - n2) note=\(busyNote ?? "none") same=\(other.text == bar.text)")
        report("dictation in the message bar: after the press the other bar is free again", !other.dictating && !bar.dictating && view?.shouldChangeText(in: NSRange(location: 0, length: 0), replacementString: "x") == true, "dictating=\(other.dictating)")

        // 7. Hands-free and Enter: it stops the dictation, keeps the words and sends nothing.
        bar.userEdit("")
        let n0 = await sent.calls.count
        m.micDown(); await wait(0.08); m.micUp()
        _ = await until(wait, 30) { m.hands && m.phase == .listening }
        await wait(1.0)
        _ = bar.handle(.enter)
        let enterOver = await idle()
        await wait(0.5)
        let n1 = await sent.calls.count
        report("dictation in the message bar: Enter while hands-free stops the dictation, keeps its words and sends nothing", enterOver && n1 == n0 && !bar.isHeld && !bar.text.isEmpty && stopped(), "sent=\(n1 - n0) held=\(bar.isHeld) text=\(bar.text)")

        // 8. Escape during a press throws the words away and gives the box back.
        bar.userEdit("keep this")
        m.micDown()
        _ = await until(wait, 20) { m.phase == .listening }
        await wait(1.6)
        let escTaken = bar.handle(.escape)
        let escOver = await idle()
        let escStopped = await waitFor(5) { stopped() }
        report("dictation in the message bar: Escape during a press gives the box back as it was", escTaken && escOver && bar.text == "keep this" && escStopped, "taken=\(escTaken) over=\(escOver) stopped=\(escStopped) text=\(bar.text)")

        // 9. A switch to another conversation ends a press at once.
        bar.userEdit("")
        m.micDown()
        _ = await until(wait, 20) { m.phase == .listening }
        await wait(0.8)
        reader.show(session: b)
        _ = await until(wait, 15) { reader.phase == .ready && reader.session == b && bar.conversation == b }
        let letGo = await idle()
        report("dictation in the message bar: moving to another conversation during a press lets go of the microphone", letGo && !m.boxLocked && stopped(), "phase=\(m.phase) pressing=\(controller.pressing)")
        reader.show(session: a)
        _ = await until(wait, 15) { reader.phase == .ready && reader.session == a && bar.conversation == a }
        c.settle(); await wait(0.3)

        // 10. A hand edit of the dictated words, then Send, teaches the table; Send itself goes ahead.
        bar.userEdit("")
        m.micDown(); await wait(0.4)
        var heldMore = 0.0
        while heldMore < length + 0.6 { await wait(0.15); heldMore += 0.15 }
        m.micUp()
        _ = await idle()
        let landed = bar.text
        let edited = landed.replacingOccurrences(of: "leader, he seem", with: "leader-demo").replacingOccurrences(of: "main", with: "main.")
        bar.userEdit(edited)
        let nBefore = await sent.calls.count
        bar.press()
        _ = await until(wait, 10) { bar.flight }
        _ = await until(wait, 10) { !bar.flight && !bar.isHeld }
        let nAfter = await sent.calls.count
        report("dictation in the message bar: an edit of dictated words by hand, then Send, teaches an exact replacement and the message goes once",
               edited != landed && controller.replacements.count >= 1 && nAfter == nBefore + 1, "table=\(controller.replacements.entries) sent=\(nAfter - nBefore) landed=\(landed)")
        bar.dismissResult()

        // 11. Cleanup: each pass shows a diff against the dictated words; Use applies it; one Undo restores them; a failing pass says why; a hand edit drops a waiting card.
        controller.forgetLearnedWords()
        controller.passesOverride = [
            StandInPass(id: .apple, title: "Apple Intelligence, on this Mac", answer: { $0.replacingOccurrences(of: "main", with: "./main.sh") }),
            StandInPass(id: .haiku, title: "Claude Haiku", answer: { _ in throw CleanupFailure.failed("Claude Haiku could not be reached.") }),
        ]
        controller.cleanupApple = true; controller.cleanupHaiku = true
        func pressOnce() async {
            m.micDown(); await wait(0.3)
            var h = 0.0
            while h < length + 0.8 { await wait(0.15); h += 0.15 }
            m.micUp(); _ = await idle()
        }
        bar.userEdit("")
        await pressOnce()
        let dictated = bar.text
        let cardUp = await waitFor(15) { m.cards.count == 1 }
        let hasDiff = m.cards.first.map { $0.diff.contains { $0.op == .add } && $0.diff.contains { $0.op == .remove } } ?? false
        let failNote = await waitFor(10) { m.note?.text.contains("Claude Haiku") == true }
        report("dictation in the message bar: with both cleanups on, the working pass shows its diff and the failing pass says why, and the box still holds the dictated words",
               cardUp && hasDiff && failNote && bar.text == dictated, "cards=\(m.cards.count) diff=\(hasDiff) note=\(m.note?.text ?? "none")")
        await shot(model, "native-reader-dictation-card-light.png")
        model.appearance = .dark; await wait(0.6)
        await shot(model, "native-reader-dictation-card-dark.png")
        model.appearance = saved.appearance; await wait(0.3)
        if let pass = m.cards.first?.pass { m.useProposal(pass: pass) }
        let used = bar.text
        let undoShown = m.note?.hasUndo == true
        m.undo()
        report("dictation in the message bar: Use it applies the cleanup, and one Undo brings the dictated words back", used.contains("./main.sh") && undoShown && bar.text == dictated, "used=\(used) undone=\(bar.text)")
        bar.userEdit("")
        await pressOnce()
        _ = await until(wait, 15) { m.cards.count == 1 }
        let mine = bar.text, offered = m.cards.count
        m.keepMine()
        report("dictation in the message bar: Keep mine drops the suggestion and leaves the box as dictated", offered == 1 && m.cards.isEmpty && !mine.isEmpty && bar.text == mine, "offered=\(offered) cards=\(m.cards.count) text=\(bar.text)")
        bar.userEdit("")
        await pressOnce()
        _ = await until(wait, 15) { m.cards.count == 1 }
        bar.userEdit(bar.text + " extra")
        report("dictation in the message bar: a hand edit while a suggestion waits drops the suggestion", m.cards.isEmpty, "cards=\(m.cards.count)")
        controller.passesOverride = nil
        controller.cleanupApple = false; controller.cleanupHaiku = false
        bar.userEdit("")
        m.reset()
        await steps12to15(model: model, report: report, wait: wait, bar: bar, m: m, surface: surface, sources: sources)
        // A cancelled press stops its source a moment after it ends, so the last one is given that moment.
        func stillOpen() -> [Int] { sources.all.enumerated().filter { $0.element.startCount > 0 && ($0.element.isRunning || $0.element.stopCount == 0) }.map(\.offset) }
        _ = await until(wait, 5) { stillOpen().isEmpty }
        let opened = sources.all.filter { $0.startCount > 0 }.count
        report("dictation in the message bar: every press in this check ended with the audio source stopped", opened >= 6 && stillOpen().isEmpty, "opened=\(opened) of \(sources.all.count) stillOpen=\(stillOpen())")
    }

    /// Faults the review of this slice and its pictures found, each the way a person meets it.
    private static func steps12to15(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait, bar: MessageBarModel, m: BarDictationModel, surface: BarDictationSurface, sources: SourceLog) async {
        let controller = model.dictation
        let appearance = model.appearance
        func waitFor(_ secs: Double, _ cond: () -> Bool) async -> Bool { _ = await NativeReaderCheck.until(wait, secs, cond); return cond() }
        /// Ends a press a failing step left on, so the next step starts clean.
        func letGo() async { if controller.pressing { controller.cancelPress() }; m.reset(); _ = await waitFor(10) { !controller.pressing && m.phase == .idle } }
        let textView = bar.textView as? NSTextView

        // 12. A press the box cannot take (a message is in its Undo window, and the mic is still there) opens no microphone, and the bar says why.
        bar.userEdit("hold me")
        bar.holdSeconds = 30
        bar.press()
        _ = await waitFor(5) { bar.isHeld }
        let made = sources.all.count
        m.micDown(); await wait(0.08); m.micUp()
        await wait(1.5)
        let openedHeld = sources.all.dropFirst(made).filter { $0.startCount > 0 }.count
        report("dictation in the message bar: a press while a message waits in its Undo window opens no microphone, and the bar says why",
               bar.isHeld && openedHeld == 0 && !controller.pressing && !controller.handsFree && m.phase == .idle && m.note?.text == "The message box is busy right now.",
               "held=\(bar.isHeld) opened=\(openedHeld) pressing=\(controller.pressing) handsFree=\(controller.handsFree) note=\(m.note?.text ?? "none")")
        await letGo()
        bar.undo()
        _ = await waitFor(5) { !bar.isHeld }
        bar.holdSeconds = 0.3

        // 13. In the dark the words still being recognised stay readable: light on the dark box, dimmer than the settled ones.
        bar.userEdit("")
        model.appearance = .dark; await wait(0.6)
        m.micDown()
        _ = await waitFor(20) { m.dictated?.live.isEmpty == false }
        var liveLight: CGFloat = -1, normalLight: CGFloat = -1
        if let textView, let range = m.dictated?.live, !range.isEmpty, let color = textView.textStorage?.attribute(.foregroundColor, at: range.lowerBound, effectiveRange: nil) as? NSColor {
            textView.effectiveAppearance.performAsCurrentDrawingAppearance {
                /// How light a colour looks on the dark box: its own lightness mixed with the box's by its alpha.
                func looks(_ color: NSColor) -> CGFloat {
                    guard let c = color.usingColorSpace(.sRGB) else { return -1 }
                    return (c.redComponent + c.greenComponent + c.blueComponent) / 3 * c.alphaComponent + 0.1 * (1 - c.alphaComponent)
                }
                liveLight = looks(color); normalLight = looks(.textColor)
            }
        }
        await shot(model, "native-reader-dictation-listening-dark.png")
        m.escape()
        m.micUp()
        await letGo()
        model.appearance = appearance; await wait(0.3)
        report("dictation in the message bar: in the dark the dimmed live words are light on the dark box", liveLight > 0.5 && liveLight < normalLight - 0.2,
               "live=\(String(format: "%.2f", Double(liveLight))) normal=\(String(format: "%.2f", Double(normalLight)))")

        // What is typed after an Escape that threw dimmed words away is not dimmed.
        var typed: NSColor?
        if let textView {
            textView.window?.makeFirstResponder(textView)
            textView.insertText("a", replacementRange: textView.selectedRange())
            if let storage = textView.textStorage, storage.length > 0 { typed = storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor }
        }
        report("dictation in the message bar: what is typed after Escape is not dimmed", typed == NSColor.textColor, "colour=\(typed.map { "\($0)" } ?? "none") text=\(bar.text)")
        bar.userEdit("")

        // 14. A tap on the mic with the keyboard elsewhere: the press takes the keyboard into the box, so Escape throws the words away.
        bar.userEdit("keep this")
        let window = textView?.window
        window?.makeFirstResponder(nil)
        controller.focusedBox = { window?.firstResponder === textView ? surface : nil }
        m.micDown(); await wait(0.08); m.micUp()
        _ = await waitFor(20) { m.hands && m.phase == .listening }
        await wait(0.8)
        let inBox = textView != nil && window?.firstResponder === textView
        let escapeKey = DictationCheck.key(.keyDown, 53, "\u{1b}", flags: [])!
        if DictationController.monitorResult(controller, escapeKey) != nil { (window?.firstResponder as? NSView)?.keyDown(with: escapeKey) }
        let escaped = await waitFor(5) { !controller.pressing && m.phase == .idle }
        report("dictation in the message bar: after a tap on the mic with the keyboard elsewhere, Escape still throws the words away", inBox && escaped && bar.text == "keep this",
               "inBox=\(inBox) over=\(escaped) text=\(bar.text)")
        await letGo()

        // 15. The keyboard in the conversation (a person reads or selects while they dictate): the chord starts a press there and Escape throws a hands-free one away, as on the web
        // page, where the box and the conversation are one page. With the keyboard anywhere else (a terminal, say) Escape is left alone.
        bar.userEdit("keep this")
        let conversation = model.nativeReader.controller.hostedTextView
        controller.focusedBox = { surface.keyboardIsHere ? surface : nil }
        func key(_ type: NSEvent.EventType, _ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = [], at time: TimeInterval) -> Bool {
            DictationController.monitorResult(controller, DictationCheck.key(type, code, chars, flags: flags, at: time)!) == nil
        }
        window?.makeFirstResponder(conversation)
        let inConversation = conversation != nil && window?.firstResponder === conversation && surface.keyboardIsHere
        let start = ProcessInfo.processInfo.systemUptime
        let chordTaken = key(.keyDown, 49, " ", [.command, .shift], at: start) && key(.keyUp, 49, " ", [.command, .shift], at: start + 0.05)
        _ = await waitFor(20) { m.hands && m.phase == .listening }
        await wait(0.8)
        window?.makeFirstResponder(nil)
        let takenElsewhere = key(.keyDown, 53, "\u{1b}", at: start + 1)
        let stillOn = controller.pressing
        window?.makeFirstResponder(conversation)
        let takenHere = key(.keyDown, 53, "\u{1b}", at: start + 2)
        let thrownAway = await waitFor(5) { !controller.pressing && m.phase == .idle }
        report("dictation in the message bar: with the keyboard in the conversation the chord starts a press and Escape throws it away, and from anywhere else Escape is left alone",
               inConversation && chordTaken && !takenElsewhere && stillOn && takenHere && thrownAway && bar.text == "keep this",
               "inConversation=\(inConversation) chord=\(chordTaken) elsewhere=\(takenElsewhere) stillOn=\(stillOn) here=\(takenHere) over=\(thrownAway) text=\(bar.text)")
        await letGo()

        // 16. Privacy covers the whole column, the bar included: a press lets go of the microphone, and the keys do not reach the covered bar.
        bar.userEdit("")
        m.micDown(); await wait(0.08); m.micUp()
        _ = await waitFor(20) { m.hands && m.phase == .listening }
        model.privacy = true
        let letGoUnderCover = await waitFor(5) { !controller.pressing && m.phase == .idle && sources.all.last.map { $0.stopCount >= 1 && !$0.isRunning } == true }
        // The cover reaches the bar with the view's next update, which a busy Mac can hold back past the end of the press.
        let coverArrived = await waitFor(5) { bar.dictation?.covered == true }
        window?.makeFirstResponder(textView)
        let reachable = surface.keyboardIsHere
        model.privacy = false
        await wait(0.3)
        window?.makeFirstResponder(textView)
        let backAgain = surface.keyboardIsHere
        report("dictation in the message bar: Privacy over the bar lets go of the microphone, and the keys do not reach the covered bar", letGoUnderCover && coverArrived && !reachable && backAgain,
               "letGo=\(letGoUnderCover) covered=\(coverArrived) reachableUnderCover=\(reachable) backAfter=\(backAgain)")
        await letGo()
        controller.focusedBox = { surface }

        // 17. A box that is already full: the newest words are in sight while they come in and when they have landed, as in the page's box.
        bar.userEdit((1...12).map { "Line \($0) of a long message." }.joined(separator: "\n"))
        await wait(0.3)
        if let textView { textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0)); textView.scroll(.zero) }
        /// The end of the text is in the part of the box that shows (the box's own space under the last line may be cut).
        func endInSight() -> Bool {
            guard let textView, let scroll = textView.enclosingScrollView else { return false }
            return textView.frame.height > scroll.contentSize.height + 1 && scroll.documentVisibleRect.maxY >= textView.frame.height - textView.textContainerInset.height - 1
        }
        let hiddenBefore = !endInSight()
        m.micDown(); await wait(0.08); m.micUp()
        _ = await waitFor(20) { m.dictated?.live.isEmpty == false }
        await wait(1.5)
        let liveInSight = m.phase == .listening && endInSight()
        await shot(model, "native-reader-dictation-long-listening.png")
        m.micDown(); await wait(0.08); m.micUp()
        let longOver = await waitFor(60) { m.phase == .idle && !controller.pressing }
        await wait(0.3)
        report("dictation in the message bar: in a full box the newest words are in sight while they come in and when they have landed",
               hiddenBefore && liveInSight && longOver && endInSight() && !bar.text.hasSuffix("long message."),
               "hiddenBefore=\(hiddenBefore) live=\(liveInSight) over=\(longOver) landed=\(endInSight()) text=\(bar.text.suffix(60))")
        await shot(model, "native-reader-dictation-long-landed.png")
        await letGo()
        bar.userEdit("")
    }
}
