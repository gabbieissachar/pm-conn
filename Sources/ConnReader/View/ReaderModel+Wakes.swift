// The model's side of slice Q6 (parity with the page's wake-up rows, ROADMAP N141 and N142): the key `w` and the Wake-ups pill (`showWakes`), a press on a row or a run, going to a
// turn inside a closed run (the page's `runOf` and `goTo`), the slots a closed run leaves in the text, and By task as a link to the page. The rules are `Text/RunRows.swift`
// and `Text/TurnText+Q6.swift`; the stored properties (`showWakes`, `rebuildTask`) are in the `Slice properties` block of `ReaderModel.swift`.
//
// The text keeps one slot for each turn. A closed run is its first turn's slot holding the run's row and its other turns' slots holding no text, so every caller that counts or
// indexes the turns is as it was; the build cache keeps every turn's own text, and `shownTexts` puts the row and the empty slots in after the cache. Foundation, SwiftUI and Combine:
// macOS and iOS.
import SwiftUI
import Combine

extension ReaderModel {
    /// Called from `setUpSlices()`: a press on a row is a turn action named `wake` (a fold line would be a label that a copy leaves out; a row's words are kept).
    func setUpWakes() {
        register(turnAction: "wake") { [weak self] action in self?.pressWake(action) }
    }

    // MARK: The slots

    /// The turns of the text, in order. A turn the model has not decoded counts as one that is none of the page's shapes.
    var orderedTurns: [Turn] { controller.uids.map { turn($0) ?? Turn(uid: $0) } }

    /// What each slot of the text holds now.
    func slotKinds(open keys: [String: Set<String>]? = nil) -> [RunRows.Kind] {
        let keys = keys ?? open
        return RunRows.kinds(of: orderedTurns, showWakes: showWakes) { keys[$0.uid]?.contains("wakerun") == true }
    }

    /// The turns' texts as the view takes them: the turns' own, with the run rows and empty slots of the closed runs put in (`RunRows.shown`). `built` are the texts of the turns from
    /// `from` on; `turns` is the whole conversation, which says what a run is. Any thread.
    nonisolated static func shownTexts(_ built: [TurnText], turns: [Turn], from: Int = 0, showWakes: Bool, open keys: [String: Set<String>]) -> [TurnText] {
        let kinds = RunRows.kinds(of: turns, showWakes: showWakes) { keys[$0.uid]?.contains("wakerun") == true }
        return RunRows.shown(built, kinds: kinds, from: from)
    }

    /// One turn's text as it goes into its slot: built with what is open, in the form its slot has, with its permission cards on it. The build cache holds no card.
    func slotText(_ turn: Turn, at index: Int, open keys: Set<String>, cards placed: [String: PermissionPlacedCards]? = nil, kinds: [RunRows.Kind]? = nil, turns: [Turn]? = nil) -> TurnText {
        let kinds = kinds ?? slotKinds()
        let turns = turns ?? orderedTurns
        let real = TurnTextMaker.make(turn, open: keys, buttons: buttons)
        var text = index < kinds.count ? RunRows.text(for: kinds[index], index: index, real: real, hash: { $0 < turns.count ? turns[$0].hash : 0 }) : real
        putCards(placed ?? placedCards(), on: &text)
        return text
    }

    /// What is open, with the `wakes` key on each folded wake-up of `turns` while the wake-ups are shown: for turns the model has not taken in yet (`open` reads the ones it has).
    func wakeKeys(_ keys: [String: Set<String>], turns: [Turn]) -> [String: Set<String>] {
        guard showWakes else { return keys }
        var out = keys
        for t in turns where t.folded && t.source == "wake" { out[t.uid, default: []].insert("wakes") }
        return out
    }

    // MARK: A press on a row

    /// A press on a row: a single row opens its reply under it (or closes it), a run opens into its rows.
    func pressWake(_ action: TurnAction) {
        switch action.arg?.split(separator: ":").first {
        case "fold": toggle("fold", atTurn: action.index)
        case "run": openRun(at: action.index)
        default: break
        }
    }

    /// Opens the closed run that begins at the slot `index`, in place: its turns take their own rows, the turns after move down, and the window stays where it was. The run stays open
    /// (it is remembered, with the rows the reader opened); nothing on the page closes it either.
    func openRun(at index: Int) {
        guard index >= 0, index < controller.uids.count, let conversation = entry?.cacheKey else { return }
        let uid = controller.uids[index]
        let turns = orderedTurns
        guard let run = RunRows.runs(of: turns, showWakes: showWakes).first(where: { $0.first == index }) else { return }
        setOpenKey("wakerun", on: true, uid: uid, conversation: conversation)
        redrawRun(run, turns: turns, anchor: controller.anchor())
    }

    /// Closes an opened run back to its one row, under the id of the turn it began at (`reveal` gives it): what a search opened folds back with it (the page's `endSearch`).
    /// Returns the ids of the run's turns, none when no run was closed.
    @discardableResult
    func closeRun(uid: String) -> [String] {
        guard let conversation = entry?.cacheKey, open[uid]?.contains("wakerun") == true else { return [] }
        let anchor = controller.anchor()  // before the slots change
        setOpenKey("wakerun", on: false, uid: uid, conversation: conversation)
        let turns = orderedTurns
        guard let at = controller.uids.lastIndex(of: uid), let run = RunRows.runs(of: turns, showWakes: showWakes).first(where: { ($0.first...$0.last).contains(at) }) else { return [] }
        redrawRun(run, turns: turns, anchor: anchor)
        return Array(controller.uids[run.first...run.last])
    }

