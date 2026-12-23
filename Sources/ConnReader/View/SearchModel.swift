// The search panel's state and rules (slice Q5 part B, decision E15), ported from the page's `look` (`template.html` near 3780 to 4190): one search of this conversation for each
// conversation, one search of all conversations that stays on across them, the filters, the list, the current match, stepping, and what the search opened in the text.
// The matching is `Text/FindRules.swift`, run off the main thread over the conversations the reader has loaded; the marks in the text and the way to a match are the host's
// (`ReaderModel+Search.swift`), so this file holds no view and no text. Foundation, SwiftUI and Combine: macOS and iOS.
import SwiftUI
import Combine

public enum SearchScope: Equatable, Sendable { case here, all }

/// A fold the search opened to show a match, so that closing the search folds it back (`look.opened`).
struct OpenedFold: Equatable, Sendable {
    var conv: String
    var uid: String
    var key: String
}

/// What the search keeps for a conversation that is not on screen (`look.own`).
struct ParkedSearch: Equatable {
    var query: String
    var who: FindWho
    var list: Bool
    var current: String?
    var opened: [OpenedFold]
}

/// Where the reader is in the conversation on screen: the turn at the top, or the end.
struct SearchReading: Equatable {
    var turn: Int
    var bottom: Bool
}

/// What the search needs of the reader around it. The reader implements it (`ReaderModel+Search.swift`); a test gives its own.
@MainActor protocol SearchHost: AnyObject {
    /// The id of the conversation on screen, nil when there is none.
    var searchConversation: String? { get }
    /// Only the newest turns are in the text: the search waits for the rest (it looks in every turn).
    var searchPartial: Bool { get }
    var searchReading: SearchReading { get }
    /// How many conversations the reader lists, and the name the list gives one.
    var searchListed: Int { get }
    func searchName(of conversation: String) -> String
    /// Whether two ids are one conversation (a /clear gives it a new id and keeps the old ones in its entry's `ids`).
    func searchSame(_ a: String, _ b: String) -> Bool
    func searchIsPinned(_ key: String) -> Bool
    /// Runs when the conversation on screen has every turn.
    func searchWhenWhole(_ run: @escaping () -> Void)
    /// Take the match to the screen: its conversation, its turn opened where it hides, the marks, the scroll.
    func searchShow(_ hit: FindHit)
    /// The hits, the current match or the words changed: draw the marks again.
    func searchMarksChanged()
    /// The search closed: what it opened folds back and the marks go.
    func searchClosed(opened: [OpenedFold])
    /// The search came on or went (the header folds while it is on).
    func searchOpenChanged(_ open: Bool)
}

@MainActor public final class SearchModel: ObservableObject {
    /// How many conversations are kept for All conversations: the ones opened most recently.
    public static let maxLoaded = 20
    /// A bound on the folded text kept, in UTF-16 units (about 100 MB).
    static let maxWeight = 50_000_000
    /// How long the refusal of All conversations stays, and how long typing waits before it searches.
    var sayDelay: Double = 7
    var typeDelay: Double = 0.12

    @Published public private(set) var isOpen = false
    /// The words in the box. A change typed in the box searches a moment later; `set(query:)` sets it without.
    @Published public var query = "" { didSet { if query != oldValue && !quiet { typedSoon() } } }
    @Published public private(set) var scope: SearchScope = .here
    @Published private(set) var who: FindWho = .any
    @Published public private(set) var listShown = false
    /// The key of the match being read.
    @Published public private(set) var current: String?
    @Published private(set) var hits: [FindHit] = []
    @Published public private(set) var say = ""
    /// Bumps when the box should take the keyboard and select its words.
    @Published public private(set) var focusTick = 0
    /// Bumps whenever what the marks and the list read changed.
    @Published public private(set) var revision = 0
    /// How many conversations are loaded (for the note), and whether a search is running.
    @Published public private(set) var loaded = 0
    @Published public private(set) var searching = false

