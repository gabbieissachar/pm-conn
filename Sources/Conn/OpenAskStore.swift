// The open asks on the agent rows: where they come from and how often Conn looks.
//
// The transcript reader answers `GET /api/transcript-reader/open-asks` (ConnCore/OpenAsks.swift has the shape). The route needs
// the reader's per-start token, which only the reader page itself holds, so a live Conn asks from inside its Reader web view
// (WebBox.fetchOpenAsks); a test launch reads a file or another address instead. Conn asks every 5 seconds, the same beat as the
// footprint line, only while the window is on screen and the app is in use; coming back to the app asks at once. One question is
// in flight at a time and it is cut off after 4 seconds, so a slow reader never queues work. The reader does the parsing on its
// side, so the poll is one small answer, not a page.
//
// If the reader is down or has no such endpoint (an older reader answers 404), the rows show no asks and nothing else
// changes. One failed answer is forgiven (the rows keep what they had for one more beat), so a reader restart or a slow
// answer does not make the rows jump twice.
//
// The captain's choice to see asks older than 24 hours lives here too (it is not remembered across launches: the list is
// meant to start on what is fresh).
//
// So does the read state: an ask the captain clicked (or marked) is read, hidden from the list and not counted until it is marked
// unread again ("show N read" brings the read ones back, muted). It is Conn's own record, kept in the app's preferences by
// `OpenAsk.readKey` (the pane and the asking turn), so a new ask on the same pane shows as unread.
//
// The asks of other machines (slice H5, README "Machines"): the reader node's `peer-asks.json` (ConnCore/PeerAsks.swift) is a file, read on each beat (a few kilobytes, nothing awaited) while the
// fleet has a machine besides the first. It is kept apart from the reader's answer, so one going quiet never clears the other, and it is joined to the rows by (machine, Herdr session, pane).
// A file the node stopped writing (older than 30 seconds) or one that is missing is "no asks" for the other machines. A mark on one of their asks stays in Conn (the node's own marks are not read or written here).
//
// The reader store's feed (S2b, behind a flag that is off: `CONN_ASKS_FROM_STORE=1` or the preference `conn.asks.fromStore`): the store's ingest daemon writes
// `open-asks.json` with each live pane's open asks, derived from the stored turns within its ingest lag, so Conn reads a file (every second: a stat-sized read, no
// token, no reader page, and none of the 86 MB page loaded in the background to hold the token). While that feed is fresh it is the answer. A feed older than 30 seconds
// (the daemon stopped, or its ingest did) or a missing file is not: Conn asks the reader's old route as before, but only of a reader page that is already loaded: it never loads
// the 86 MB page for the fallback (a daemon restart or a wake from sleep makes the feed stale for a beat, and the page would stay loaded after the feed is fresh again). With the flag on the read state is the store's too:
// a click is applied here at once and dropped into the store's `marks-spool/` folder, the feed carries it back and the phone reads the same state (ConnCore/StoreAsks.swift).
// The preferences keep a copy of the read state, so it is there while the store is not.
import SwiftUI
import ConnCore

@MainActor
final class OpenAskStore: ObservableObject {
    @Published private(set) var asks: OpenAsks = .none
    /// "show N older" is on: asks over 24 hours are listed too.
    @Published var showOlder = false
    /// "show N read" is on: asks already read are listed too, muted.
    @Published var showRead = false
    /// The asks marked read (see `OpenAsk.readKey`); persisted when `defaults` was given.
    @Published private(set) var read: AskReadState
    private let defaults: UserDefaults?
    private let readKey: String
    /// When the asks were last judged against the clock. A beat moves it on even when the asks did not change, so the 24 hour
    /// fold and the ages follow the clock.
    @Published private(set) var now = Date()

    /// One question to the reader: the feed, or nil for no good answer. nil source: nothing to ask (no polling).
    typealias Source = @MainActor @Sendable () async -> OpenAsksFeed?
    private let source: Source?

    /// The store's feed file and mark spool, and the reader's old route to fall back to (the flag of S2b). nil: the flag is off.
    struct StoreFeed {
        var feedURL: URL
        var spoolURL: URL
        var fallback: Source
    }
    private let storeFeed: StoreFeed?
    /// Whether the last answer was the store's (true), the old route's (false), or the flag is off (nil).
    private(set) var usingStore: Bool?
    private(set) var storeAnswers = 0
    private(set) var fallbackAnswers = 0
    private var ledger = AskMarkLedger()
    private var migrated = false
    private var state: OpenAsksState
    private var timer: Timer?
    private var inFlight = false
    private(set) var polls = 0
    private(set) var lastAnswerGood: Bool?

