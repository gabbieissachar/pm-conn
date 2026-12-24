// The sidebar's data: `session.snapshot` plus `events.subscribe`, kept current across reconnects.
//
// Events are cache invalidation, not state: every event (coalesced over 150 ms) triggers a fresh snapshot read, as the
// Herdr docs prescribe. Per-pane status events need a pane id, so the subscription is rebuilt whenever the pane set
// changes. A health ping on its own connection catches a connection that died silently (sleep, a wedged server).
import Foundation
import Combine

public final class HerdrStore: ObservableObject {
    public enum Link: Equatable {
        case connecting, live, fixture
        case reconnecting(String)
    }

    public struct LinkLoss: Equatable, Sendable {
        public var snapshot: Snapshot
        public var at: Date
        public init(snapshot: Snapshot, at: Date) { self.snapshot = snapshot; self.at = at }
    }

    @Published public private(set) var snapshot = Snapshot.empty
    @Published public private(set) var link: Link = .connecting
    /// Which hop the last failure was at (the socket or the session) while the link is `reconnecting`; nil while it is live. Set together with `link`.
    @Published public private(set) var failure: LinkFailure?
    /// When the link last changed kind (connecting, live, fixture, reconnecting). A new reason inside `reconnecting` does not move it.
    @Published public private(set) var linkSince = Date()
    /// The snapshot as it was when the link last left live, and when: what the first fresh one after the outage is compared with (ROADMAP L7).
    /// Recorded on the store's queue before `link` changes, so a quick reconnect cannot replace it with the fresh snapshot.
    public private(set) var lastLoss: LinkLoss?
    @Published public private(set) var eventCount = 0
    @Published public private(set) var snapshotMillis: Double = 0
    @Published public private(set) var snapshotBytes = 0
    @Published public private(set) var reconnectCount = 0
    /// How long the last outage lasted, from the connection loss to the first good snapshot afterwards.
    @Published public private(set) var lastOutageSeconds: Double?

    public let client: HerdrClient
    public let isFixture: Bool
    /// The machine whose Herdr session this store reads: every agent of its snapshots carries it (two machines can both hold `w1:p1`).
    public let machine: MachineID
    public var backoffInitial: TimeInterval = 0.5
    public var backoffMax: TimeInterval = 2
    public var pingInterval: TimeInterval = 20
    /// Conn's own clock for the heard times (events carry no time). A test sets it.
    public var clock: () -> Date = Date.init

    private var stopped = false
    private let lock = NSLock()
    private var activeSub: UnixLineSocket?
    private var refreshPending = false
    private var generation = 0
    private var outageStartedAt: Date?
    private var resubscribing = false
    /// When Conn last heard anything about each pane (an event that names it, a snapshot in which its state changed, or the first snapshot after the link was
    /// lost). Guarded by `lock`; written on `queue`. Not published: the sidebar re-reads it on its own beat.
    private var heard: [String: Date] = [:]
    /// The next snapshot is Herdr's word on everything (launch, or the first one after the link was lost): every pane counts as heard.
    private var heardResetPending = true
    /// Published state changes land on this queue (the main queue in the app).
    private let queue: DispatchQueue

    public init(client: HerdrClient, machine: MachineID = .local, queue: DispatchQueue = .main) {
        self.client = client
        self.machine = machine
        self.queue = queue
        self.isFixture = false
    }

    public init(client: HerdrClient, fixture: Snapshot, machine: MachineID = .local, queue: DispatchQueue = .main) {
        self.client = client
        self.machine = machine
        self.queue = queue
        self.isFixture = true
        self.snapshot = fixture
        self.link = .fixture
    }

    public func start() {
        guard !isFixture else { return }
        lock.lock(); stopped = false; generation += 1; let g = generation; lock.unlock()
        Thread.detachNewThread { [weak self] in self?.runLoop(generation: g) }
    }

    public func stop() {
        lock.lock(); stopped = true; generation += 1; let sub = activeSub; lock.unlock()
        sub?.shutdown()
    }

    /// Drop the current connection and reconnect now (wake from sleep).
    public func reconnectNow() {
        lock.lock(); let sub = activeSub; lock.unlock()
        sub?.shutdown()
    }

    /// When Conn last heard anything about this pane, on Conn's clock; nil when it has not (a fixture, or a pane that is not in the snapshot).
    public func heardAt(_ paneID: String) -> Date? { lock.lock(); defer { lock.unlock() }; return heard[paneID] }