    /// The box has the keyboard (the panel says so): Cmd+F then falls through to the Mac's own find.
    var boxHasFocus = false
    /// What the host keeps for the marks: where each part sits in its turn's text, which drawing is the latest, and what the last drawing did.
    var spans: [String: SearchSpans] = [:]
    var markGeneration = 0
    /// Counts the matches gone to and the searches ended, so that a way to a match that still waits for its conversation can tell it was replaced.
    var pick = 0
    /// How many seconds a way to a match watches for its conversation before it waits for the text instead (a test shortens it).
    var showPatience: Double = 20
    var lastMarks = SearchMarkReport()
    /// The match the window is to go to once its marks are drawn (a fold that opens on the way redraws more than once; the last paint takes it).
    var pendingScroll: FindHit?
    /// The box takes the keyboard when it appears (a search that was just opened), not when a parked search comes back.
    var focusRequested = false

    private(set) var terms: [String] = []
    /// The conversation a search of this conversation belongs to (the id it had when the search was opened).
    private(set) var conv: String?
    private(set) var opened: [OpenedFold] = []
    private(set) var own: [String: ParkedSearch] = [:]
    /// Everything a search holds open now, the open one's and the parked ones': what folds back when its search closes.
    var heldOpen: [OpenedFold] { opened + own.values.flatMap(\.opened) }
    /// The id a conversation's own search waits under: the one asked for, or one it had before a /clear (the page's `owns`).
    func parkedID(_ id: String) -> String? { own[id] != nil ? id : own.keys.sorted().first { host?.searchSame($0, id) == true } }
    private(set) var known: [String: FindConversation] = [:]
    private(set) var order: [String] = []
    weak var host: SearchHost?

    private var quiet = false
    private var typeTask: Task<Void, Never>?
    private var sayTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var generation = 0
    private var learning: [String: Int] = [:]
    /// The newest turns of each loaded conversation, made into parts only when a search needs them; and which conversations' parts are older than that.
    private(set) var latest: [String: [Turn]] = [:]
    /// How many conversations were made into parts (for a test of what is left as it is).
    private(set) var builds = 0
    /// The way to a match a search asked for while the parts it needs were being made.
    private var deferred: (pick: Bool, reveal: Bool)?
    private var stale: Set<String> = []
    private var stamps: [String: UInt64] = [:]
    /// Enter pressed while the typing had not settled: the step goes after the search it waited for.
    private var stepAfter: Int?

    public init() {}

    // MARK: What the panel reads

    var parsed: (terms: [String], ok: Bool) { FindRules.parse(query) }
    var currentHit: FindHit? { current.flatMap { key in hits.first { $0.key == key } } }
    public var canStep: Bool { !hits.isEmpty }

    /// "3 of 12" once a match is current, "12 messages" before, "No matches" for none, nothing for words that are not a search yet.
    public var count: String {
        guard parsed.ok else { return "" }
        let n = hits.count
        if n == 0 { return SearchLook.noMatches }
        if let at = hits.firstIndex(where: { $0.key == current }) { return "\(at + 1) of \(n)" }
        return SearchLook.plural(n, "message")
    }

    /// The count's tooltip: how many occurrences.
    public var countHelp: String {
        guard !hits.isEmpty else { return "" }
        return "\(SearchLook.plural(hits.count, "message")) with \(SearchLook.plural(hits.reduce(0) { $0 + $1.count }, "occurrence")). Each message counts once; every occurrence in it is marked."
    }

    /// The line under the row: the refusal, "Type at least two characters.", or what All conversations looks in.
    public var note: String {
        if !say.isEmpty { return say }
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !parsed.ok { return SearchLook.tooShort }
        guard scope == .all else { return "" }
        return SearchLook.note(loaded: loaded, listed: max(host?.searchListed ?? 0, 0))
    }

    /// All conversations cannot be on while this conversation has a search of its own: the chip stays pressable, to say why.
    public var allChipHelp: String { scope == .here ? SearchLook.allChipOffHelp : SearchLook.allChipHelp }
    public var allChipOff: Bool { scope == .here }

    /// The rows of the list: grouped by conversation across all of them, the first `listRows` only.
    struct ListRow: Identifiable, Equatable {
        var id: String
        var hit: FindHit
        /// The conversation's name and how many matches it has, on the row that opens its group.
        var group: (name: String, count: Int)?
        static func == (a: ListRow, b: ListRow) -> Bool { a.id == b.id && a.hit == b.hit && a.group?.name == b.group?.name && a.group?.count == b.group?.count }
    }

