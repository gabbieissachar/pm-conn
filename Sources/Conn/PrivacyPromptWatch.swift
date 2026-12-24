// Which agents wait on a macOS privacy dialog (README "Waiting on a macOS prompt"): reads macOS's own privacy log while Conn runs, and marks the row of the agent whose process asked.
//
// `/usr/bin/log stream --style ndjson --predicate '... AUTHREQ_ ...'` runs as a child process, read line by line; each line goes to the pure tracker (`PrivacyPromptTracker`). A request that has waited
// half a second with no result is looked for: Herdr names each pane's shell (`pane.process_info`, read-only), the kernel's process table gives the trees, and the pane whose tree holds the asking
// process gets the mark (`PaneOfProcess`). The result line takes it away. If the log reader ends, every wait ends with it, so no row is left marked for good.
//
// It is behind a setting (`conn.macosPromptWatch`, in the Agents menu) and runs only in a person's launch: a scripted launch never runs the real program, only a stand-in named by `CONN_PRIVACY_LOG`
// (a program that prints recorded lines), so no check reads this Mac's own privacy log. A log that cannot start ends the watch quietly. Nothing is sent to any pane and nothing is written.
import Foundation
import Combine
import ConnCore

@MainActor
final class PrivacyPromptWatch: ObservableObject {
    static let settingKey = "conn.macosPromptWatch"
    /// Whether the mark is on when the person has not chosen. It shipped off; the lab proof (README "Waiting on a macOS prompt": a day of the Mac's own log read in full, by the owner's word) turned it on.
    /// The Agents menu's "Mark Agents Waiting on a macOS Prompt" turns it off.
    static let defaultOn = true

    struct Providers {
        /// The agents to look under, read on the main thread (pane id and name).
        var agents: () -> [(id: String, name: String)] = { [] }
        /// A pane's shell pid, asked of Herdr (blocking: off the main thread). nil: none, or Herdr could not be asked.
        var paneShell: @Sendable (String) -> Int32? = { _ in nil }
        var table: @Sendable () -> [ProcessEdge] = { ProcessTable.read() }
    }

    /// The panes whose agent waits on a macOS prompt now.
    @Published private(set) var panes: Set<String> = []
    var providers = Providers()
    /// Whether a process is still running (not a zombie). A check replaces it.
    var isAlive: (Int32) -> Bool = { ProcessProbe.isAlive($0) }
    /// The steady clock the half second is judged by, and how a later look is asked for. A check replaces both.
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, work in DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } } }
    static let maxPanes = 64

    private var tracker = PrivacyPromptTracker()
    private var child: Process?
    private var buffer = ""
    private var looking = false
    private var lookAgain = false
    /// Test hooks.
    private(set) var linesHeard = 0
    private(set) var looks = 0
    private(set) var readerEnds = 0
    var isReading: Bool { child != nil }

    static func isOn(_ defaults: UserDefaults) -> Bool { defaults.object(forKey: settingKey) as? Bool ?? defaultOn }

    /// Run `program` with `arguments` and read its lines. A program that cannot start ends the watch quietly. The caller decides which program: the real log in a person's launch, a stand-in otherwise.
    func start(program: String, arguments: [String]) {
        stop()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: program)
        p.arguments = arguments
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(text) } }
        }
        p.terminationHandler = { [weak self] ended in
            DispatchQueue.main.async { MainActor.assumeIsolated { if self?.child === ended { self?.readerEnded() } } }
        }
        do { try p.run() } catch { readerEnded(); return }
        child = p
    }

    func stop() {
        if let p = child {
            child = nil
            (p.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            if p.isRunning { p.terminate() }
        }
        buffer = ""
        tracker.readerEnded()
        publish()
    }

    /// Text from the reader: whole lines go to `hear`, a half line waits for its rest.
    private func received(_ text: String) {
        guard child != nil else { return }     // a chunk that arrives after the reader ended or was stopped is not heard: nothing may be left waiting for good
        buffer += text
        var lines = buffer.components(separatedBy: "\n")
        buffer = lines.removeLast()
        if buffer.count > 262_144 { buffer = "" }
        let now = clock()
        for l in lines { hear(l, at: now) }
    }

    /// One line, at `now`. A context line schedules the look that comes once the half second has passed.
    func hear(_ text: String, at now: TimeInterval) {
        guard let line = PrivacyLogLine.parse(text) else { return }
        linesHeard += 1
        tracker.apply(line, at: now)
        if case .context = line {
            schedule(PrivacyPromptTracker.patienceSeconds + 0.02) { [weak self] in
                guard let self = self else { return }
                Task { await self.look(at: self.clock()) }
            }
        }
        publish()
    }

    /// The reader ended on its own (or could not start): no result line will come for anything still open.
    func readerEnded() {
        readerEnds += 1
        child = nil
        buffer = ""
        tracker.readerEnded()
        publish()
    }

    /// The 5 s beat: a request whose asking processes have all ended, with no result line (Ctrl-C at the command while its dialog was up), stops being a wait.
    func beat() {
        guard tracker.pendingCount > 0 else { return }
        tracker.dropEnded(isAlive: isAlive)
        publish()
    }

    /// Look for the pane of every request that has waited long enough. At most one look runs at a time; one asked for meanwhile runs after it, at the time it is then (a request heard while a look ran
    /// is judged by the clock of the next pass, not by the time the first one began).
    func look(at now: TimeInterval) async {
        if looking { lookAgain = true; return }
        guard !tracker.due(at: now).isEmpty else { return }
        looking = true
        defer { looking = false }
        var at = now
        repeat {
            lookAgain = false
            let due = tracker.due(at: at)
            if due.isEmpty { break }
            looks += 1
            let listed = Array(providers.agents().prefix(Self.maxPanes))
            let p = providers
            let found = await Task.detached(priority: .utility) { () -> [(String, String?)] in
                var roots: [(pane: String, shell: Int32)] = []
                for a in listed { if let shell = p.paneShell(a.id) { roots.append((a.id, shell)) } }
                let table = roots.isEmpty ? [] : p.table()
                return due.map { ($0.request, PaneOfProcess.find($0.pids, roots: roots, table: table)) }
            }.value
            for (request, pane) in found { tracker.found(request: request, pane: pane) }
            publish()
            at = max(at, clock())
        } while lookAgain
    }

    private func publish() {
        let next = tracker.waitingPanes
        if next != panes { panes = next }
    }

    /// The Herdr session changed: a request waiting under the old one says nothing about the new one's panes. The log goes on being read.
    func forgetWaits() {
        tracker.readerEnded()
        publish()
    }

    /// For a check: forget everything.
    func reset() { stop(); tracker = PrivacyPromptTracker(); panes = []; linesHeard = 0; looks = 0; readerEnds = 0 }
}
