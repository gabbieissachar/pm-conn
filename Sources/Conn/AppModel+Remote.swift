// One remote machine per Conn copy (multi-machine slice H1; README "A remote Herdr session"). `--remote ID=ALIAS:SESSION[:FARSOCKET]` makes the copy's one endpoint a remote machine's Herdr session,
// reached through an `ssh -N` that Conn starts and keeps (`RemoteTunnelSupervisor`). The rules, the states and the words are ConnCore's (`RemoteTunnel.swift`); this file is the app's side of them:
// the model the status bar reads, and the few calls `AppModel` makes.
//
// What a remote copy never does: attach a Herdr client (the client view of a remote machine is slice H4's explicit click), start an observe child (panes are text, read with `pane.read`), run `herdr status`
// (the supervisor's `ping` answers instead), or switch to another session. Sending turns on by itself only from the person's own remembered choice for this very machine (`AppModel+Sending`); no `--write`
// can match the endpoint's session, `<machine>-<instance>`.
import SwiftUI
import ConnCore

/// The remote machine of this copy: what the status bar shows and the supervisor that keeps the tunnel.
@MainActor
final class RemoteMachineModel: ObservableObject {
    /// The machine id shown in the status line.
    let id: String
    let alias: String?
    let endpoint: HerdrEndpoint
    /// The machine as it was named at launch; nil for a refused configuration.
    private let spec: RemoteMachineSpec?
    @Published private(set) var state: RemoteTunnelState = .connecting
    private let supervisor: RemoteTunnelSupervisor?

    /// nil for a launch without `--remote`. A refused configuration still makes a model (state `refused`, no supervisor), so the status bar can say why and nothing starts.
    static func make(config: AppConfig) -> RemoteMachineModel? {
        guard config.isRemote else { return nil }
        if let why = config.remoteProblem { return RemoteMachineModel(refused: why) }
        guard let spec = config.remote else { return nil }
        return make(spec: spec, config: config)
    }

    /// The tunnel of one remote machine: the launch's own (`--remote`) or one of the machine list's (slice H3a). The same rules and the same ssh choice apply to each.
    static func make(spec: RemoteMachineSpec, config: AppConfig) -> RemoteMachineModel {
        let uid = getuid()
        let choice: RemoteSSHChoice
        switch config.remoteSSHChoice {
        case .failure(let why): return RemoteMachineModel(refused: why.reason, id: spec.id, alias: spec.alias)
        case .success(let c): choice = c
        }
        // A person's own launch keeps its tunnels in Application Support; a scripted launch never writes there (CONN_STATE_DIR, else the short folder under /tmp).
        let env = ProcessInfo.processInfo.environment
        let support: String
        if config.isScriptedLaunch || config.runsInBackground {
            support = env["CONN_STATE_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? "/tmp/conn-support-\(uid)"
        } else {
            support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.path ?? NSHomeDirectory() + "/Library/Application Support"
        }
        let place: RemoteTunnelPlace
        do { place = try RemoteTunnelPlace.make(machine: spec.id, instance: RemoteTunnelPlace.newInstanceID(), support: support, uid: uid) }
        catch { return RemoteMachineModel(refused: "\(error)", id: spec.id, alias: spec.alias) }
        var childEnv = RemoteTunnelSupervisor.childEnvironment(from: env, keepAgent: choice.keepAgent)
        // A stand-in's far folder is the fixture's socket folder (run.sh puts it in `--socket-dir`), unless the launch names one.
        if !choice.keepAgent, childEnv["FAKE_SSH_FAR_DIR"] == nil, let dir = config.socketDir { childEnv["FAKE_SSH_FAR_DIR"] = dir }
        var cfg = RemoteTunnelSupervisor.Config(spec: spec, place: place, environment: childEnv)
        cfg.executable = choice.executable
        cfg.registry = ObserverRegistry.shared
        return RemoteMachineModel(spec: spec, config: cfg)
    }

    private init(spec: RemoteMachineSpec, config: RemoteTunnelSupervisor.Config) {
        self.spec = spec
        id = spec.id
        alias = spec.alias
        let box = Weak()
        supervisor = RemoteTunnelSupervisor(config: config) { state in
            DispatchQueue.main.async { MainActor.assumeIsolated { box.model?.apply(state) } }
        }
        endpoint = supervisor!.endpoint
        box.model = self
    }

    private init(refused why: String, id: String = "remote", alias: String? = nil) {
        self.id = id
        self.alias = alias
        spec = nil
        supervisor = nil
        endpoint = HerdrEndpoint(session: "\(id)-refused", socketDirectory: "/nonexistent", binaryPath: "", remoteMachine: id)
        state = .refused(why)
    }

    private final class Weak: @unchecked Sendable { weak var model: RemoteMachineModel? }

    private func apply(_ s: RemoteTunnelState) { if state != s { state = s } }

    /// The session of this machine's Herdr that the tunnel reaches, as a person names it.
    var farSession: String? { spec?.farSession }

    /// What a remembered choice for this machine is bound to: the machine as the launch names it and where ssh said its alias leads when the running tunnel was started. nil unless the tunnel is
    /// up and ssh answered.
    func sendingIdentity(machine: MachineID) -> String? {
        guard state.isUp, let spec = spec else { return nil }
        return SendingIdentity.remote(host: HostIdentity.current(), machine: machine, spec: spec, destination: supervisor?.destination)
    }

    func start() { supervisor?.start() }
    /// Ends the tunnel and its socket (a quit, a test). No `ssh` of this copy is left when it returns.
    func stop() { supervisor?.stop() }
    /// A wake from sleep and the Reconnect button: start over now.
    func reconnect() { if supervisor != nil, state.offersReconnect || state.isUp { supervisor?.restartNow() } }
    /// A wake from sleep: start over, except after a host key problem, which waits for a person's own press of Reconnect.
    func wake() { if state != .hostKeyProblem { reconnect() } }
    /// The pid of the running ssh (or its stand-in), for the check that kills it.
    var childProcessID: Int32? { supervisor?.childProcessID }
    var localSocketPath: String? { supervisor?.localSocketPath }
}

extension AppModel {
    /// The words for the session or machine this copy shows, in a dialog or a toast: the machine id for a remote one.
    var endpointName: String { endpoint.remoteMachine ?? endpoint.session }
}

/// The status bar's lead for a remote copy: `mbp · tunnel up · Herdr sending: off`, or the plain reason with a Reconnect button.
struct RemoteStatusLead: View {
    @ObservedObject var remote: RemoteMachineModel
    @EnvironmentObject var app: AppModel

    var body: some View {
        Text(RemoteStatusText.line(id: remote.id, state: remote.state, alias: remote.alias, sending: app.writesEnabled))
            .lineLimit(1).truncationMode(.tail)
            .accessibilityIdentifier("status-remote")
        if remote.state.offersReconnect {
            Button("Reconnect") { remote.reconnect() }
                .buttonStyle(.link).foregroundStyle(Color.accentColor).accessibilityIdentifier("status-remote-reconnect")
                .help("Start the tunnel again now")
        }
    }

    /// The dot before the line: the tunnel's own state.
    static func color(_ state: RemoteTunnelState) -> Color {
        switch state {
        case .up: return .green
        case .connecting: return .yellow
        default: return .red
        }
    }
}