    var listRows: [ListRow] {
        var sizes: [String: Int] = [:]
        for h in hits { sizes[h.conv, default: 0] += 1 }
        var out: [ListRow] = []
        var conv: String?
        for h in hits.prefix(SearchLook.listRows) {
            var group: (String, Int)?
            if scope == .all && h.conv != conv { conv = h.conv; group = (host?.searchName(of: h.conv) ?? "Conversation", sizes[h.conv] ?? 0) }
            out.append(ListRow(id: "\(h.conv):\(h.key)", hit: h, group: group))
        }
        return out
    }

    var hasMore: Bool { hits.count > SearchLook.listRows }

    func isPinned(_ h: FindHit) -> Bool { host?.searchIsPinned(h.key) ?? false }

    /// The words around a match for a list row.
    func snippet(_ h: FindHit) -> FindRules.Snippet? {
        guard let c = known[h.conv], let f = c.field(h.key) else { return nil }
        return FindRules.snippet(f, in: c.turns[f.index], terms: FindRules.units(terms))
    }

    // MARK: Opening and closing

    /// The page's `openSearch`: `/` and Cmd+F open this conversation's search, Shift+Cmd+F all conversations'.
    public func open(_ requested: SearchScope? = nil) {
        guard let host, host.searchConversation != nil else { return }
        // It looks in every turn's words: the rest of the conversation first.
        if host.searchPartial { host.searchWhenWhole { [weak self] in self?.open(requested) }; return }
        if requested == .all && isOpen && scope == .here { sayAllOff(); return }
        let wanted = requested ?? scope
        if wanted == .here && !(isOpen && scope == .here) { startHere() }
        else if wanted == .all && !(isOpen && scope == .all) { scope = .all; conv = nil; current = nil; listShown = true; say = "" }
        let was = isOpen
        isOpen = true
        if !was { host.searchOpenChanged(true) }
        focusRequested = true
        focusTick += 1
        refresh(pick: true)
    }

    public func close() {
        guard isOpen else { return }
        let was = opened
        end()
        host?.searchClosed(opened: was)
        host?.searchOpenChanged(false)
    }

    /// The search is over (`endSearch`): the words stay in the box, everything else goes.
    private func end() {
        typeTask?.cancel(); typeTask = nil; searchTask?.cancel(); sayTask?.cancel()
        generation += 1
        pick += 1
        searching = false; stepAfter = nil; pendingScroll = nil; spans = [:]; deferred = nil
        opened = []
        isOpen = false; listShown = false; hits = []; terms = []; current = nil; conv = nil; say = ""
        revision += 1
    }

    /// Cmd+F with the search already open: the box takes the keyboard and selects its words.
    func focusBox() { focusRequested = true; focusTick += 1 }

    private func startHere() {
        scope = .here; conv = host?.searchConversation; current = nil; listShown = false; say = ""
    }