    /// Builds a run's slots again as `open` now says and puts them in place, the window's top line where `anchor` says.
    private func redrawRun(_ run: RunRows.Run, turns: [Turn], anchor: ReaderAnchor?) {
        let keys = open
        let kinds = RunRows.kinds(of: turns, showWakes: showWakes) { keys[$0.uid]?.contains("wakerun") == true }
        let cards = placedCards()
        let texts = (run.first...run.last).map { k in slotText(turns[k], at: k, open: keys[turns[k].uid] ?? [], cards: cards, kinds: kinds, turns: turns) }
        controller.replaceTurns(at: run.first, with: texts)
        if foldFindState != .off && !revealing { controller.setFolds((run.first...run.last).map { ($0, foldSegments(controller.uids[$0])) }) }
        if let a = anchor { keepAnchor(a) }
    }

    /// Puts the window's top line back where it was after text above it changed, as the marks do: TextKit settles the heights it only estimated after the next layout.
    func keepAnchor(_ a: ReaderAnchor) {
        controller.restore(a)
        for _ in 0..<3 {
            controller.settle()
            guard let top = controller.turnTop(uid: a.uid), abs(top + a.dy) > 1 else { break }
            controller.restore(a)
        }
    }

    /// Opens the closed run that holds a turn, if there is one, so that a jump, a pin, a link or a search match can land on the turn (the page's `runOf` and `goTo`).
    /// The id of the turn the opened run begins at (what `closeRun` takes), nil when none was opened.
    @discardableResult
    func reveal(uid: String) -> String? {
        guard let at = controller.uids.lastIndex(of: uid), let run = RunRows.closedRun(holding: at, in: slotKinds()) else { return nil }
        let first = controller.uids[run.first]
        openRun(at: run.first)
        return first
    }

    // MARK: Showing every wake-up (w and the pill)

    /// The key `w` and the Wake-ups pill: every wake-up in full, or the folded ones as rows and runs again.
    public func toggleWakes() { setShowWakes(!showWakes) }

    public func setShowWakes(_ on: Bool) {
        guard on != showWakes else { return }
        showWakes = on
        if phase == .ready, !controller.uids.isEmpty { rebuildText() }
    }

    /// Builds every turn of the text again (a folded wake-up is another thing now) and puts the text in place of the old one, the window where it was. The cache's own texts are read
    /// again off the main thread; the folded wake-ups are built fresh (they carry the `wakes` key, so the cache holds none of that form).
    func rebuildText(attempt: Int = 0) {
        guard let e = entry else { return }
        rebuildTask?.cancel()
        let gen = generation
        let uids = controller.uids, slotHashes = controller.hashes
        let turns = orderedTurns
        let keys = open, buttons = self.buttons, wakes = showWakes, dir = cacheDir, id = e.cacheKey
        let sessions = sessionIndex(), width = controller.clipWidth
        rebuildTask = Task { [weak self] in
            let (shown, assembled) = await Task.detached(priority: .userInitiated) { () -> ([TurnText], Assembled) in
                let cached = BuildCache.load(dir, id: id)
                let (b, _) = TurnBuild.build(turns, cached: cached, open: keys, buttons: buttons)
                let shown = Self.shownTexts(b, turns: turns, showWakes: wakes, open: keys)
                return (shown, Assembler.assemble(shown, sessions: sessions, width: width))
            }.value
            guard let self, !Task.isCancelled, gen == self.generation else { return }
            // The text, a turn's words or what is open changed while this was built (a live turn, a click on a fold): build again against the state as it is now. A change takes a
            // moment to come, so this ends; the cap only stops a feed that never lets a build finish from keeping it going for ever.
            guard self.controller.uids == uids, self.controller.hashes == slotHashes, self.showWakes == wakes, self.open == keys else {
                if attempt < 50 { self.rebuildText(attempt: attempt + 1) }
                return
            }
            let atBottom = self.controller.followsEnd
            let anchor = atBottom ? nil : self.controller.anchor()
            self.controller.install(assembled, uids: shown.map(\.uid), hashes: shown.map(\.hash))
            self.textConversation = self.entry?.id
            self.showSent(follow: false)
            self.drawnCards = [:]
            self.drawPermissions()
            if atBottom { self.controller.scrollToBottom() } else if let a = anchor { self.keepAnchor(a) }
        }
    }

    // MARK: By task

    /// The conversation has tasks: some turn carries a task tag (the page's `readTasks`: a conversation with none has no By task button).
    public var hasTasks: Bool { navigation.hasTasks }

    /// By task opens the web page at this conversation, where it works (decision E15: the task menu is not ported).
    public var byTaskDisabledReason: String? {
        if entry == nil { return "There is no conversation." }
        if onOpenPage == nil || readerPage == nil { return "The web page is not reachable from here." }
        return nil
    }

    public func openByTask() {
        guard byTaskDisabledReason == nil, let page = readerPage, let id = entry?.id, let url = HeaderRules.conversationAddress(page, session: id) else { return }
        onOpenPage?(url)
    }
}
