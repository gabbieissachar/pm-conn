// The fleet (multi-machine slice H3a; README "Machines"): one `Machine` per Herdr endpoint, merged into one order.
//
// What belongs to one machine (spaces and tabs, a pane's text, its history, sending, the permission watch) reads `snapshot`, which is the snapshot of the selected agent's machine. What means
// "all machines" (the AGENTS list, Cmd+1 to Cmd+9, Cmd+J and the arrows, the needs-you count, the Dock badge, the menu bar) reads `fleet`, whose rule is ConnCore's `FleetView`.
// The first machine keeps `AppModel`'s own `store`, `client` and `endpoint`, so the session switch is as it was; the others are made here from the machine list, and from the sessions ticked
// in the chooser (`AppModel+LocalSessions.swift`).
import SwiftUI
import Combine
import ConnCore

extension AppModel {
    /// The first machine: the one `store`, `client` and `endpoint` belong to.
    var primaryMachine: Machine { machines[0] }
    /// The first machine's snapshot, with permission prompts shown as needing you.
    var primarySnapshot: Snapshot { machines.first?.shownSnapshot ?? store.snapshot }
    /// The machine of the selected agent; the first machine when nothing is selected or the selection's machine is not in the fleet.
    var selectedMachine: Machine { machine(selectedRef?.machine) ?? primaryMachine }

    func machine(_ id: MachineID?) -> Machine? { id.flatMap { id in machines.first { $0.id == id } } }

    /// The merged view of every machine. A machine that is down is in it but takes no part.
    var fleet: FleetView {
        FleetView(machines.map { (id: $0.id, order: $0.order, live: $0.isLive, snapshot: $0.shownSnapshot) })
    }

    /// Whether the agent's row says it is at a permission prompt (read from its screen on its own machine).
    func isPermissionPrompt(_ agent: Agent) -> Bool { machine(agent.machine)?.promptWatch.panes.contains(agent.pane) ?? false }

    /// The label of the space an agent is in, on its own machine.
    func spaceLabel(for agent: Agent) -> String { machine(agent.machine)?.shownSnapshot.workspace(agent.workspaceID)?.label ?? "" }

    /// Whether Conn may write to the selected agent: sending is on for that agent's machine.
    var selectedWritesEnabled: Bool { selectedRef.map { writesEnabled(for: $0) } ?? writesEnabled }

    /// The machine a row of another machine names: its label, only when the fleet has more than one machine (a copy with one machine shows no machine at all). The chip (slice H3b) shows it.
    func machineSuffix(for agent: Agent) -> String? { presentation().chip(for: agent) }

    /// The id a control, a placeholder or a tooltip names the machine by; nil with one machine, which shows no machine at all. A ticked session of this Mac is named by its
    /// session: its id is made from that name (lower case, cut at 16 characters).
    func machineName(_ id: MachineID) -> String? {
        guard machines.count > 1 else { return nil }
        if let m = machine(id), m.kind == .local { return m.label }
        return id.rawValue
    }

    // MARK: an agent's working folder

    /// The agent's working folder, only when the agent runs on this Mac: a remote agent's folder is never opened or probed here. A machine that is not in the fleet counts as remote.
    func localFolder(of agent: Agent) -> String? { agent.localFolder(onThisMac: machine(agent.machine).map { !$0.endpoint.isRemote } ?? false) }
    var selectedLocalFolder: String? { selectedAgent.flatMap { localFolder(of: $0) } }

    // MARK: the machine list

    /// The machine list of this launch: this Mac, then `--remote`, then the shared links file.
    func buildMachineList() -> MachineList {
        let flags = [config.remote].compactMap { $0 }
        return MachineList.make(local: MachineID.local, flags: flags, linksFile: Self.linksFileData(config: config))
    }

    /// The links file's bytes. A person's own launch reads `CONN_LINKS_FILE`, else `~/.config/fleet/links.json`; a scripted launch reads only `CONN_LINKS_FILE`, never the real file.
    static func linksFileData(config: AppConfig) -> Data? { config.fleetFile("links.json", variable: "CONN_LINKS_FILE") }

    // MARK: making and starting the machines

    /// Make the machines: the first from `AppModel`'s own, the others from the machine list (and, in a fixture launch, `--fixture-machines`). Nothing starts here.
    func setUpFleet() {
        let list = buildMachineList()
        machineList = list
        collapsedMachines = MachineFolds.load(from: Self.defaults)
        let first = Machine(primary: primaryMachineID, label: remote?.id ?? primaryMachineID.rawValue,
                            endpoint: { [unowned self] in self.endpoint }, store: { [unowned self] in self.store }, client: { [unowned self] in self.client },
                            replaceClient: { [unowned self] in self.replaceClient($0) }, promptWatch: promptWatch, seen: { [unowned self] in self.seen }, tunnel: remote)
        var all = [first]
        for entry in list.entries where entry.id != primaryMachineID {
            guard case .remote(let spec) = entry.kind else { continue }        // this Mac's own entry is the first machine (a `--remote` launch has no session of this Mac)
            let tunnel = RemoteMachineModel.make(spec: spec, config: config)
            all.append(Machine(id: entry.id, label: entry.label, order: all.count, kind: .remote, endpoint: tunnel.endpoint, tunnel: tunnel))
        }
        // A fixture launch with `--fixture-machines N`: the stand-in sessions `fake-m2` to `fake-mN` of the same socket folder are the machines mac2 to macN.
        if config.fixture, config.socketDir != nil, config.fixtureMachines > 1 {
            for n in 2...config.fixtureMachines {
                guard let id = MachineID("mac\(n)"), !all.contains(where: { $0.id == id }), all.count < Fleet.maxMachines else { continue }
                all.append(Machine(id: id, label: id.rawValue, order: all.count, kind: .standIn, endpoint: config.endpoint(forSession: "fake-m\(n)"), tunnel: nil))
            }
        }
        machines = all
        for m in all { watchMachine(m) }
        attachPeerAsks()
    }

