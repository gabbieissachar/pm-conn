// The reader's side of the search (slice Q5 part B): the conversation the search is for, the way to a match (its conversation shown, the folds that hide it opened, the marks drawn,
// the window scrolled), what the search opened folding back when it closes, and the conversations the search may look in. The state and the rules are `SearchModel.swift`, the
// marks in the text `ReaderController+Search.swift`. Foundation, SwiftUI and Combine: macOS and iOS.
import SwiftUI
import Combine

/// A turn's part spans as they were made: kept while the turn and what is open in it stay the same.
struct SearchSpans {
    var hash: UInt64
    var open: Set<String>
    var spans: [PartSpan]
    var length: Int
}

extension ReaderModel: SearchHost {
    // MARK: What the search reads of the reader

    /// The conversation the search is for: the one on screen, not while the Documents view covers it (the page's search is the reader view's).
    var searchConversation: String? { documentsOpen ? nil : entry?.id }
    var searchPartial: Bool { entry != nil && phase == .ready && !whole }
    var searchListed: Int { conversations.count }

    var searchReading: SearchReading {
        if controller.followsEnd { return SearchReading(turn: 0, bottom: true) }
        guard let a = controller.anchor(), let i = controller.uids.lastIndex(of: a.uid) else { return SearchReading(turn: 0, bottom: false) }
        return SearchReading(turn: i, bottom: false)
    }

    func searchName(of conversation: String) -> String {
        guard let e = conversations.first(where: { $0.id == conversation }) else { return "Conversation" }
        let name = e.pane ?? String(e.id.prefix(8))
        return e.machine.map { "\(FarRules.label(of: $0, in: machines)) \u{00B7} \(name)" } ?? name
    }

    func searchIsPinned(_ key: String) -> Bool { marks.store.isPinned(key) }

    func searchSame(_ a: String, _ b: String) -> Bool {
        a == b || conversations.contains { $0.ids.contains(a) && ($0.id == b || $0.ids.contains(b)) } || (entry.map { $0.ids.contains(a) && ($0.id == b || $0.ids.contains(b)) } ?? false)
    }

    func searchWhenWhole(_ run: @escaping () -> Void) { runWhenWhole { run() } }

    func searchOpenChanged(_ open: Bool) {
        // The header folds (or comes back) and the text view's top moves: the window is put back where it was.
        let a = controller.followsEnd ? nil : controller.anchor()
        DispatchQueue.main.async { [weak self] in if let a { self?.controller.restore(a) } else if self?.controller.followsEnd == true { self?.controller.scrollToBottom() } }
    }

    // MARK: Wiring

    /// Called from `setUpSlices()`.
    func setUpSearch() {
        search.host = self
        controller.onTextEdited = { [weak self] in self?.searchTextEdited() }
    }

    /// The text changed under the marks (a fold opened, a live turn, another conversation): they are drawn again.
    private func searchTextEdited() {
        guard search.isOpen else { return }
        // The old marks sit at places the edit moved: they go now, and are drawn again. A text installed by `open` is the conversation's only a moment later
        // (`textConversation` is set after the install): the marks wait for it.
        controller.clearSearchMarks()
        Task { @MainActor [weak self] in self?.redrawSearchMarks() }
    }

    /// The part a key names, from the id of its turn: "<turn id>:<part>".
    static func searchTurnID(of hit: FindHit) -> String { String(hit.key.dropLast(hit.part.rawValue.count + 1)) }

    // MARK: The way to a match

    func searchShow(_ hit: FindHit) {
        search.pick += 1  // a way that still waits for its conversation is dropped
        guard let here = entry?.id else { return }
        if hit.conv == here { showHere(hit); return }
        // Another conversation: it is shown, and the way to the match is taken once its text is in. No turn is named, because a jump opens a closed run of wake-ups without noting
        // it, so the run would stay open after the search. (An id this conversation had before a /clear only goes to the turn.)
        let pick = search.pick
        let own = search.parkedID(hit.conv) != nil  // a search of its own comes back with that conversation, in place of the one that picked this match
        show(session: hit.conv, message: searchSame(hit.conv, here) ? Self.searchTurnID(of: hit) : nil)
        whenShown(hit.conv) { [weak self] in
            guard let self, self.search.pick == pick else { return }
            if own && self.search.scope == .here && self.search.current != hit.key { self.showTurn(of: hit, pick: pick) } else { self.showHere(hit) }
        }
    }

    /// The turn of a match picked from all conversations, in a conversation that came back with a search of its own: that search keeps its words and its marks, and the turn
    /// is shown with what hides the match open, as the page opens it.
    private func showTurn(of hit: FindHit, pick: Int) {
        let uid = Self.searchTurnID(of: hit)
        guard search.isOpen, search.pick == pick, entry?.id == hit.conv else { return }
        guard controller.uids.contains(uid), turn(uid) != nil else {
            if !whole { searchWhenWhole { [weak self] in self?.showTurn(of: hit, pick: pick) } }
            return
        }
        openFolds(hiding: hit.part, ofTurn: uid, in: hit.conv)
        _ = controller.scrollToTurn(uid: uid)
    }

