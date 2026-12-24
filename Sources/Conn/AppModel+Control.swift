// Controls sent to one agent (README "Stopping an agent"): the app's half of the key path. ConnCore holds the rules (the allow list, the interrupt table, the gate,
// the receipt); this file turns a click into a receipt, hands the keys to the client off the main thread, and keeps the receipt honest as Herdr's state moves.
import SwiftUI
import ConnCore

extension AppModel {
    /// The receipt a row or a header shows for this agent: a control waiting, one that ended unresolved (until dismissed), or a finished one for a few seconds.
    func controlReceipt(for ref: AgentRef, now: Date = Date()) -> ControlRecord? { controls.latest(for: ref, now: now) }

    /// Stop one agent with its harness's own key (`InterruptTable`). What a stop button or menu item runs once the person has confirmed (`confirmStop`), and what a check runs.
    func requestInterrupt(_ agent: Agent) { perform(.interrupt, agent: agent) }

    /// The sidebar's stop button, its context menu and the Agent view's header come here: the person is asked first (`StopConfirmation`: stopping can discard work in progress),
    /// and the stop goes only on the confirmation. An agent that has no verified key is not asked about: the gate refuses at once and the receipt says why.
    func askToStop(_ agent: Agent) {
        guard canStop(agent) else { return }
        guard InterruptTable.plan(forHarness: agent.harness) != nil else { requestInterrupt(agent); return }
        pendingStop = agent
        showStopConfirm = true
    }

    /// A question about a stop that is no longer true is taken away: the agent left, stopped working, or is another harness now (a Stop confirmed then would press the keys of a
    /// plan the person was not shown). Called as Herdr's state changes.
    func dropStaleStopQuestions() {
        func stale(_ agent: Agent?, harness: String?) -> Bool {
            guard let a = agent, a.state == .working, a.harness == harness else { return true }
            return false
        }
        if let asked = pendingStop, stale(snapshot.agent(asked.id), harness: asked.harness) { cancelStop() }
        if let id = menuStopConfirming, stale(snapshot.agent(id), harness: menuStopHarness) { cancelMenuStop() }
    }

    /// What the dialog's Stop button runs.
    func confirmStop() {
        guard let a = pendingStop else { return }
        pendingStop = nil
        showStopConfirm = false
        requestInterrupt(a)
    }

    func cancelStop() { pendingStop = nil; showStopConfirm = false }

    /// The working agents the menu-bar menu offers a Stop for, in the sidebar's order, only while sending is on: an agent the gate could stop now, or one whose control is waiting
    /// (so its receipt stays in the menu until it ends). The menu shows the first few (`MenuBarViews`).
    var menuStoppable: [Agent] {
        guard writesEnabled else { return [] }
        return agentOrder.filter { $0.state == .working && (canStop($0) || controls.pending(for: $0.id) != nil) }
    }

    /// The menu's Stop asks inside the menu (a dialog on the main window does not suit a menu-bar popover): the first click only marks the row, the second runs the stop.
    func askToStopFromMenu(_ agent: Agent) {
        guard canStop(agent) else { return }
        guard InterruptTable.plan(forHarness: agent.harness) != nil else { requestInterrupt(agent); return }
        menuStopHarness = agent.harness
        menuStopConfirming = agent.id
    }

    func confirmMenuStop() {
        guard let id = menuStopConfirming else { return }
        let asked = menuStopHarness
        cancelMenuStop()
        // The live agent, and only if it is still the harness the person was shown.
        if let a = snapshot.agent(id), a.harness == asked { requestInterrupt(a) }
    }

    func cancelMenuStop() { menuStopConfirming = nil; menuStopHarness = nil }

    /// The words the dialog (and the menu bar's inline confirmation) show for this agent.
    func stopConfirmation(for agent: Agent) -> StopConfirmation { StopConfirmation.make(agentName: agent.name, harness: agent.harness, privacy: privacy) }

    /// One key of the answer strip for an agent that needs the captain (README "Answering a blocked agent"). The strip's buttons come here.
    func requestKey(_ key: ControlKey, for agent: Agent) { perform(.key(key), agent: agent) }