    /// The refusal of All conversations while this conversation has a search of its own, said in the row for a few seconds.
    private func sayAllOff() {
        say = SearchLook.allOff
        sayTask?.cancel()
        let delay = sayDelay
        sayTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.say = ""
        }
        focusRequested = true
        focusTick += 1
    }

    // MARK: The chips and buttons

    public func press(scope s: SearchScope) {
        guard s != scope else { return }
        if s == .all { sayAllOff(); return }
        startHere()
        refresh(pick: true, reveal: true)
    }

    func set(who w: FindWho) {
        who = w
        refresh(pick: true, reveal: true)
    }

    public func toggleList() {
        listShown.toggle()
        revision += 1
    }

    /// Sets the words without searching (a search that comes back).
    func set(query q: String) {
        quiet = true; query = q; quiet = false
    }

    // MARK: Typing and stepping

    private func typedSoon() {
        typeTask?.cancel()
        let delay = typeDelay
        typeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.typed()
        }
    }

    /// The words settled: the search runs (`typed`).
    func typed() {
        typeTask?.cancel(); typeTask = nil
        say = ""
        if scope == .all { current = nil; listShown = true }
        refresh(pick: true, reveal: true)
    }

    /// Enter and Shift+Enter in the box: no waiting for the typing to settle.
    public func submit(backwards: Bool = false) {
        // The words are searched first (the page searches at once); the step goes to the new matches.
        if typeTask != nil { stepAfter = backwards ? -1 : 1; typed(); return }
        step(backwards ? -1 : 1)
    }

    /// The first match at or after the turn being read (before it, going back), else the end the search came from.
    func nearest(_ hs: [FindHit], dir: Int = 0) -> FindHit? {
        guard !hs.isEmpty else { return nil }
        let r = host?.searchReading ?? SearchReading(turn: 0, bottom: true)
        let at = r.bottom ? Int.max : r.turn
        if dir < 0 { return hs.last { $0.index <= at } ?? hs.last }
        return hs.first { $0.index >= at } ?? (dir > 0 ? hs.first : hs.last)
    }

    public func step(_ dir: Int) {
        let n = hits.count
        guard n > 0 else { return }
        if let at = hits.firstIndex(where: { $0.key == current }) { choose(hits[(at + dir + n) % n]) }
        else if scope == .here { if let h = nearest(hits, dir: dir) { choose(h) } }
        else { choose(dir > 0 ? hits[0] : hits[n - 1]) }
    }

    /// A row picked, or an arrow pressed: the list closes and the match shows under the search row.
    func choose(_ hit: FindHit) {
        current = hit.key; listShown = false
        revision += 1
        host?.searchShow(hit)
    }

    /// An opened fold is recorded for closing (the host calls this when the search opened one).
    func noteOpened(_ f: OpenedFold) {
        if !opened.contains(f) { opened.append(f) }
    }

    // MARK: Running the search

    /// The query again over what is loaded, keeping the current match by its key. `pick`: take the match nearest the place being read when there is none; `reveal`: go to
    /// it (the search of this conversation does, as find in a page does, when typing; a rebuild never moves the page).
    func refresh(pick: Bool = false, reveal: Bool = false) {
        guard isOpen else { return }
        let p = parsed
        terms = p.ok ? p.terms : []
        // The parts of a conversation are made when a search first needs them (or needs them again): the way to a match in this conversation waits for them. A search of
        // all conversations lists what is made so far and grows as the rest is (each conversation made searches again).
        let wanted: [String] = scope == .all ? order : (conv.map { [$0] } ?? [])
        let missing = wanted.filter { latest[$0] != nil && (known[$0] == nil || stale.contains($0)) }
        if !terms.isEmpty && !missing.isEmpty {
            deferred = (pick || (deferred?.pick ?? false), reveal || (deferred?.reveal ?? false))
            for id in missing where learning[id] == nil { build(id) }
            if scope == .here { return }
        }
        var pick = pick, reveal = reveal
        if let d = deferred { pick = pick || d.pick; reveal = reveal || d.reveal; deferred = nil }
        let t = FindRules.units(terms), w = who
        let convs: [FindConversation] = scope == .all ? order.compactMap { known[$0] } : (conv.flatMap { known[$0] }.map { [$0] } ?? [])
        generation += 1
        let gen = generation
        searchTask?.cancel()
        if t.isEmpty { finish([], pick: pick, reveal: reveal); return }
        searching = true
        let all = scope == .all
        searchTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> [FindHit] in
                all ? FindRules.search(convs, terms: t, who: w) : (convs.first.map { FindRules.search($0, terms: t, who: w) } ?? [])
            }.value
            guard !Task.isCancelled, let self, gen == self.generation else { return }
            self.finish(result, pick: pick, reveal: reveal)
        }
    }

    private func finish(_ result: [FindHit], pick: Bool, reveal: Bool) {
        searching = false
        var cur = result.first { $0.key == current }
        if cur == nil && pick && scope == .here && !result.isEmpty { cur = nearest(result) }
        hits = result
        current = cur?.key
        revision += 1
        if reveal, let cur, scope == .here { host?.searchShow(cur) } else { host?.searchMarksChanged() }
        if let d = stepAfter { stepAfter = nil; step(d) }
    }

    /// Waits for a search that is running (for a test and for a check).
    func settled() async {
        var n = 0
        while (searching || typeTask != nil || !learning.isEmpty) && n < 2000 { try? await Task.sleep(nanoseconds: 5_000_000); n += 1 }
    }

    // MARK: What is loaded

    /// A stamp of what the parts are made from: every turn's hash (the text and the marks it is built from) and what a doorbell delivered. The page's signature has the entry's
    /// stamp in it; a turn whose step failed later has the same sizes and another hash.
    nonisolated static func stamp(_ turns: [Turn]) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for t in turns {
            h = (h ^ t.hash) &* 0x100000001b3
            for d in t.delivered { h = (h ^ UInt64(d.utf16.count)) &* 0x100000001b3 }
            if t.isRepeat { h = (h ^ 1) &* 0x100000001b3 }
        }
        return h
    }

    /// A conversation whose every turn is in hand: kept for All conversations. Its parts are made (off the main thread) when the search is open and looks in it, and otherwise
    /// when the search next opens, so a reader that never searches does not rebuild every conversation at each live update; one that is the same as the one kept is left as it is.
    func learn(conversation id: String, turns: [Turn]) {
        latest[id] = turns
        touch(id)
        if isOpen && (scope == .all || conv == id) { build(id) } else { stale.insert(id) }
        pruneLoaded(keeping: id)
    }

    /// Makes the parts of a conversation from the newest turns learned of it.
    private func build(_ id: String) {
        guard let turns = latest[id] else { return }
        stale.remove(id)
        let n = (learning[id] ?? 0) + 1
        learning[id] = n
        let old: UInt64? = known[id] != nil ? stamps[id] : nil
        Task { [weak self] in
            let made = await Task.detached(priority: .utility) { () -> (FindConversation, UInt64)? in
                let stamp = SearchModel.stamp(turns)
                if let old, old == stamp { return nil }
                return (FindConversation(id: id, turns: turns.map(FindTurn.init)), stamp)
            }.value
            guard let self, self.learning[id] == n else { return }
            self.learning[id] = nil
            if let (c, stamp) = made { self.builds += 1; self.stamps[id] = stamp; self.install(c) } else if self.isOpen && (self.scope == .all || self.conv == id) { self.refresh() }
        }
    }

    /// Puts a conversation among the loaded ones.
    func install(_ c: FindConversation) {
        known[c.id] = c
        touch(c.id)
        pruneLoaded(keeping: c.id)
        if isOpen && (scope == .all || conv == c.id) { refresh() }
    }

    /// Keeps the conversations opened most recently, and a bound on the text held (the parts and the turns they were made from).
    private func pruneLoaded(keeping id: String) {
        var weight = known.values.reduce(0) { $0 + $1.weight } + latest.values.reduce(0) { $0 + Self.textWeight($1) }
        while (order.count > Self.maxLoaded || weight > Self.maxWeight), let oldest = order.last(where: { $0 != id && $0 != host?.searchConversation }) {
            order.removeAll { $0 == oldest }
            weight -= (known[oldest]?.weight ?? 0) + (latest[oldest].map { Self.textWeight($0) } ?? 0)
            known[oldest] = nil; latest[oldest] = nil; stale.remove(oldest); stamps[oldest] = nil; own[oldest] = nil
        }
        if loaded != order.count { loaded = order.count }
    }

    /// The units of text a conversation's turns hold.
    private static func textWeight(_ turns: [Turn]) -> Int {
        var n = 0
        for t in turns { n += t.reply.utf16.count + t.message.utf16.count }
        return n
    }

    private func touch(_ id: String) {
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
        if loaded != order.count { loaded = order.count }
    }

    /// The conversation on screen changed (the page's `followSearchSession`): a search of the one that was on screen waits there, with its words; the one now on screen
    /// shows its own search if it has one, which takes the screen from a search of all conversations. A search of all conversations stays on. A /clear gives the conversation
    /// a new id: the search stays with it, and the parts kept under the old id go.
    func conversationChanged(to id: String?) {
        if isOpen && scope == .here, let old = conv, let id, old != id, host?.searchSame(old, id) == true {
            conv = id
            known[old] = nil; latest[old] = nil; stale.remove(old); stamps[old] = nil; order.removeAll { $0 == old }
            loaded = order.count
            return
        }
        if isOpen && scope == .here && conv != id {
            if let c = conv { own[c] = ParkedSearch(query: query, who: who, list: listShown, current: current, opened: opened) }
            typeTask?.cancel(); typeTask = nil; searchTask?.cancel(); generation += 1; searching = false; stepAfter = nil; pendingScroll = nil; spans = [:]
            opened = []; isOpen = false; listShown = false; hits = []; terms = []; current = nil; conv = nil; say = ""
            revision += 1
            host?.searchClosed(opened: [])
            host?.searchOpenChanged(false)
        }
        if let id, let key = parkedID(id), let r = own[key], !(isOpen && scope == .here) {
            own[key] = nil
            let was = isOpen
            // (It replaces a search of all conversations: what that one opened folds back with this one.)
            for f in r.opened where !opened.contains(f) { opened.append(f) }
            scope = .here; conv = id; who = r.who; listShown = r.list; current = r.current; hits = []; say = ""
            set(query: r.query)
            isOpen = true
            if !was { host?.searchOpenChanged(true) }
            refresh()
        }
    }

    /// The reader let go of everything (a Watch column closed).
    func reset() {
        typeTask?.cancel(); typeTask = nil; searchTask?.cancel(); sayTask?.cancel()
        generation += 1
        isOpen = false; searching = false; hits = []; terms = []; current = nil; conv = nil; opened = []; listShown = false; say = ""
        own = [:]; known = [:]; order = []; learning = [:]; latest = [:]; stale = []; stamps = [:]; spans = [:]; stepAfter = nil; pendingScroll = nil; deferred = nil; loaded = 0
        revision += 1
    }
}

