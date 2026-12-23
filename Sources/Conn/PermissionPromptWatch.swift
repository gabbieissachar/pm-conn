// Which agents sit at a Claude permission prompt that Herdr did not call blocked (see ConnCore/PermissionPrompt.swift for why).
//
// Every few seconds (`WatchSchedule`: a machine behind a tunnel is read less often and a few panes at once), only while the window is on screen and the app is in use, Conn reads the visible text of each Claude pane that
// Herdr says is working or idle (`pane.read`, plain text: one small read per pane, no stream) and asks `ClaudePermissionPrompt`
// whether the bottom of the screen is a permission prompt. A pane that is shows as needing you (the orange glyph, the Dock badge, the
// header count, the menu-bar list) until the screen stops showing it, one beat after the answer. Reads happen off the main thread, one
// beat at a time. Panes Herdr already calls blocked, done or unknown are not read. Nothing is sent to any pane.
import SwiftUI
import ConnCore

@MainActor
final class PermissionPromptWatch: ObservableObject {
    /// The panes whose screen shows a permission prompt now.
    @Published private(set) var panes: Set<String> = []

    /// One question about a pane's screen: its text, or nil when it cannot be read.
    typealias Reader = @Sendable (String) -> String?
    private var reader: Reader
    private var timer: Timer?
    private var inFlight = false
    private(set) var beats = 0
    private(set) var readsInLastBeat = 0
    private(set) var schedule: WatchSchedule

    init(reader: @escaping Reader, schedule: WatchSchedule = .local) { self.reader = reader; self.schedule = schedule }

    convenience init(client: HerdrClient) {
        client.timeout = 3
        self.init(reader: { pane in try? client.readPane(pane, source: .visible, ansi: false) }, schedule: .forMachine(remote: client.endpoint.isRemote))
    }

    /// Candidates are the Claude agents Herdr reports as working or idle.
    static func candidates(in snapshot: Snapshot) -> [String] {
        snapshot.agents.filter { $0.harness == "claude" && ($0.state == .working || $0.state == .idle) }.map(\.pane)
    }

    func start(snapshot: @escaping @MainActor () -> Snapshot, active: @escaping @MainActor () -> Bool) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: schedule.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self = self, active() { self.refresh(snapshot()) } }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    /// Conn moved to another Herdr session: read that session's panes from now on. What was found belongs to the old one, so it goes. A beat still reading the old session's screens is
    /// let go of: its answer is dropped.
    func retarget(client: HerdrClient) {
        client.timeout = 3
        reader = { pane in try? client.readPane(pane, source: .visible, ansi: false) }
        schedule = .forMachine(remote: client.endpoint.isRemote)
        epoch += 1
        if !panes.isEmpty { panes = [] }
    }
    private var epoch = 0

    /// One beat: read the candidates' screens in the background, then take the answer.
    func refresh(_ snapshot: Snapshot) {
        guard !inFlight else { return }
        let plan = schedule
        let ids = Self.candidates(in: snapshot)
        let shown = panes
        inFlight = true
        let read = reader
        let started = epoch
        Task { [weak self] in
            let found = await Task.detached(priority: .utility) { plan.beat(ids, showing: shown, read: read) }.value
            guard let self = self else { return }
            self.inFlight = false
            guard self.epoch == started else { return }       // the session changed while this beat was reading
            self.beats += 1
            self.readsInLastBeat = min(ids.count, plan.maxReads)
            if found != self.panes { self.panes = found }
        }
    }

    /// For a check: forget what was found.
    func reset() { panes = [] }
}