    func dismissControl(_ id: String) {
        var l = controls
        l.dismiss(id)
        controls = l
    }

    /// Whether the stop control is offered for this agent: sending is on for its machine and Herdr reports the agent working. (The gate still decides on the click;
    /// this only keeps a button off rows it could never act on.)
    func canStop(_ agent: Agent) -> Bool { writesEnabled(for: agent.id) && controlState(agent).state == .working && controls.pending(for: agent.id) == nil }

    /// Whether the answer strip is offered for this agent: it needs the captain (Herdr says blocked, or Conn read a permission prompt off its screen) and sending is on.
    /// With sending off the strip still shows, locked, with the way to turn it on.
    /// An agent shown as needing you only because its command waits on a macOS privacy dialog (`PrivacyPromptWatch`) has no text prompt: no key typed into its pane answers a dialog macOS draws, and a key
    /// that reached the running command would be typed into it. Such a row has no answer strip. (An agent Herdr itself calls blocked, or whose permission prompt Conn read off its screen, keeps its strip.)
    private func waitsOnMacOSOnly(_ agent: Agent) -> Bool {
        isWaitingOnMacOS(agent) && !isPermissionPrompt(agent) && machine(agent.machine)?.store.snapshot.agent(agent.pane)?.state != .blocked
    }
    /// The agent as the controls judge it: Herdr's own word for a row that is marked only because a log line said its command waits on a macOS prompt (a mark from a heuristic must not take away the
    /// stop control, or give an answer key to an agent that has no text prompt), the sidebar's overlaid state for every other row (a permission prompt Conn read off the pane's own screen is an answer to give).
    func controlState(_ agent: Agent) -> Agent { waitsOnMacOSOnly(agent) ? (machine(agent.machine)?.store.snapshot.agent(agent.pane) ?? agent) : agent }
    func showsAnswerStrip(_ agent: Agent) -> Bool { controlState(agent).state == .blocked }
    func canAnswer(_ agent: Agent) -> Bool { writesEnabled(for: agent.id) && controlState(agent).state == .blocked && !privacy }

    /// The pane of `machine` whose answer strip is on screen and unlocked, the one its watch reads for the option Enter would pick.
    func enterChoicePane(on machine: MachineID) -> String? {
        guard let a = fleet.agent(selectedRef), a.machine == machine, canAnswer(a) else { return nil }
        return a.pane
    }

    /// What the strip says Enter would pick for this agent. Nil where the keys are not offered (sending off, Privacy mode) or the screen shows no cursor in a list.
    func enterChoice(for agent: Agent) -> PermissionPromptWatch.Choice? {
        guard canAnswer(agent), let c = machine(agent.machine)?.promptWatch.choice, c.pane == agent.pane else { return nil }
        return c
    }

    /// Only the followed pane is read: a late read for an agent the person has left would take the line off the one they are on.
    func readEnterChoice(_ agent: Agent, dropping: Bool = false) {
        guard enterChoicePane(on: agent.machine) == agent.pane else { return }
        machine(agent.machine)?.promptWatch.readChoice(of: agent.pane, dropping: dropping)
    }

    /// Conn is in front again: the choice the watch dropped while nobody looked is read now, not at the next beat.
    func readFollowedEnterChoice() {
        if let a = fleet.agent(selectedRef) { readEnterChoice(a) }
    }