    /// Runs `then` once the conversation is on screen with every turn (the page waits on `hosted.conversation`). After 20 seconds it runs on the newest turns when they are
    /// in, and waits for the rest where the match is not among them; with none in yet, it runs when the conversation is.
    private func whenShown(_ conv: String, then: @escaping () -> Void) {
        Task { [weak self] in
            for _ in 0..<Int((self?.search.showPatience ?? 0) * 20) {
                guard let self, self.search.isOpen else { return }
                if self.phase == .ready && self.whole && self.entry?.id == conv && self.textConversation == conv { then(); return }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard let self, self.search.isOpen, self.session == conv else { return }
            // (`whole` can still be the last conversation's here, so it is this conversation's text that is asked for.)
            if self.textConversation == conv { then() } else { self.searchWhenWhole(then) }
        }
    }

    private func showHere(_ hit: FindHit) {
        // Closed meanwhile, or another match picked.
        guard search.isOpen, search.current == hit.key, let conv = entry?.id, conv == hit.conv else { return }
        let uid = Self.searchTurnID(of: hit)
        guard controller.uids.contains(uid), turn(uid) != nil else {
            // Only the newest turns are in the text yet (a parked search came back): the match is there when the rest is.
            if !whole { searchWhenWhole { [weak self] in self?.showHere(hit) } } else { say("That match is no longer in the conversation.", long: false) }
            return
        }
        // The folds that open on the way redraw the marks more than once: the last paint takes the scroll (`pendingScroll`).
        search.pendingScroll = hit
        openFolds(hiding: hit.part, ofTurn: uid, in: conv)
        redrawSearchMarks(scrollTo: hit)
    }

    /// The page's `openAt` with clips: everything that hides the part is opened, in place, and noted so that closing the search folds it back: the closed run of wake-ups that
    /// holds the turn, the row of a folded wake-up (for any part of it), then the clips of the part (the cut of your own long message too).
    private func openFolds(hiding part: FindPart, ofTurn uid: String, in conv: String) {
        if let first = reveal(uid: uid) { search.noteOpened(OpenedFold(conv: conv, uid: first, key: "wakerun")) }
        if let t = turn(uid), RowForm.of(t, open: open[uid] ?? []) == .fold, !(open[uid] ?? []).contains("fold"), let index = controller.uids.lastIndex(of: uid) {
            toggle("fold", atTurn: index)
            search.noteOpened(OpenedFold(conv: conv, uid: uid, key: "fold"))
        }
        for _ in 0..<3 {
            guard let found = turn(uid), let index = controller.uids.lastIndex(of: uid) else { return }
            let have = open[uid] ?? []
            var keys: [String] = []
            for seg in FoldText.segments(turn: found, open: have) {
                let k = seg.anchorKey
                let mine: Bool
                switch part {
                case .input: mine = k == "message"
                case .reply: mine = k == "reply"
                case .notes: mine = k.hasPrefix("note:") || k == "earlier"
                case .steps: mine = k.hasPrefix("run:") || k == "earlier"
                }
                if mine { for key in seg.keys where !have.contains(key) && !keys.contains(key) { keys.append(key) } }
            }
            if keys.isEmpty { return }
            for key in keys where !(open[uid] ?? []).contains(key) {
                toggle(key, atTurn: index)
                search.noteOpened(OpenedFold(conv: conv, uid: uid, key: key))
            }
        }
    }

    func searchClosed(opened: [OpenedFold]) {
        search.markGeneration += 1
        controller.clearSearchMarks()
        search.lastMarks = SearchMarkReport()
        // The turn at the top, before anything folds back. When it is inside a run or a row that closes, the window goes to that one row and not on past it.
        let top = controller.followsEnd ? nil : controller.anchor()?.uid
        var row: String?
        for f in opened.reversed() {
            // (An entry noted before a /clear names the id the conversation had then.)
            guard let id = entry?.id, searchSame(f.conv, id) else { closeOpened(conversation: f.conv, uid: f.uid, key: f.key); continue }
            if f.key == "wakerun" {
                let members = closeRun(uid: f.uid)
                if let top, members.contains(top) { row = f.uid }
                continue
            }
            guard let index = controller.uids.lastIndex(of: f.uid), (open[f.uid] ?? []).contains(f.key) else { continue }
            toggle(f.key, atTurn: index)
            if f.key == "fold" && f.uid == top { row = row ?? f.uid }
        }
        if let row { keepAnchor(ReaderAnchor(uid: row, dy: 0)) }
    }

    /// How far below the window's top the first mark of the match being read is drawn, for a check.
    public var searchMarkTop: CGFloat? { search.lastMarks.firstMark.map { controller.y(ofOffset: $0) - controller.scrollY } }

    // MARK: The marks

    func searchMarksChanged() { redrawSearchMarks() }

    /// The step rows of a part that hold the words: those with every word, else those with any (`markFoundSteps`). The Failed filter counts only failed steps.
    private func foundSteps(_ turn: FindTurn, terms: [String], who: FindWho) -> Set<Int> {
        let rows = turn.steps.enumerated().filter { who != .failed || $0.element.failed }
        let low = rows.map { FindRules.fold(FindRules.stepText($0.element)) }
        var marked = rows.indices.filter { n in terms.allSatisfy { low[n].contains($0) } }
        if marked.isEmpty { marked = rows.indices.filter { n in terms.contains { low[n].contains($0) } } }
        return Set(marked.map { rows[$0].offset })
    }

    /// Draws the marks of the open conversation again, with the match being read stronger; with `scrollTo`, the window goes to it.
    func redrawSearchMarks(scrollTo hit: FindHit? = nil) {
        if let hit { search.pendingScroll = hit }
        search.markGeneration += 1
        let gen = search.markGeneration
        guard search.isOpen, !search.terms.isEmpty, let conv = entry?.id, textConversation == conv else { controller.clearSearchMarks(); search.lastMarks = SearchMarkReport(); return }
        let mine = search.hits.filter { $0.conv == conv }
        var parts: [String: Set<FindPart>] = [:]
        for h in mine { parts[Self.searchTurnID(of: h), default: []].insert(h.part) }
        guard !parts.isEmpty else { controller.clearSearchMarks(); search.lastMarks = SearchMarkReport(); return }
        // Where each part sits is made again only for a turn that changed or whose folds changed.
        var need: [(uid: String, turn: Turn, open: Set<String>)] = []
        for uid in parts.keys {
            guard let t = turn(uid) else { continue }
            let keys = open[uid] ?? []
            if let kept = search.spans[uid], kept.hash == t.hash, kept.open == keys { continue }
            need.append((uid, t, keys))
        }
        let buttons = self.buttons, pending = need
        Task { [weak self] in
            if !pending.isEmpty {
                let made = await Task.detached(priority: .userInitiated) { () -> [(String, SearchSpans)] in
                    pending.map { n in
                        let r = TurnTextMaker.makeParts(n.turn, open: n.open, buttons: buttons)
                        return (n.uid, SearchSpans(hash: n.turn.hash, open: n.open, spans: r.spans, length: r.text.length))
                    }
                }.value
                // Made once, kept: a redraw that began since still finds them (the work is not thrown away with its generation).
                guard let self else { return }
                for (uid, s) in made { self.search.spans[uid] = s }
            }
            guard let self, gen == self.search.markGeneration else { return }
            self.paintSearchMarks(parts: parts, hits: mine, conv: conv)
        }
    }

    private func paintSearchMarks(parts: [String: Set<FindPart>], hits: [FindHit], conv: String) {
        guard search.isOpen, entry?.id == conv else { return }
        var spans: [String: [PartSpan]] = [:]
        var steps: [String: Set<Int>] = [:]
        let known = search.known[conv]
        // One look-up table for each redraw: a turn is found by its id, not by a scan of the text's turns for every match.
        var at: [String: Int] = [:]
        at.reserveCapacity(controller.uids.count)
        for (i, u) in controller.uids.enumerated() { at[u] = i }
        var knownAt: [String: Int] = [:]
        if let k = known { for (i, t) in k.turns.enumerated() { if let u = t.uid { knownAt[u] = i } } }
        for (uid, p) in parts {
            guard let s = search.spans[uid], let index = at[uid] else { continue }
            // A turn whose text is not the one the spans were made from (a card put on it) is left unmarked.
            guard s.length == controller.range(ofTurns: index, through: index).length else { continue }
            spans[uid] = s.spans
            if p.contains(.steps), let k = known, let fi = knownAt[uid] {
                steps[uid] = foundSteps(k.turns[fi], terms: search.terms, who: search.who)
            }
        }
        var current: (uid: String, part: FindPart)?
        if let key = search.current, let h = hits.first(where: { $0.key == key }) { current = (Self.searchTurnID(of: h), h.part) }
        let report = controller.drawSearchMarks(SearchMarks(terms: search.terms, parts: parts, current: current, spans: spans, steps: steps, index: at))
        search.lastMarks = report
        // The scroll asked for goes with the paint that has the marks it goes to.
        if let hit = search.pendingScroll {
            search.pendingScroll = nil
            let uid = Self.searchTurnID(of: hit)
            if let start = report.currentStart { controller.scrollToSearchMark(partStart: start, firstMark: report.firstMark) }
            else { _ = controller.scrollToTurn(uid: uid) }
        }
    }
}
