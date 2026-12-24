// One machine of the fleet: one Herdr endpoint with everything that belongs to it (multi-machine slice H3a; README "Machines").
//
// The first machine is the one the copy was always about: its endpoint, store, client and permission watch are `AppModel`'s own (`store`, `client`, `endpoint`, `promptWatch`), which the session switch
// replaces, so this object reads them through closures instead of holding them. Every further machine owns its own: a store on its own endpoint (every agent of it carries the machine's id), a client
// that starts with sending off, a permission watch, and, for a machine of another computer, the tunnel that reaches it (slice H1). No machine reaches into another's store.
import SwiftUI
import Combine
import ConnCore

@MainActor
final class Machine: ObservableObject, Identifiable {
    enum Kind {
        /// A Herdr session of this Mac, the one `AppModel` has always shown.
        case primary
        /// A further Herdr session of this Mac, ticked in the chooser (`AppModel+LocalSessions.swift`).
        case local
        /// A Herdr session of this Mac that a fixture launch serves on a stand-in.
        case standIn
        /// A Herdr session of another machine, through the tunnel of `RemoteMachineModel`.
        case remote
    }

    let id: MachineID
    let label: String
    /// Its place in the machine list (0 is the first machine). It moves when a session is ticked or unticked.
    var order: Int
    let kind: Kind
    /// The tunnel of a machine of another computer.
    let tunnel: RemoteMachineModel?
    let promptWatch: PermissionPromptWatch
    /// What the app listens to of this machine; emptied when the machine is taken out of the fleet.
    var subscriptions = Set<AnyCancellable>()
    /// The panes whose command waits on a macOS privacy dialog (`PrivacyPromptWatch`). Set on the first machine only: the log that says so is this Mac's.
    var macOSWaits: () -> Set<String> = { [] }

    private let endpointOf: () -> HerdrEndpoint
    private let storeOf: () -> HerdrStore
    private let clientOf: () -> HerdrClient
    private let replaceClient: (HerdrClient) -> Void
    private var overlay: (base: Snapshot, panes: Set<String>, seen: SeenMarks?, shown: Snapshot)?
    /// The finishes the person already opened (L16), a thing of the first machine only: nil for every other.
    private let seenOf: (() -> SeenMarks)?
    /// The last time this machine stopped answering (stamped when it goes from live to not live; the window shows it, slice H3b). Not kept across launches.
    private(set) var lastSeen: Date?
    private var wasLive = false

    var endpoint: HerdrEndpoint { endpointOf() }
    var store: HerdrStore { storeOf() }
    var client: HerdrClient { clientOf() }

    /// Sending is on for this machine's session: its client may write.
    var sendingOn: Bool { client.writePolicy.allowsWrites(to: endpoint.session) }

    /// Turn sending on or off for this machine's session, and no other's. Only `AppModel+Sending` calls it.
    func setSending(_ on: Bool) {
        var policy = client.writePolicy
        policy.machine = id
        if on { policy.writableSessions.insert(endpoint.session) } else { policy.writableSessions.remove(endpoint.session) }
        replaceClient(HerdrClient(endpoint: endpoint, writePolicy: policy))
    }
    var link: HerdrStore.Link { store.link }

    /// The machine answers: its store holds a current snapshot (or is a fixture). A machine that never connected is down, not an error.
    var isLive: Bool { link == .live || link == .fixture }

    /// Herdr's snapshot of this machine, with the finishes the person already opened shown as idle (L16, the first machine only) and the agents at a permission prompt
    /// that Herdr did not call blocked shown as needing you.
    var shownSnapshot: Snapshot {
        let base = store.snapshot, panes = promptWatch.panes.union(macOSWaits()), marks = seenOf?()
        if panes.isEmpty && (marks?.isEmpty ?? true) { return base }
        if let c = overlay, c.panes == panes, c.seen == marks, c.base == base { return c.shown }
        let shown = marks.map { base.shown(prompts: panes, seen: $0, herdrSession: endpoint.session) } ?? base.showingPermissionPrompts(on: panes)
        overlay = (base, panes, marks, shown)
        return shown
    }

    /// Remember when the machine stopped answering. Called whenever a snapshot or a link changes, and by anything that is about to show the machine's state.
    func noteLiveness(now: Date = Date()) {
        if isLive { wasLive = true; lastSeen = nil }
        else if wasLive { wasLive = false; lastSeen = now }
    }

    /// A session switch gave this machine another session: when the old one stopped answering says nothing about the new one.
    func forgetLiveness() { wasLive = false; lastSeen = nil }

    /// Whether this machine's panes can be streamed through a `herdr` child (only the first machine's can: the others are read as text).
    var streamsPanes: Bool { kind == .primary }

    /// The first machine: everything is `AppModel`'s.
    init(primary id: MachineID, label: String, endpoint: @escaping () -> HerdrEndpoint, store: @escaping () -> HerdrStore, client: @escaping () -> HerdrClient,
         replaceClient: @escaping (HerdrClient) -> Void, promptWatch: PermissionPromptWatch, seen: @escaping () -> SeenMarks, tunnel: RemoteMachineModel?) {
        self.id = id; self.label = label; self.order = 0; self.kind = .primary; self.tunnel = tunnel; self.promptWatch = promptWatch; seenOf = seen
        endpointOf = endpoint; storeOf = store; clientOf = client; self.replaceClient = replaceClient
    }

    /// A further machine, with a store of its own on `endpoint` and a client that may not write until sending is turned on for this machine.
    init(id: MachineID, label: String, order: Int, kind: Kind, endpoint: HerdrEndpoint, tunnel: RemoteMachineModel?) {
        self.id = id; self.label = label; self.order = order; self.kind = kind; self.tunnel = tunnel; seenOf = nil
        let box = ClientBox(HerdrClient(endpoint: endpoint, writePolicy: WritePolicy(machine: id)))
        let store = HerdrStore(client: HerdrClient(endpoint: endpoint), machine: id)
        promptWatch = PermissionPromptWatch(client: HerdrClient(endpoint: endpoint))
        endpointOf = { endpoint }; storeOf = { store }; clientOf = { box.client }; replaceClient = { box.client = $0 }
    }

    private final class ClientBox {
        var client: HerdrClient
        init(_ client: HerdrClient) { self.client = client }
    }

    /// Start a further machine (the first machine's store and tunnel are started by `AppModel`).
    func start(followed: @escaping @MainActor () -> String?, active: @escaping @MainActor () -> Bool) {
        guard kind != .primary else { return }
        tunnel?.start()
        if case .refused? = tunnel?.state { return }          // nothing to read: the machine stays down, and the reason is the tunnel's
        store.start()
        if ProcessInfo.processInfo.environment["CONN_PROMPT_WATCH"] != "off" {
            promptWatch.start(snapshot: { [weak self] in self?.store.snapshot ?? .empty }, followed: followed, active: active)
        }
    }

    func stop() {
        guard kind != .primary else { return }
        store.stop(); promptWatch.stop(); tunnel?.stop()
    }

    /// A wake from sleep: reconnect now.
    func wake() {
        guard kind != .primary else { return }
        tunnel?.wake()
        store.reconnectNow()
    }
}