    /// Follow a machine: its permission prompts, and, for a machine other than the first, its snapshots and its tunnel (the first machine's snapshots are `bindStore`'s). What is kept in
    /// `m.subscriptions` ends when the machine is taken out of the fleet.
    func watchMachine(_ m: Machine) {
        m.promptWatch.$panes.dropFirst().sink { [weak self] _ in
            self?.objectWillChange.send()
            DispatchQueue.main.async { self?.refreshDockBadge(); self?.controlObserve(); self?.nativeReader.bar?.refresh(); self?.watch.refreshBars() }
        }.store(in: &m.subscriptions)
        m.promptWatch.$choice.dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &m.subscriptions)
        guard m.kind != .primary else { return }
        m.store.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            DispatchQueue.main.async { self?.snapshotChanged() }
        }.store(in: &m.subscriptions)
        m.tunnel?.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.objectWillChange.send() } }.store(in: &fleetBag)
    }

    /// Start a machine other than the first (its store, tunnel and permission watch).
    func startMachine(_ m: Machine) {
        m.start(followed: { [weak self, id = m.id] in self?.enterChoicePane(on: id) }, active: { [weak self] in self.map { $0.windowVisible && $0.attentive } ?? false })
    }

    // MARK: asks of other machines (slice H5)

    /// The Herdr session Conn shows of each machine other than the first, as that machine's own node names it in an ask: a remote machine's far session, a stand-in's own.
    var peerAskSessions: [MachineID: String] {
        var sessions: [MachineID: String] = [:]
        for m in machines.dropFirst() {
            if let entry = machineList.entries.first(where: { $0.id == m.id }), case .remote(let spec) = entry.kind { sessions[m.id] = spec.farSession }
            else if m.kind == .standIn { sessions[m.id] = m.endpoint.session }
        }
        return sessions
    }

    /// Start reading the other machines' asks (ConnCore `PeerAsksFeed`). A fixture launch reads its made-up file (`run.sh` copies it, so a check can rewrite the copy; else the bundle's own).
    func attachPeerAsks() {
        let env = ProcessInfo.processInfo.environment
        let url: URL?
        if config.fixture {
            url = env["CONN_PEER_ASKS_FILE"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? Bundle.main.resourceURL?.appendingPathComponent("fixture/peer-asks.json")
        } else {
            url = OpenAsksSource.peerFeedURL(environment: env)
        }
        openAsks.setPeer(url: url, sessions: peerAskSessions)
    }

    /// Whether the agent runs on another computer, whose conversations are this Mac's reader's only through a link (`farSessions`). A session of this Mac ticked in the chooser
    /// (slice H3d) is not another computer: its conversations are on this Mac.
    func isOnAnotherMachine(_ agent: Agent) -> Bool { agent.machine != primaryMachineID && machine(agent.machine)?.kind != .local }

    /// The machine the notice over the Reader column names: the selected agent's, when it runs on another computer.
    var noTranscriptMachine: String? { selectedAgent.flatMap { isOnAnotherMachine($0) ? machineLabel($0.machine) : nil } }

    /// The machine chip of a Watch column: its agent's, or, when Conn does not see the agent (its machine is down, or has not answered yet), the machine the reader lists the conversation for.
    func columnMachineChip(for session: String, agent: Agent?) -> String? {
        if let agent { return machineSuffix(for: agent) }
        guard machines.count > 1, let far = farSessions.conversation(session) else { return nil }
        return machineLabel(far.machine)
    }

    /// Start the machines other than the first (their stores, tunnels and permission watches).
    func startFleet() {
        for m in machines.dropFirst() { startMachine(m) }
    }

    func fleetWoke() { for m in machines.dropFirst() { m.wake() } }

    func fleetShutdown() { for m in machines.dropFirst() { m.stop() } }

    // MARK: the pane slots

    /// Point a pane slot's source at the machine of the agent it shows: the first machine's panes are streamed (or read as text, by its verdict); another machine's are read as text through
    /// that machine's own client. Called before the slot is given its pane.
    func pointSlot(_ slot: PaneSlot, _ session: PaneSession, at machineID: MachineID?) {
        let want = machineID.flatMap { machine($0) != nil ? $0 : nil } ?? primaryMachineID
        guard (paneSlotMachine[slot] ?? primaryMachineID) != want else { return }
        paneSlotMachine[slot] = want
        if want == primaryMachineID { session.replaceSource(makeSource()) }
        else if let m = machine(want) { session.replaceSource(PaneReadSource(client: HerdrClient(endpoint: m.endpoint), interval: 1)) }
    }
}
