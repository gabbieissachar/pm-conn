// The client view of another machine (multi-machine slice H4; README "Herdr client mode"): `herdr --remote <ssh alias> --session <far session>` in a pty of its own, one per machine.
//
// It starts only from the person's click on that machine's Attach button: never at launch, on a selection or on a jump. Herdr owns that SSH and its sign-in prompts; the tunnel of the machine
// (`AppModel+Remote.swift`) is a separate thing and keeps its own state. Conn's sidebar moves a running client with the same keys as the local one, worked out from that machine's snapshot
// (`AppModel.moveHerdrClient`). A quit stops every one.
import SwiftUI
import ConnCore
import ConnTerminal

/// One other machine's client: its pty, and the keys the config it started with binds.
@MainActor
final class RemoteClient {
    let terminal = FallbackTerminalController()
    var keymap: HerdrClientKeymap?
    var keymapProblem: String?
    /// Why the last click did not start it.
    var error: String?
}

extension AppModel {
    /// The machine as the launch or the links file named it: the alias and the far session the client needs.
    func remoteSpec(_ id: MachineID) -> RemoteMachineSpec? { machineList.remotes.first { $0.id == id.rawValue } }

    /// The machine whose client the Herdr client view shows: the selected agent's when that machine is reached over a tunnel, else the first machine.
    var clientViewMachine: Machine { selectedMachine.tunnel != nil ? selectedMachine : primaryMachine }

    /// The client that shows `machine`, made or not yet: nil for a machine that has none.
    func clientTerminal(for machine: Machine) -> FallbackTerminalController? {
        if machine.tunnel != nil { return remoteClients[machine.id]?.terminal }
        return machine === primaryMachine ? fallback : nil
    }

    /// The `herdr` that runs another machine's client: the local client's own (`--herdr-bin` first). A scripted launch runs only the stand-in `CONN_REMOTE_HERDR_BIN` names.
    var remoteHerdrBinary: String? {
        FallbackTerminalController.remoteBinary(scripted: config.isScriptedLaunch || config.runsInBackground,
                                                standIn: ProcessInfo.processInfo.environment["CONN_REMOTE_HERDR_BIN"], installed: config.herdrBin ?? HerdrEndpoint.findBinary())
    }

    /// Start the client of another machine. Only that machine's Attach button calls this (and the check that stands in for its click).
    func attachRemoteClient(machine id: MachineID) {
        guard machine(id)?.tunnel != nil, let spec = remoteSpec(id) else { return }
        let client = remoteClients[id] ?? RemoteClient()
        remoteClients[id] = client
        guard !client.terminal.running else { return }
        defer { objectWillChange.send() }
        client.error = nil
        guard let binary = remoteHerdrBinary else { client.error = "The herdr command was not found."; return }
        do {
            let clientConfig = try HerdrClientConfig.resolve(hideSidebar: hideHerdrSidebar, custom: config.clientConfigPath)
            do { client.keymap = try HerdrClientKeymap.load(configPath: clientConfig); client.keymapProblem = nil }
            catch { client.keymap = nil; client.keymapProblem = "\(error)" }
            var environment = ProcessInfo.processInfo.environment
            // A scripted launch's stand-in finds the far session in the fixture's socket folder, as the stand-in ssh does.
            if config.isScriptedLaunch || config.runsInBackground, environment["FAKE_SSH_FAR_DIR"] == nil, let dir = config.socketDir { environment["FAKE_SSH_FAR_DIR"] = dir }
            client.terminal.onStateChange = { [weak self] in self?.objectWillChange.send() }
            client.terminal.startRemote(executable: binary, alias: spec.alias, farSession: spec.farSession, theme: terminalTheme, clientConfig: clientConfig, base: environment)
            if !client.terminal.running { client.error = "The herdr command needs a full path: check --herdr-bin, CONN_HERDR_BIN and HERDR_BIN." }
        } catch {
            client.error = "\(error)"
        }
    }

    func stopRemoteClients() { for client in remoteClients.values { client.terminal.stop() } }
}