    /// One control, receipt first: the gate decides, a refusal is kept as a receipt, an approved one gets its receipt before the request, and the request goes out off
    /// the main thread. Everything is the agent's own machine's: its policy, its session and its client.
    func perform(_ operation: ControlOperation, agent: Agent) {
        let now = Date()
        let live = fleet.agent(agent.id).map { controlState($0) }
        var l = controls
        guard let m = machine(agent.machine) else {
            l.refuse(operation, agent: agent, session: "", reason: "That agent's machine is not in Conn.", now: now)
            controls = l
            return
        }
        let session = m.endpoint.session
        let c = m.client
        switch ControlGate.check(operation, agent: live, session: session, policy: c.writePolicy, pending: l.pending(for: agent.id), name: sendingName(m.id)) {
        case .failure(let refusal):
            l.refuse(operation, agent: live ?? agent, session: session, reason: refusal.message, now: now)
            controls = l
        case .success(let approved):
            guard let live = live else { return }
            let record = l.begin(operation, agent: live, session: session, presses: approved.presses, now: now)
            controls = l
            startControlClock()
            // The screen reads of an armed plan use a client of their own with a short timeout, so a Herdr that is slow to answer cannot stretch the plan past the control's 20 s.
            let reader = HerdrClient(endpoint: m.endpoint)
            reader.timeout = 2
            let pane = live.pane
            // A key may move the cursor: the line under the strip says nothing until the screen has been read again.
            let watch: PermissionPromptWatch?
            if case .key = operation { watch = m.promptWatch; m.promptWatch.holdChoice(of: pane) } else { watch = nil }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                // A harness whose later presses wait for its screen (Devin) is read between presses: a read is not a write, so it needs no allow list.
                let delivery = ControlRunner.deliver(approved.presses, gap: approved.gap, arm: approved.arm,
                                                     screen: approved.arm == nil ? nil : { try reader.readPane(pane, source: .visible, ansi: false) },
                                                     send: { try c.sendKey(pane: pane, key: $0) })
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.finishControl(record.id, delivery)
                        if let watch = watch { self?.releaseEnterChoice(watch, agent: agent.id) }
                    }
                }
            }
        }
    }

    private func finishControl(_ id: String, _ delivery: ControlLedger.Delivery) {
        var l = controls
        let record = l.record(id)
        l.finishDelivery(id, delivery, now: Date())
        if l != controls { controls = l }
        // A permission prompt Conn read off the screen goes when the screen changes, which the watch only looks at every few seconds: look again just after an answer.
        if delivery == .delivered, let r = record, case .key = r.operation, let m = machine(r.agent.machine), !m.promptWatch.panes.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak m] in
                MainActor.assumeIsolated { guard let m = m else { return }; m.promptWatch.refresh(m.store.snapshot) }
            }
        }
    }

    /// Give the agent time to draw what was sent to it, then read its screen again.
    func releaseEnterChoice(_ watch: PermissionPromptWatch, agent: AgentRef) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            MainActor.assumeIsolated {
                guard watch.releaseChoice(of: agent.pane), let self = self, let a = self.fleet.agent(agent) else { return }
                self.readEnterChoice(a)
            }
        }
    }

    /// Whether every machine a restored receipt can be about is being read. A session ticked in the chooser is left out: receipts are kept for the session shown only, and a ticked
    /// session that stays stopped would hold their check back for good.
    private var controlMachinesLive: Bool { machines.allSatisfy { $0.kind == .local || $0.isLive } }

    /// Every machine's agents as their rows show them, a machine that is down included (its last snapshot), so a receipt of a dropped machine says "not reachable" and not "gone".
    private var controlAgents: [Agent] { fleet.members.flatMap { $0.snapshot.agents } }

    /// Herdr's state, as the sidebar shows it, reaches the ledger: that is how a pending control resolves.
    func controlObserve() {
        var l = controls
        // Every machine's agents: a control can be sent to any machine. The restore check of an earlier run's receipts waits for `controlMachinesLive`.
        l.observe(controlAgents, now: Date(), isLive: controlMachinesLive)
        if l != controls { controls = l }
        if controls.hasPending { startControlClock() }
        dropStaleStopQuestions()
    }

    /// A tick once a second while a control waits: it moves the deadline along and re-reads Herdr's state, then stops by itself when nothing is pending.
    func startControlClock() {
        guard controlTimer == nil else { return }
        controlTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self = self else { t.invalidate(); return }
                var l = self.controls
                let now = Date()
                l.observe(self.controlAgents, now: now, isLive: self.controlMachinesLive)
                l.advance(now: now, down: Set(self.machines.filter { !$0.isLive }.map(\.id)))
                if l != self.controls { self.controls = l }
                if !self.controls.hasPending { t.invalidate(); self.controlTimer = nil }
            }
        }
    }
}