    public func fixtureSet(_ paneID: String, state: AgentState) {
        guard isFixture else { return }
        var s = snapshot
        s.setState(paneID, to: state)
        snapshot = s
    }

    private func isCurrent(_ g: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return !stopped && generation == g }

    private func publish(_ snap: Snapshot, millis: Double, bytes: Int) {
        let t = clock()
        queue.async {
            self.noteHeard(snap, at: t)
            if self.snapshot != snap { self.snapshot = snap }
            self.snapshotMillis = millis
            self.snapshotBytes = bytes
            if let t = self.outageStartedAt { self.lastOutageSeconds = Date().timeIntervalSince(t); self.outageStartedAt = nil }
            self.apply(.live, failure: nil, at: t)
        }
    }

    private func setLink(_ l: Link, failure f: LinkFailure? = nil) {
        let t = clock()
        queue.async {
            if case .reconnecting = l, self.outageStartedAt == nil {
                // One outage is one count however many retries it takes.
                self.outageStartedAt = Date()
                self.reconnectCount += 1
            }
            if case .reconnecting = l { self.lock.lock(); self.heardResetPending = true; self.lock.unlock() }
            self.apply(l, failure: f, at: t)
        }
    }

    /// Set the link, its failure and, when the kind changed, the time it did. On `queue`. The failure goes first so that whoever reacts to the link sees it.
    private func apply(_ l: Link, failure f: LinkFailure?, at t: Date) {
        if failure != f { failure = f }
        if !Self.sameKind(link, l) {
            if link == .live { lastLoss = LinkLoss(snapshot: snapshot, at: t) }
            linkSince = t
        }
        if link != l { link = l }       // every assignment publishes, and a session that stays down is retried every few seconds
    }

    private static func sameKind(_ a: Link, _ b: Link) -> Bool {
        switch (a, b) {
        case (.connecting, .connecting), (.live, .live), (.fixture, .fixture), (.reconnecting, .reconnecting): return true
        default: return false
        }
    }

    /// Stamp the panes this snapshot says something new about, on queue and before the snapshot is assigned (the one it replaces is still `snapshot`).
    private func noteHeard(_ snap: Snapshot, at t: Date) {
        lock.lock(); defer { lock.unlock() }
        if heardResetPending {
            for a in snap.agents { heard[a.pane] = t }
            heardResetPending = false
        } else {
            let before = Dictionary(snapshot.agents.map { ($0.pane, $0) }, uniquingKeysWith: { a, _ in a })
            for a in snap.agents {
                if let p = before[a.pane], p.state == a.state, p.stateChangeSeq == a.stateChangeSeq, heard[a.pane] != nil { continue }
                heard[a.pane] = t
            }
        }
        let now = Set(snap.agents.map(\.pane))
        if heard.keys.contains(where: { !now.contains($0) }) { heard = heard.filter { now.contains($0.key) } }
    }

    /// The events that report the agent in a pane. The others that name a pane (focused, moved, updated, closed) are the person's own actions in Herdr's client or a change of
    /// layout: they say nothing about the agent, so they must not make a silent working agent read live again. A real change of state also reaches `heard` through the snapshot.
    private static let agentEvents: Set<String> = ["pane.agent_status_changed", "pane.agent_detected"]

    /// The pane an agent event is about (`data.pane_id`, or `data.pane.pane_id`); nil for any other event.
    static func paneID(inEvent obj: [String: Any]) -> String? {
        guard let name = obj["event"] as? String, agentEvents.contains(name), let d = obj["data"] as? [String: Any] else { return nil }
        if let p = d["pane_id"] as? String { return p }
        return (d["pane"] as? [String: Any])?["pane_id"] as? String
    }

    private func noteEvent(_ obj: [String: Any]) {
        guard let pane = Self.paneID(inEvent: obj) else { return }
        let t = clock()
        queue.async { self.lock.lock(); if self.snapshot.agent(pane) != nil { self.heard[pane] = t }; self.lock.unlock() }
    }

    private func fetchSnapshot() -> (Snapshot, Double, Int)? {
        let t0 = Date()
        guard let (obj, bytes) = try? client.callCounting(.snapshot), let snap = Snapshot(response: obj, machine: machine) else { return nil }
        let ms = Date().timeIntervalSince(t0) * 1000
        return (snap, ms, bytes)
    }