extension FindTurn {
    /// A turn as the search reads it. A turn whose object kept no source is yours, as the text draws it.
    init(_ t: Turn) {
        self.init(uid: t.uid, source: t.source.isEmpty ? "captain" : t.source, label: t.who, input: t.message, delivered: t.delivered, isRepeat: t.isRepeat, reply: t.reply, narration: t.notes,
                  steps: t.steps.map { FindStep(summary: $0.summary, path: $0.path, command: $0.command, failed: $0.failed) },
                  verdict: t.verdict, askState: t.askState.isEmpty ? nil : t.askState, at: t.at, replyAt: t.replyAt, folded: t.folded)
    }
}

extension FindConversation {
    func field(_ key: String) -> FindField? { fields.first { $0.key == key } }
}

/// What a check reads and does through the public surface (the check module sees none of the search's internal types): the words are the page's own ids.
extension SearchModel {
    public var hitKeys: [String] { hits.map(\.key) }
    public var hitConversations: [String] { hits.map(\.conv) }
    public var currentKey: String? { current }
    public var currentWho: String { who.rawValue }
    public var rowsListed: Int { listRows.count }
    public var groupsListed: [String] { listRows.compactMap { $0.group.map { "\($0.name) \($0.count)" } } }
    public var marksDrawn: Int { lastMarks.drawn }
    public var marksInTables: Int { lastMarks.inTables }
    public var marksOnRows: Int { lastMarks.rows }
    public var openedFoldKeys: [String] { opened.map { "\($0.uid):\($0.key)" } }
    public var searchTerms: [String] { terms }
    public var parkedConversations: [String] { own.keys.sorted() }
    /// Sets the words as typing does and searches now.
    public func type(_ words: String) { set(query: words); typed() }
    /// A filter chip by the page's id (`any`, `you`, `replies`, `needs`, `firstmate`, `tools`, `failed`); false for another word.
    @discardableResult public func choose(who id: String) -> Bool {
        guard let w = FindWho(rawValue: id) else { return false }
        set(who: w); return true
    }
    /// Picks the `n`th match of the list (0-based), as a click on its row does.
    public func chooseHit(at n: Int) { if hits.indices.contains(n) { choose(hits[n]) } }
    public func waitUntilSettled() async { await settled() }
    /// The words of the nth row of the list, with the ellipses of a cut end.
    public func listRowText(at n: Int) -> String? {
        guard listRows.indices.contains(n), let sn = snippet(listRows[n].hit) else { return nil }
        return (sn.cutBefore ? "\u{2026} " : "") + sn.pieces.map(\.text).joined() + (sn.cutAfter ? " \u{2026}" : "")
    }
}
