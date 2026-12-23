// The Herdr client lens in the app model (ROADMAP N5): when the client exists (only while the lens shows), who holds the keyboard, the fleet's size, and a sidebar click that
// arrives while the lens is hidden. The rules themselves are plain values in ConnCore (`ClientLens.swift`) with their own unit tests; this file only feeds them and carries out
// their answers.
import SwiftUI
import Combine
import ConnCore
import ConnTerminal

/// What the lens keeps between events. It lives in its own object so the pane redraws when it changes (a stored property cannot be added in an extension of `AppModel`).
@MainActor
final class HerdrLensState: ObservableObject {
    /// Mirrors the client's keyboard lock for the header chip and the Layout menu.
    @Published var keyboardTaken = false
    /// The latest fit of the pane area: a grid, or why there is none (under the 65-column guard).
    @Published var fit: ClientFleetFit.Fit?

    /// True for a person's own launch: the lens attaches and detaches the client by `ClientLensAttach`. A scripted launch leaves the client to the check that attaches it.
    var managed = false
    /// The launch is a check, a capture or a test: the rule never attaches for it. A check that tries the attach path sets this to false.
    var scripted = false
    /// The owner pressed Stop; only Attach clears it.
    var stoppedByPerson = false
    /// The client ended on its own while showing (a failed start, a version change): no retry until the lens is hidden and shown again, or Attach.
    var endedByItself = false
    /// When the lens stopped showing; nil while it shows.
    var hiddenSince: Date?
    var timer: Timer?

    /// A sidebar click that arrived while the lens was hidden and has no client to move yet: it is carried out once the client has drawn.
    struct PendingMove {
        var target: HerdrClientNavigation.Target
        var label: String
        var workspace: String
        var pane: AgentRef?
    }
    var pendingMove: PendingMove?
    /// How many times the keyboard was toggled (Cmd+L, the chip): a check hook.
    var toggles = 0
    var pendingTask: Task<Void, Never>?
}

extension AppModel {
    /// The Herdr client view is on, Watch is off, and Conn's window can be seen (not covered, not hidden, not minimised): the rule `ClientLensAttach` calls "showing".
    var lensShowing: Bool { mode == .herdr && !watchOn && windowVisible }

    func wireHerdrLens() {
        lens.scripted = config.isScriptedLaunch
        lens.managed = !config.isScriptedLaunch
        lens.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.objectWillChange.send() } }.store(in: &cancellables)
        fallback.onLockChange = { [weak self] in self?.lens.keyboardTaken = self?.fallback.lock.taken ?? false }
        fallback.onEnded = { [weak self] byItself in self?.herdrClientEnded(byItself: byItself) }
        // The fit arrives during a layout pass: publish it on the next turn, not inside the pass.
        fallback.host.onFit = { [weak self] fit in DispatchQueue.main.async { self?.lens.fit = fit } }
    }

    /// Ask the attach rule again: after the view, Watch, the window or the client changed.
    func lensChanged() {
        guard lens.managed else { return }
        let now = Date()
        if lensShowing {
            lens.hiddenSince = nil
        } else {
            if lens.hiddenSince == nil { lens.hiddenSince = now }
            lens.endedByItself = false       // hiding and showing again is a fresh start
        }
        let hiddenFor = lens.hiddenSince.map { now.timeIntervalSince($0) }
        let action = ClientLensAttach.action(showing: lensShowing, running: fallback.running, stoppedByPerson: lens.stoppedByPerson || lens.endedByItself,
                                             scripted: lens.scripted, hiddenFor: hiddenFor)
        lens.timer?.invalidate(); lens.timer = nil
        switch action {
        case .attach:
            attachHerdrClient()
        case .detach:
            detachHerdrClient()
        case .none:
            if let wait = ClientLensAttach.detachesIn(showing: lensShowing, running: fallback.running, hiddenFor: hiddenFor) {
                lens.timer = Timer.scheduledTimer(withTimeInterval: wait + 0.05, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.lensChanged() } }
            }
        }
    }

    /// The hidden lens has waited out its grace: the client ends, so Firstmate no longer counts it as a viewer. This is not the owner's Stop.
    func detachHerdrClient() {
        lens.pendingMove = nil
        fallback.stop()
    }

    /// The owner pressed Stop: the client ends and the lens does not attach it again until Attach.
    func stopHerdrClient() {
        lens.stoppedByPerson = true
        lens.pendingMove = nil
        fallback.stop()
    }

    func herdrClientEnded(byItself: Bool) {
        objectWillChange.send()            // the menus (Take the Keyboard, Fit Fleet) are enabled by a running client
        lens.keyboardTaken = false
        if byItself && lensShowing { lens.endedByItself = true }
        lensChanged()
    }

    // MARK: the keyboard

    /// Cmd+L and the header chip: take the keyboard (keys and mouse go to the focused agent) or give it back.
    func toggleHerdrKeyboard() {
        lens.toggles += 1
        // While an input method is composing, the keys belong to it (KeyRule): Cmd+L does nothing then.
        if fallback.running, fallback.view.hasMarkedText() { return }
        // These menu items are always enabled (SwiftUI does not refresh a menu's enabled state while the app is in the background); outside the lens they say why they did nothing.
        guard herdrClientDriving else { toast("The Herdr client view is not showing, so there is no keyboard to take."); return }
        if fallback.lock.taken { fallback.giveKeyboardBack() } else { fallback.takeKeyboard() }
    }

    // MARK: the fleet's size

    /// Fit Fleet to Window: apply the pane area's grid now.
    func fitHerdrFleetToWindow() {
        guard herdrClientDriving else { toast("The Herdr client view is not showing, so there is no fleet to fit."); return }
        if fallback.host.fitNow() == nil { toast(ClientFleetFit.notice(for: lens.fit ?? .tooNarrow(columns: 0, missingPoints: 0)) ?? "The window has no room for Herdr's screen.") }
    }

    // MARK: a click while the lens is hidden

    /// The sidebar was clicked while the lens was hidden and the client was detached: showing the lens attaches it, and this move is carried out once the client has drawn, so the
    /// sidebar highlight and the screen agree. Nothing is queued when no attach will follow (the owner stopped it, a scripted launch, or the client already runs).
    func queueHerdrMove(to target: HerdrClientNavigation.Target, label: String, workspace: String, pane: AgentRef?) {
        guard lens.managed, !lens.scripted, !lens.stoppedByPerson, !lens.endedByItself, !fallback.running else { return }
        lens.pendingMove = HerdrLensState.PendingMove(target: target, label: label, workspace: workspace, pane: pane)
        lens.pendingTask?.cancel()
        lens.pendingTask = Task { [weak self] in
            for _ in 0..<100 {      // up to 10 seconds for the client to start
                guard let self = self, !Task.isCancelled, let move = self.lens.pendingMove else { return }
                if self.fallback.running, self.herdrKeymap != nil, self.herdrClientHasDrawn {
                    try? await Task.sleep(nanoseconds: 300_000_000)     // let the client finish its first frame
                    // A newer click may have moved the client meanwhile (it clears the pending move): then this one is over.
                    guard self.fallback.running, !Task.isCancelled, self.lens.pendingMove != nil else { return }
                    self.moveHerdrClient(to: move.target, label: move.label, workspace: move.workspace, pane: move.pane)
                    return
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            self?.lens.pendingMove = nil
        }
    }

    /// The client has put something on its screen.
    var herdrClientHasDrawn: Bool {
        let v = fallback.view
        return v.visibleRowsText(0..<v.terminalDimensions.rows).contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}