    private static let lifecycleEvents = ["workspace.created", "workspace.updated", "workspace.renamed", "workspace.moved", "workspace.reordered",
                                          "workspace.closed", "workspace.focused", "tab.created", "tab.closed", "tab.focused", "tab.renamed",
                                          "tab.moved", "pane.created", "pane.updated", "pane.closed", "pane.focused", "pane.moved", "pane.exited",
                                          "pane.agent_detected", "layout.updated"]

    /// What the store subscribes to for a session with these panes: every lifecycle event, and a status change for each pane. The recorder and the replay server
    /// (`HerdrReplayTests`) use the same list, so a recording is of the traffic this app asks for.
    public static func subscriptions(for paneIDs: [String]) -> [[String: Any]] {
        lifecycleEvents.map { ["type": $0] } + paneIDs.map { ["type": "pane.agent_status_changed", "pane_id": $0] }
    }

    private func runLoop(generation g: Int) {
        var backoff = backoffInitial
        func wait() { Thread.sleep(forTimeInterval: backoff); backoff = min(backoff * 2, backoffMax) }
        while isCurrent(g) {
            guard let sock = UnixLineSocket(path: client.endpoint.socketPath) else {
                let why = "no socket for session \(client.endpoint.session)"
                setLink(.reconnecting(why), failure: LinkFailure(hop: .herdrSocket, reason: why)); wait(); continue
            }
            lock.lock(); activeSub = sock; lock.unlock()
            // Per-pane status events need a pane id, so read a snapshot first to learn the pane set.
            guard let (first, ms, bytes) = fetchSnapshot() else {
                sock.close(); setLink(.reconnecting("snapshot failed"), failure: LinkFailure(hop: .herdrSession, reason: "snapshot failed")); wait(); continue
            }
            var subscribed = Set(first.paneIDs)
            let subs = Self.subscriptions(for: first.paneIDs)
            guard sock.writeLine(["id": "conn_events.subscribe", "method": "events.subscribe", "params": ["subscriptions": subs]]),
                  let ack = sock.readJSON(timeout: 10), ack["error"] == nil else {
                sock.close(); setLink(.reconnecting("subscribe refused"), failure: LinkFailure(hop: .herdrSession, reason: "subscribe refused")); wait(); continue
            }
            backoff = backoffInitial
            publish(first, millis: ms, bytes: bytes)
            startPinger(sock: sock, generation: g)
            while isCurrent(g), let line = sock.readLine() {
                guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                if obj["error"] != nil { break }                        // events_lost: resubscribe and resnapshot
                queue.async { self.eventCount += 1 }
                noteEvent(obj)
                scheduleRefresh { [weak self] snap, ms, bytes in
                    guard let self = self else { return }
                    self.publish(snap, millis: ms, bytes: bytes)
                    if Set(snap.paneIDs) != subscribed {
                        // The pane set changed: per-pane status events need a new subscription. Not an outage.
                        subscribed = Set(snap.paneIDs)
                        self.lock.lock(); self.resubscribing = true; self.lock.unlock()
                        sock.shutdown()
                    }
                }
            }
            sock.close()
            lock.lock(); let planned = resubscribing; resubscribing = false; lock.unlock()
            if isCurrent(g), !planned { setLink(.reconnecting("connection closed"), failure: LinkFailure(hop: .herdrSession, reason: "connection closed")); Thread.sleep(forTimeInterval: backoffInitial) }
        }
    }

    /// Closes `sock` if a ping on a fresh connection fails twice in a row, so a silently dead subscription reconnects.
    private func startPinger(sock: UnixLineSocket, generation g: Int) {
        let interval = pingInterval
        Thread.detachNewThread { [weak self] in
            var failures = 0
            while let self = self, self.isCurrent(g) {
                Thread.sleep(forTimeInterval: interval)
                guard self.isCurrent(g) else { return }
                self.lock.lock(); let current = self.activeSub === sock; self.lock.unlock()
                if !current { return }
                if (try? self.client.call(.ping)) == nil { failures += 1 } else { failures = 0 }
                if failures >= 2 { sock.shutdown(); return }
            }
        }
    }

    /// Events are cache invalidation: coalesce a burst into one authoritative snapshot read.
    private func scheduleRefresh(_ done: @escaping (Snapshot, Double, Int) -> Void) {
        lock.lock()
        if refreshPending { lock.unlock(); return }
        refreshPending = true
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self = self else { return }
            self.lock.lock(); self.refreshPending = false; self.lock.unlock()
            if let (snap, ms, bytes) = self.fetchSnapshot() { done(snap, ms, bytes) }
        }
    }
}
