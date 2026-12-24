// Sending, per machine (multi-machine slice H3c; README "Safety model"). Each machine's client holds its own write policy, so turning sending on or off acts on one machine only.
//
// It is off until the person turns it on through the dialog that names the machine. The "on" is then remembered for that machine, bound to what the machine is (`SendingIdentity`), and comes back
// at a later launch only for that very machine. A session of this Mac can be told at once. A machine behind a tunnel can be told while its tunnel is up, and its sending is off while the tunnel is
// down. Turning sending off forgets the choice.
import SwiftUI
import ConnCore

extension AppModel {
    /// Where the choices are kept: a launch on stand-ins has its own, as for the remembered session.
    var sendingMemoryKey: String {
        config.fixture || config.socketDir != nil || config.herdrBin != nil ? SendingMemory.standInKey : SendingMemory.defaultsKey
    }

    // MARK: words

    /// What a person calls the thing sending is turned on for: with one machine its session (or the remote machine's id), with more "SESSION on MACHINE", and "session SESSION" for a
    /// ticked session of this Mac, which is its own machine.
    func sendingName(_ id: MachineID) -> String {
        guard machines.count > 1 else { return endpointName }
        guard let m = machine(id) else { return id.rawValue }
        if m.kind == .local { return "session \(m.endpoint.session)" }
        return "\(m.tunnel?.farSession ?? m.endpoint.session) on \(id.rawValue)"
    }

    /// The dialog's question: it names the machine it was asked for.
    func sendingQuestion(_ id: MachineID) -> String {
        let kind = machines.count > 1 ? "" : (endpoint.isRemote ? "machine " : "session ")
        return "Let Conn send text and keys to \(kind)\(sendingName(id))?"
    }

    func sendingExplanation(_ id: MachineID) -> String {
        let what = machine(id)?.tunnel != nil ? "machine" : "session"
        return "Conn will be able to type your text and press Enter (the compose box), press Esc or Ctrl+C to stop a working agent, and press the answer keys (arrows, Enter, Esc, 1 to 3, Y, N, Ctrl+C) "
            + "for an agent that needs you, in that agent's pane, one key per click and only when you ask. Agents act on what they receive. Panes stay observe-only: Conn never resizes or scrolls them. "
            + "This is for this \(what) only. Conn remembers it, so sending is still on after a restart, until you turn it off."
    }

    func composePlaceholder(for agent: Agent) -> String {
        guard let on = machineName(agent.machine) else { return privacy ? "Message" : "Message \(agent.name)" }
        return privacy ? "Message on \(on)" : "Send to \(agent.name) on \(on)"
    }

    // MARK: on and off

    func askToTurnOnSending(_ id: MachineID) { confirmSendingTo = id }
    /// The dialog's title and whether it shows, for the view.
    var sendingDialogTitle: String { confirmSendingTo.map { sendingQuestion($0) } ?? "" }
    var sendingDialogShown: Bool {
        get { confirmSendingTo != nil }
        set { if !newValue { confirmSendingTo = nil } }
    }

    /// Turn writes on for one machine (nil: the first). Only the user's explicit confirmation reaches here. The choice is remembered for that machine.
    func enableWrites(_ id: MachineID? = nil) {
        guard let m = machine(id ?? primaryMachineID) else { return }
        let name = sendingName(m.id)
        guard m.tunnel?.state.isUp ?? true else { toast("\(name) is not reachable, so sending stays off"); return }
        m.setSending(true)
        let identity = sendingIdentity(m)
        SendingMemory.remember(identity, for: m.id, in: Self.defaults, key: sendingMemoryKey)
        objectWillChange.send()
        toast("Sending to \(name) is on", detail: identity == nil ? "Conn cannot tell which machine this is, so it will not remember the choice" : nil)
    }

    /// Turn writes off for one machine (nil: the first), and forget the remembered choice.
    func disableWrites(_ id: MachineID? = nil) {
        guard let m = machine(id ?? primaryMachineID) else { return }
        m.setSending(false)
        SendingMemory.forget(m.id, in: Self.defaults, key: sendingMemoryKey)
        objectWillChange.send()
    }

    // MARK: the remembered choice

    /// The machines Conn remembers an "on" for while their sending is off: a tunnel that is down, another session of this Mac, an alias that leads elsewhere now. The status bar offers to forget each,
    /// so a choice can be taken back without the machine it was given for.
    var savedSendingNotInForce: [MachineID] {
        let saved = SendingMemory.load(from: Self.defaults, key: sendingMemoryKey)
        return machines.filter { !$0.sendingOn && saved[$0.id.rawValue] != nil }.map(\.id)
    }

    /// What the machine is, as far as it can be told now: nil means nothing is restored and nothing is remembered.
    func sendingIdentity(_ m: Machine) -> String? {
        if let tunnel = m.tunnel { return tunnel.sendingIdentity(machine: m.id) }
        guard !m.endpoint.session.isEmpty else { return nil }
        return SendingIdentity.local(host: HostIdentity.current(), machine: m.id, socketPath: m.endpoint.socketPath)
    }

    /// Turn sending on when the person had turned it on for exactly this machine. It never turns anything off.
    func restoreSending(_ m: Machine) {
        guard !m.sendingOn, SendingMemory.isOn(m.id, identity: sendingIdentity(m), in: Self.defaults, key: sendingMemoryKey) else { return }
        m.setSending(true)
        objectWillChange.send()
    }

    /// At launch: restore what can be told at once, and follow the tunnels of the other machines.
    func setUpSending() {
        for m in machines {
            guard let tunnel = m.tunnel else { restoreSending(m); continue }
            tunnel.$state.map(\.isUp).removeDuplicates().sink { [weak self, weak m] up in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self = self, let m = m else { return }
                        if up { self.restoreSending(m) } else { self.turnOffForTunnel(m) }
                    }
                }
            }.store(in: &fleetBag)
        }
    }

    /// The tunnel may lead somewhere else when it comes back, so nothing stays on across it. The remembered choice stays.
    private func turnOffForTunnel(_ m: Machine) {
        guard m.sendingOn else { return }
        m.setSending(false)
        objectWillChange.send()
    }
}

/// In the status bar, for each machine Conn remembers sending for while it is off: a way to take the choice back.
struct SavedSendingStatus: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        ForEach(app.savedSendingNotInForce, id: \.self) { id in
            Button(app.machineName(id).map { "Forget saved sending to \($0)" } ?? "Forget saved sending") { app.disableWrites(id) }
                .buttonStyle(.link).foregroundStyle(Color.accentColor).accessibilityIdentifier("status-sending-forget")
                .help("Sending is off now. Conn remembers that you turned it on and turns it on again when the same machine and session are back. Click to forget that.")
        }
    }
}