    /// `herdrSession` is the Herdr session name Conn is attached to: an ask for another one is not ours.
    init(source: Source?, herdrSession: String? = nil, rebaseToNow: Bool = false, defaults: UserDefaults? = nil, readKey: String = "conn.asks.read") {
        self.source = source
        self.storeFeed = nil
        self.defaults = defaults
        self.readKey = readKey
        var saved = AskReadState(marked: (defaults?.dictionary(forKey: readKey) as? [String: Double]) ?? [:])
        saved.prune(now: Date())
        read = saved
        state = OpenAsksState(rebaseToNow: rebaseToNow, herdrSession: herdrSession)
    }

    /// The store's feed while it is fresh, else the reader's old route (`StoreFeed.fallback`): the flag of S2b.
    init(storeFeed: StoreFeed, herdrSession: String? = nil, defaults: UserDefaults? = nil, readKey: String = "conn.asks.read") {
        self.storeFeed = storeFeed
        self.source = nil
        self.defaults = defaults
        self.readKey = readKey
        self.migrated = defaults?.bool(forKey: readKey + ".stored") ?? false
        var saved = AskReadState(marked: (defaults?.dictionary(forKey: readKey) as? [String: Double]) ?? [:])
        saved.prune(now: Date())
        read = saved
        state = OpenAsksState(rebaseToNow: false, herdrSession: herdrSession)
    }

    /// Ask an address (an `http` one, or a `file:` one): what a test launch and `CONN_OPEN_ASKS_URL` use.
    convenience init(url: URL?, herdrSession: String? = nil, rebaseToNow: Bool = false, defaults: UserDefaults? = nil, readKey: String = "conn.asks.read") {
        self.init(source: url.map { u in { await OpenAsksSource.fetch(u) } }, herdrSession: herdrSession, rebaseToNow: rebaseToNow, defaults: defaults, readKey: readKey)
    }

