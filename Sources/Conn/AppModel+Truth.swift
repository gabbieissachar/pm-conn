// What the sidebar says is true (ROADMAP L8, L22, L7, L16): the marks on the agent rows, the ladder of hops, the report after Herdr went away, and the
// finishes the person already opened. The pure parts are in ConnCore (`AgentMark`, `LinkLadder`, `AgentReturn`, `SeenMarks`); this file wires them to the app.
// Nothing here writes to Herdr, calls its focus, or makes a request of its own to the reader or the organizer.
import SwiftUI
import ConnCore
import ConnReader

extension AppModel {
    // MARK: wiring

    /// The preferences key of the seen finishes: apart for a fixture launch, so a check's marks never reach the real list.
    static func seenKey(fixture: Bool) -> String { fixture ? "conn.seenDone.fixture" : "conn.seenDone" }

    func wireTruth() {
        // The ladder reads the pane sessions: a change of either one is a change of the stream hop.
        for p in [primary, secondary] {
            p.$state.removeDuplicates().sink { [weak self] _ in DispatchQueue.main.async { self?.refreshLadder() } }.store(in: &cancellables)
        }
        // The time a sleep began: after a wake the link always reconnects, and the report says how long Herdr was out of reach, not only how long the retry took.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleptAt = Date() }
        }
        refreshLadder()
        // A fixture launch looks only in the folder it is given, never in the owner's home.
        let fixtureHome = ProcessInfo.processInfo.environment["CONN_TRANSCRIPTS_HOME"].map { URL(fileURLWithPath: $0) }
        transcripts = TranscriptClock(home: config.fixture ? fixtureHome : FileManager.default.homeDirectoryForCurrentUser)
        transcriptTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.lookAtTranscripts() } }
    }

    // MARK: marks on the rows (L8)

    /// What one agent row shows for its state, at `now`: live, quiet (a working agent that neither Herdr nor its own session log has shown anything for
    /// `quietAfter`) or last known (the link is down).
    func rowStatus(for a: Agent, now: Date) -> AgentRowStatus {
        let source = machine(a.machine)?.store ?? store          // each machine's agents are as old as that machine's own store says
        let written = transcriptID(for: a).flatMap { transcripts.writtenAt($0) }
        let mark = AgentMarks.classify(state: a.state, heardAt: source.heardAt(a.pane), writtenAt: written, link: source.link, linkSince: source.linkSince,
                                       now: now, quietAfter: quietAfter)
        return AgentRowStatus.make(agent: a, mark: mark, promptShown: isPermissionPrompt(a), waitsOnMacOS: isWaitingOnMacOS(a), now: now)
    }

    /// The session whose log speaks for a row: a working agent on this Mac that Herdr names a session for. nil: Herdr's clock alone.
    private func transcriptID(for a: Agent) -> TranscriptID? {
        guard a.state == .working, !endpoint.isRemote, !isOnAnotherMachine(a), let session = a.sessionID else { return nil }
        return TranscriptID(harness: a.harness, sessionID: session)
    }

    /// The agents whose session logs the clock looks at: the working ones of every session of this Mac, the ticked ones included (`transcriptID` leaves other computers out).
    var agentsWithWatchedLogs: [Agent] { machines.flatMap { $0.shownSnapshot.agents }.filter { transcriptID(for: $0) != nil } }

    /// Have the clock look at the working agents' logs. It reads off the main thread; the rows show what it last saw.
    private func lookAtTranscripts() { transcripts.look(at: Set(agentsWithWatchedLogs.compactMap { transcriptID(for: $0) })) }

    // MARK: seen finishes (L16)

    /// A person's pick of an agent: when Herdr says it finished and nobody has looked (`done`), that finish is now seen. Any other state changes nothing, and
    /// `blocked` is never hidden. Conn-local: no focus call, no write to Herdr.
    func markSeen(_ paneID: String) {
        guard let base = store.snapshot.agent(paneID) else { return }
        var s = seen
        guard s.markSeen(base, herdrSession: endpoint.session) else { return }
        seen = s
        persistSeen()
        refreshDockBadge()
    }

    /// Drop the marks Herdr's own snapshot no longer backs (the pane is gone, in another state, or finished again). Only while the link is live: during an outage
    /// the snapshot is old news, and a restart brings back an empty agents list that is not a verdict.
    func observeSeen() {
        guard !seen.isEmpty, store.link == .live else { return }
        var s = seen
        if s.observe(store.snapshot.agents, herdrSession: endpoint.session) { seen = s; persistSeen(); refreshDockBadge() }
    }

    private func persistSeen() {
        var s = seen
        s.prune(now: Date())
        Self.defaults.set(s.encoded, forKey: Self.seenKey(fixture: config.fixture))
    }

    // MARK: after Herdr was away (L7)

    /// The first fresh snapshot after an outage: which agents came back. The report outlives the outage: its strip and the "not found" rows stay until the
    /// agents return or the person clears them. A launch while Herdr was down has no "before" and makes no report.
    func reportReturn() {
        guard let loss = store.lastLoss else { return }
        let fresh = store.snapshot.agents
        let now = Date()
        var began = loss.at
        if let s = sleptAt, s <= loss.at.addingTimeInterval(1), now.timeIntervalSince(s) < 7 * 86_400 { began = s }
        let report = RestartReport.make(lastGood: loss.snapshot.agents, fresh: fresh, outageBegan: began, endedAt: now,
                                        carried: restartReport?.stillMissing(in: fresh) ?? [])
        restartReport = report.before > 0 ? report : nil
    }

    /// The agents that did not come back and have not reported again, in the order they were listed.
    var notFoundRows: [MissingAgent] { restartReport.map { $0.stillMissing(in: store.snapshot.agents) } ?? [] }

    /// The strip's words and how many agents it counts as missing; nil when there is nothing to say.
    func restartStrip(now: Date) -> (text: String, missing: Int)? {
        guard let r = restartReport, ReturnPolicy.shows(report: r, now: now, snapshot: store.snapshot.agents) else { return nil }
        let missing = r.stillMissing(in: store.snapshot.agents).count
        return (r.headline(stillMissing: missing), missing)
    }

    func dismissRestartReport() { restartReport = nil }

    // MARK: the ladder (L22)

    /// What the app already holds about each hop, never a request: the store's link and its last failure, the pane sessions and the stream verdict, and the load
    /// phase of the reader and organizer pages (a page that was never opened is "unchecked").
    func refreshLadder(now: Date = Date()) {
        let statuses = LadderInputs.all(link: store.link, failure: store.failure, primary: primary.state, secondary: secondary.state, verdict: streamVerdict,
                                        reader: readerHealth(), organizer: pageHealth(.organizer), fixture: config.fixture)
        let next = ladderTracker.update(statuses, now: now)
        if next != ladder { ladder = next }
    }

    private func pageHealth(_ kind: WebKind) -> PageHealth {
        guard let box = web.existingBox(kind) else { return .notOpened }
        switch box.phase {
        case .idle: return .notOpened
        case .loading: return .loading
        case .ready: return .ready
        case .failed(let why): return .failed(why)
        }
    }

    private func readerHealth() -> PageHealth {
        guard nativeReaderOn else { return pageHealth(.reader) }
        switch nativeReader.phase {
        case .idle: return .notOpened
        case .loading: return .loading
        case .ready, .missing: return .ready              // the reader answered; "missing" is only that it lists no conversation for this session
        case .failed: return nativeReader.readerFault.map { .failed($0) } ?? .ready
        }
    }
}
