// Which agents sit at a Claude permission prompt that Herdr did not call blocked (see ConnCore/PermissionPrompt.swift for why).
//
// Every few seconds (`WatchSchedule`: a machine behind a tunnel is read less often and a few panes at once), only while the window is on screen and the app is in use, Conn reads the visible text of each Claude pane that
// Herdr says is working or idle (`pane.read`, plain text: one small read per pane, no stream) and asks `ClaudePermissionPrompt`
// whether the bottom of the screen is a permission prompt. A pane that is shows as needing you (the orange glyph, the Dock badge, the
// header count, the menu-bar list) until the screen stops showing it, one beat after the answer. Reads happen off the main thread, one
// beat at a time. Panes Herdr already calls blocked, done or unknown are not read. Nothing is sent to any pane.
//
// The same watch reads the one pane whose answer strip is on screen (`followed`) for the option Enter would pick there (`CursorChoice`): on each beat, when the
// strip appears, when the pointer comes to Enter and just after a key Conn sent. From the click until that last read the choice is withdrawn: the key may move the cursor.
import SwiftUI
import ConnCore

@MainActor
final class PermissionPromptWatch: ObservableObject {
    /// The panes whose screen shows a permission prompt now.
    @Published private(set) var panes: Set<String> = []

    /// The option Enter would pick on the followed pane. `words` is nil while a key is on its way there: the line keeps its room and says nothing.
    struct Choice: Equatable {
        let pane: String
        let words: String?
    }
    @Published private(set) var choice: Choice?
    /// Bumped by whatever makes a read that is still out too old to show: a newer read, a key, a drop, another session.
    private var choiceRound = 0
    /// Keys on their way, by pane.
    private var keysOut: [String: Int] = [:]

    /// One question about a pane's screen: its text, or nil when it cannot be read.
    typealias Reader = @Sendable (String) -> String?
    private var reader: Reader
    private var timer: Timer?
    /// A beat is out; `refresh` waits for the next one.
    private(set) var reading = false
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

    /// `followed` names the pane whose answer strip is on screen, if it is one of this machine's. While nobody is looking the choice goes: it would age unread.
    func start(snapshot: @escaping @MainActor () -> Snapshot, followed: @escaping @MainActor () -> String?, active: @escaping @MainActor () -> Bool) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: schedule.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                guard active() else { self.dropChoice(); return }
                self.refresh(snapshot())
                if let pane = followed() { self.readChoice(of: pane) } else { self.dropChoice() }
            }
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
        keysOut = [:]
        dropChoice()
    }
    private var epoch = 0

    /// One beat: read the candidates' screens in the background, then take the answer.
    func refresh(_ snapshot: Snapshot) {
        guard !reading else { return }
        let plan = schedule
        let ids = Self.candidates(in: snapshot)
        let shown = panes
        reading = true
        let read = reader
        let started = epoch
        Task { [weak self] in
            let found = await Task.detached(priority: .utility) { plan.beat(ids, showing: shown, read: read) }.value
            guard let self = self else { return }
            self.reading = false
            guard self.epoch == started else { return }       // the session changed while this beat was reading
            self.beats += 1
            self.readsInLastBeat = min(ids.count, plan.maxReads)
            if found != self.panes { self.panes = found }
        }
    }

    /// Read the followed pane's screen for the option Enter would pick. `dropping` takes away what is shown first, for a strip that has just appeared.
    /// Not held back by a beat in flight: it is one small read.
    func readChoice(of pane: String, dropping: Bool = false) {
        guard timer != nil, keysOut[pane] == nil else { return }        // CONN_PROMPT_WATCH=off reads no screen
        if dropping || choice?.pane != pane { dropChoice() }
        choiceRound += 1                // only the newest read is shown: an older one that answers last saw an older screen
        let read = reader, round = choiceRound, started = epoch
        Task { [weak self] in
            let words = await Task.detached(priority: .userInitiated) { read(pane).flatMap(CursorChoice.words(in:)) }.value
            guard let self = self, self.epoch == started, self.choiceRound == round else { return }
            let next = words.map { Choice(pane: pane, words: $0) }
            if next != self.choice { self.choice = next }
        }
    }

    func dropChoice() {
        choiceRound += 1
        if choice != nil { choice = nil }
    }

    /// A key is going to `pane`: withdraw its choice until `releaseChoice`.
    func holdChoice(of pane: String) {
        keysOut[pane, default: 0] += 1
        choiceRound += 1
        if choice?.pane == pane, choice?.words != nil { choice = Choice(pane: pane, words: nil) }
    }

    /// The key has arrived (or never will): with no other on its way, the pane may be read again. Answers whether it may.
    @discardableResult
    func releaseChoice(of pane: String) -> Bool {
        guard let n = keysOut[pane] else { return false }
        keysOut[pane] = n > 1 ? n - 1 : nil
        return n <= 1
    }

    /// For a check: forget what was found.
    func reset() { panes = []; dropChoice() }
}