    /// Ask now and then every `interval` seconds. `active` says whether anyone is looking (window visible, app in use).
    func start(interval: TimeInterval? = nil, active: @escaping @MainActor () -> Bool) {
        timer?.invalidate()
        guard source != nil || storeFeed != nil else { return }
        refresh()
        // A file is read every second (a few kilobytes: the daemon writes within its ingest lag, and an ask should show within seconds of the log write); the reader's route, every 5.
        timer = Timer.scheduledTimer(withTimeInterval: interval ?? (storeFeed != nil ? 1 : 5), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self = self, active() { self.refresh() } }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    /// Conn moved to another Herdr session: an ask for the old one is not ours, and the next answer is judged for the new one. The asks go now and come back with the next answer.
    func setHerdrSession(_ name: String?) {
        state.switchSession(to: name)
        publish()
        refresh()
    }

    /// The peer feed's file and the Herdr session Conn shows of each machine other than the first (nil: the fleet is one machine, or the launch reads no peer file).
    private var peerFeedURL: URL?

    /// Read the other machines' asks from `url`, joined by `sessions` (the Herdr session of each machine other than the first). An empty `sessions` reads nothing and leaves no far ask.
    func setPeer(url: URL?, sessions: [MachineID: String]) {
        peerFeedURL = sessions.isEmpty ? nil : url
        state.peerSessions = sessions
        if peerFeedURL == nil { state.applyPeer(nil, at: Date()) }
        publish()
        refreshPeer()
    }

    /// One read of the peer file: its asks while it is fresh (a fixture launch's file describes one moment, so its times are moved to now), else none.
    private func refreshPeer() {
        guard let url = peerFeedURL else { return }
        let moment = Date()
        state.applyPeer(PeerAsksFeed.answer(found: readPeerFile(url), now: moment, rebase: state.rebaseToNow), at: moment)
        publish()
    }

    /// The file's parsed feed. An unchanged file (same size and modification time) is not read and parsed again: a beat then costs one stat.
    private var peerStamp: (size: Int, modified: Date)?
    private var peerParsed: PeerAsksFeed?
    private func readPeerFile(_ url: URL) -> PeerAsksFeed? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]), let size = values.fileSize, let modified = values.contentModificationDate else {
            peerStamp = nil; peerParsed = nil
            return nil
        }
        if let stamp = peerStamp, stamp.size == size, stamp.modified == modified { return peerParsed }
        peerParsed = OpenAsksSource.fetchPeer(url)
        peerStamp = (size, modified)
        return peerParsed
    }

    private func publish() {
        now = state.now
        let all = state.asks
        if all != asks { asks = all }
    }

    /// A check holds the polling still while it feeds the store answers by hand (`apply`): a poll that lands in between would put the fixture's asks back and make the step depend on the clock.
    /// That holds for a poll already on its way when the check paused too: its answer is dropped.
    var pollingPaused = false

    func refresh() {
        guard !pollingPaused else { return }
        refreshPeer()
        guard !inFlight else { return }
        if let store = storeFeed { refreshFromStore(store); return }
        guard let source = source else { return }
        inFlight = true
        polls += 1
        Task { [weak self] in
            let feed = await Self.withTimeout(4, source)
            guard let self = self else { return }
            self.inFlight = false
            guard !self.pollingPaused else { return }
            self.apply(feed)
        }
    }

    /// One beat with the flag on: the store's feed when it is fresh (read at once, nothing awaited), else the reader's old route.
    private func refreshFromStore(_ store: StoreFeed) {
        polls += 1
        let moment = Date()
        if let found = OpenAsksSource.fetchStore(store.feedURL), found.isFresh(now: moment) {
            usingStore = true
            storeAnswers += 1
            takeMarks(from: found, now: moment, store: store)
            apply(found.feed, at: moment)
            return
        }
        usingStore = false
        fallbackAnswers += 1
        inFlight = true
        Task { [weak self] in
            let feed = await Self.withTimeout(4, store.fallback)
            guard let self = self else { return }
            self.inFlight = false
            guard !self.pollingPaused else { return }
            self.apply(feed)
        }
    }

    /// The read state the store's marks say (ConnCore `AskReadState.merged`), and, once, the reads Conn made before it took its read state from the store.
    private func takeMarks(from found: StoreAsksFeed, now: Date, store: StoreFeed) {
        ledger.settle(with: found.marks, now: now)
        let next = read.merged(with: found.marks, pending: ledger.pending, now: now)
        if !migrated {
            migrated = true
            defaults?.set(true, forKey: readKey + ".stored")
            // A mark on another machine's ask stays in Conn: the store's spool holds this Mac's own marks only.
            for mark in next.marksMissing(from: found.marks) where !OpenAsk.isFarKey(mark.key) { _ = try? StoreMarkSpool.write(mark, to: store.spoolURL) }
        }
        setRead(next)
    }

    /// A click or a mark, told to the store (the flag on): remembered until the feed carries it back, and dropped into the spool for the daemon.
    private func tell(_ ask: OpenAsk, read isRead: Bool, at date: Date) {
        guard let store = storeFeed, ask.machine == .local else { return }
        let mark = AskMark(key: ask.readKey, isRead: isRead, at: date)
        ledger.record(mark)
        _ = try? StoreMarkSpool.write(mark, to: store.spoolURL)
    }

    /// The source's answer, or nil if it has not come in `seconds` (a page that is reloading may never answer its script).
    private static func withTimeout(_ seconds: Double, _ source: @escaping Source) async -> OpenAsksFeed? {
        await withTaskGroup(of: OpenAsksFeed?.self) { group in
            group.addTask { await source() }
            group.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Take one answer (nil for no good answer). Also the entry point for a check.
    func apply(_ feed: OpenAsksFeed?, at date: Date = Date()) {
        lastAnswerGood = feed != nil
        state.apply(feed, at: date)
        publish()
    }

    /// The asks that pass the 24 hour fold, read or not: what a conversation is looked up by (the reader's id for a pane's conversation).
    func listed(now: Date? = nil) -> [AgentRef: OpenAsk] { asks.visible(showOlder: showOlder, now: now ?? self.now) }

    /// The unread asks the sidebar counts and orders by.
    func visible(now: Date? = nil) -> [AgentRef: OpenAsk] { listed(now: now).filter { !read.isRead($0.value) } }

    /// The asks the rows show: the unread ones, and the read ones too while "show N read" is on.
    func shown(now: Date? = nil) -> [AgentRef: OpenAsk] { showRead ? listed(now: now) : visible(now: now) }

    func isRead(_ ask: OpenAsk) -> Bool { read.isRead(ask) }

    /// A click on the ask, or "Mark as Read": gone from the list (unless "show read" is on) and not counted.
    func markRead(_ ask: OpenAsk, at date: Date = Date()) { var r = read; r.markRead(ask, at: date); setRead(r); tell(ask, read: true, at: date) }
    func markUnread(_ ask: OpenAsk) { var r = read; r.markUnread(ask); setRead(r); tell(ask, read: false, at: Date()) }
    /// For a check: forget every read mark.
    func clearRead() { var r = read; r.clear(); setRead(r) }

    private func setRead(_ r: AskReadState) {
        guard r != read else { return }
        read = r
        defaults?.set(r.marked, forKey: readKey)
    }

    /// Asks over 24 hours old that are still unread and live (behind "show N older").
    func olderCount(among agents: [Agent]) -> Int { asks.olderCount(among: agents, now: now, read: read) }
    /// Read asks that are live and not folded as older (behind "show N read").
    func readCount(among agents: [Agent]) -> Int { asks.readCount(among: agents, showOlder: showOlder, now: now, read: read) }
}
