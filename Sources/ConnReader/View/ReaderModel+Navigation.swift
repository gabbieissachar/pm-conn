// The model's side of slice C2 (ROADMAP N133, README "The native reader"): what the header's picker lists and does, the star, the count line, and the three
// jumps (your previous message, your next, the next reply that needs you). The rules are `Text/PickerRules.swift` and `Text/JumpRules.swift`; the stored
// properties (`navigation`, `hasPicker`, `statusText`, `navigationWork`) are in the `Slice properties` block of `ReaderModel.swift`, and `setUpNavigation()`
// is called from its `Slice setup` block. Foundation, SwiftUI and Combine: macOS and iOS.
import SwiftUI
import Combine

/// What the header's navigation holds that a view reads: the counts of the conversation on screen (nil until every turn is in the text: the newest
/// turns alone would count wrong), the note that shows for a moment (nowhere to jump, a star that failed), the stars, and a star request that is out.
struct ReaderNavigation: Equatable {
    var counts: TurnCounts?
    /// When the first and the last turn began, for the origin line's days; nil with the counts.
    var firstAt: Double?
    var lastAt: Double?
    var notice: String?
    /// This Mac's starred conversations, in the order given (Conn gives the order of its chips).
    var starred: [String] = []
    /// The stars the linked machines keep, the newest first: apart from this Mac's, so giving that list again drops none of them.
    var farStars: [Star] = []
    var starring = false
    /// Counts the star changes, so a read of the far stars that one overtook is dropped.
    var starChanges = 0
    /// Some turn carries a task tag, so the page has a By task button for the conversation (slice Q6); false until every turn is in.
    var hasTasks = false
}

/// What the model keeps beside its published state: the timer of the note, a jump or a `q` that waits for the rest of the conversation, and the wait for it.
@MainActor final class NavigationWork {
    var noticeTask: Task<Void, Never>?
    var waiting: (run: @MainActor () -> Void, session: String?)?
    /// The turn the last jump went to and where the window was left, so that a press with the window still there goes on beyond that turn (`JumpRules.target`).
    var landed: (session: String?, uid: String, scrollY: Double)?
    var wholeWatch: AnyCancellable?
    /// How long a note stays, for a test to make shorter.
    var noticeSeconds = 1.2
}

extension ReaderModel {
    /// Called from `setUpSlices()`: the Mac text view's bare keys are the jumps (`j`, `k`, `n`), the next queued reply (`q`) and the search (`/`); and a jump or a `q` that had to wait for the rest of the
    /// conversation runs when it is in.
    func setUpNavigation() {
        controller.onKey = { [weak self] key in
            guard let self, let action = JumpRules.action(forKey: key) else { return false }
            switch action {
            case .jump(let kind): self.jump(kind)
            case .nextQueued:
                guard self.marks.isOn else { return false }
                self.marks.openNextQueued()
            case .search: self.search.open(.here)  // the page's `/`: the search of this conversation (Q5 part B)
            case .wakes: self.toggleWakes()
            }
            return true
        }
        controller.onEnd = { [weak self] in
            if self?.newReply == true { self?.newReply = false }
        }
        navigationWork.wholeWatch = $whole.sink { [weak self] whole in
            guard whole else { return }
            Task { @MainActor in self?.runWaiting() }
        }
    }

    // MARK: The count line

    /// The turns of the conversation, counted for the header's line once every one of them is in: called where the decoded turns are taken in.
    func noteCounts(_ turns: [Turn], complete: Bool) {
        let c = complete ? PickerRules.counts(turns) : nil
        if navigation.counts != c { navigation.counts = c }
        let tasks = complete && turns.contains { $0.source != "session" && !$0.tags.isEmpty }
        if navigation.hasTasks != tasks { navigation.hasTasks = tasks }
        let times = complete ? turns.compactMap(\.at) : []
        if navigation.firstAt != times.first { navigation.firstAt = times.first }
        if navigation.lastAt != times.last { navigation.lastAt = times.last }
    }

    public var turnCounts: TurnCounts? { navigation.counts }

    /// The header's count line: "N turns", then each count that is not zero.
    public var countLine: String { PickerRules.countLine(turns: turnCount, counts: navigation.counts) }
    /// The same line in shorter forms for a narrow column, the longest first (`PickerRules.countLines`).
    public var countLines: [String] { PickerRules.countLines(turns: turnCount, counts: navigation.counts) }

    // MARK: The picker

    /// The conversations the menu lists, in the page's order (`PickerRules.sections`).
    public var pickerSections: [PickerSection] {
        PickerRules.sections(conversations, starred: starredConversations, current: entry?.id, machines: machines, status: statusText)
    }

    /// A choice in the menu: that conversation is shown. A row names a conversation by its id; one the index dropped while the menu was open is not shown.
    public func choose(conversation id: String) {
        guard let e = PickerRules.entry(named: id, in: conversations) else { return }
        show(session: e.id)
    }

    // MARK: The star

    /// The conversations that are starred, in the order the picker lists them: this Mac's in the order given (the app keeps them equal to Conn's
    /// chips), then the linked machines' newest first, each of those while the list gives its conversation as that machine's.
    public var starredConversations: [String] {
        let far = navigation.farStars.filter { star in conversations.contains { $0.machine == star.machine && PickerRules.ids(of: $0).contains(star.conv) } }
        return navigation.starred + far.map(\.conv).filter { !navigation.starred.contains($0) }
    }
    /// This Mac's starred conversations, as the app gives them.
    public func setStarred(_ ids: [String]) { if navigation.starred != ids { navigation.starred = ids } }

    /// The star that names a conversation: its own id of it and the machine that keeps it (nil: this Mac, which is looked at first). Another
    /// machine's star never names this Mac's conversation.
    private func heldStar(_ e: LiveIndex.Entry) -> (conv: String, machine: String?)? {
        if let conv = PickerRules.starOf(e, in: navigation.starred) { return (conv, nil) }
        guard let machine = e.machine else { return nil }
        let own = Set(PickerRules.ids(of: e))
        return navigation.farStars.first { $0.machine == machine && own.contains($0.conv) }.map { ($0.conv, machine) }
    }

    /// Where a press changes the star: where the held one is kept, else the conversation's machine (the page's `keptOn`).
    private func starMachine(_ e: LiveIndex.Entry) -> String? { heldStar(e).map { $0.machine } ?? e.machine }

    public var isStarred: Bool { entry.map { heldStar($0) != nil } ?? false }

    /// Why the star cannot be pressed now, or nil when it can: no conversation, or the writes setting is off (`writer` is nil).
    public var starDisabledReason: String? {
        if entry == nil { return "There is no conversation to star." }
        if writer == nil { return WritesWords.controlOff }
        if navigation.starring { return "Changing the star." }
        return nil
    }
    public var canStar: Bool { starDisabledReason == nil }

    /// Why a press would be refused by the machine that keeps the star (the page's words); nil for this Mac's, and while that machine can.
    public var starRefusal: String? { entry.flatMap { FarRules.keptReason(starMachine($0), "a star", in: machines) } }

    /// Stars the conversation on screen, or unstars it by the id its star holds (an older id when `/clear` moved the conversation), on the machine
    /// that keeps it. One request at a time. The reader answers with every star, which becomes the list; an answer with none (a stand-in) is
    /// applied here. A failure, or a machine that cannot take it now, says why for a few seconds.
    public func toggleStar() async {
        guard let e = entry, let writer, !navigation.starring else { return }
        let held = heldStar(e), machine = starMachine(e)
        let conv = held?.conv ?? e.id
        guard PickerRules.validConv(conv) else { say("Could not change the star: the reader does not accept this conversation's id.", long: true); return }
        if let why = FarRules.keptReason(machine, "a star", in: machines) { say(why, long: true); return }
        navigation.starring = true
        defer { navigation.starring = false }
        var body: [String: Any] = ["op": held == nil ? "star" : "unstar", "conv": conv]
        if let machine { body["machine"] = machine }
        do {
            let reply = try await writer.post("stars", json: body, timeout: machine == nil ? nil : LiveMarksBackend.farWait)
            navigation.starChanges += 1
            if let stars = MarksStore.stars(reply.body) {
                // The answer lists every machine's. This Mac's list is taken from it only when this Mac's changed: the answer does not have
                // the order the app gave, and the app does not give it again when nothing of it changed.
                if machine == nil { navigation.starred = stars.filter { $0.machine == nil }.map(\.conv) }
                navigation.farStars = stars.filter { $0.machine != nil }
            } else if let machine {
                navigation.farStars.removeAll { $0.machine == machine && $0.conv == conv }
                if held == nil { navigation.farStars.insert(Star(conv: conv, machine: machine), at: 0) }
            } else if held == nil {
                navigation.starred = [conv] + navigation.starred
            } else {
                navigation.starred.removeAll { $0 == conv }
            }
        } catch let error as ReaderWriteError {
            say("Could not change the star: \(error.plain)", long: true)
        } catch {
            say("Could not change the star: \((error as NSError).localizedDescription)", long: true)
        }
    }

    /// The linked machines' stars, for the picker: read on the marks' beat, only where the list names a linked machine. A read a star change
    /// overtook is dropped, and one that fails leaves what was known.
    func readFarStars(_ backend: MarksBackend) async {
        guard machines.contains(where: { !$0.isSelf }) else { return }
        let changes = navigation.starChanges
        guard let data = try? await backend.stars(), let stars = MarksStore.stars(data), changes == navigation.starChanges, !navigation.starring else { return }
        let far = stars.filter { $0.machine != nil }
        if navigation.farStars != far { navigation.farStars = far }
    }

    // MARK: The jumps

    /// The note the header shows for a moment, if any, and otherwise the close that has not answered yet.
    public var jumpNotice: String? { navigation.notice ?? header.closing.map { "Closing \($0)\u{2026}" } }
    /// How long a note stays; a test sets it shorter.
    public var noticeSeconds: Double { get { navigationWork.noticeSeconds } set { navigationWork.noticeSeconds = newValue } }

    /// Shows a note for `noticeSeconds`, three times as long when it is a reason the person has to read (`long`).
    func say(_ text: String, long: Bool = false) {
        navigationWork.noticeTask?.cancel()
        navigation.notice = text
        let wait = navigationWork.noticeSeconds * (long ? 3 : 1)
        navigationWork.noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.navigation.notice = nil
        }
    }

    /// Goes to your previous message, your next, or the next reply that needs you, from where the window is: the page's rule, looking outward from the
    /// turn at the window's top, so only a few turns are laid out. Nowhere to go says so in the header; a previous one that finds nothing in the
    /// newest turns alone waits for the rest of the conversation and runs once it is in.
    public func jump(_ kind: ReaderJump) {
        // On the Documents view the jump keys do nothing, as on the page.
        guard phase == .ready, !documentsOpen, let anchor = controller.anchor() else { return }
        let uids = controller.uids
        guard let at = uids.lastIndex(of: anchor.uid) else { return }
        // A turn that is in the text and not decoded here cannot be told apart from one that is none of these: it is no candidate.
        let turns = uids.map { turn($0) ?? Turn(uid: $0) }
        let places = JumpRules.candidates(kind, in: turns, isHidden: isHidden)
        let top = { [controller] (i: Int) -> Double in Double(controller.turnTop(uid: uids[i]) ?? 0) - JumpRules.rest }
        navigationWork.waiting = nil
        var held: Int?
        if let l = navigationWork.landed, l.session == session, abs(Double(controller.scrollY) - l.scrollY) < 1 { held = uids.lastIndex(of: l.uid) }
        if let to = JumpRules.target(candidates: places, anchor: at, held: held, forward: kind.forward, top: top) {
            if navigation.notice != nil { navigationWork.noticeTask?.cancel(); navigation.notice = nil }
            land(on: uids[to])
            navigationWork.landed = (session, uids[to], Double(controller.scrollY))
            return
        }
        if !whole && !kind.forward {
            runWhenWhole { [weak self] in self?.jump(kind) }
            return
        }
        say(JumpRules.nothing(kind))
    }

    /// The "New reply" pill's press: the newest turn comes to the top (the page's `showLatest`).
    public func showLatest() {
        newReply = false
        // The page goes to the last turn it draws on its own (`#main > [id^='ex-']`): the wake-ups folded after it stay below as rows, since a run holds them, and a change of
        // session has no id. While the wake-ups are shown every one is such a turn.
        let shown = showWakes
        if let uid = controller.uids.last(where: { u in let t = turn(u); return t?.source != "session" && (shown || !(t?.folded ?? false)) }) ?? controller.uids.last { land(on: uid) }
    }

    /// Puts a turn at the top of the window and keeps it there. A turn far from the window is placed by estimated heights (the text between has not been
    /// laid out), and laying out the window moves it: in a window seen from outside the turn landed 10 to 70 points off. So the window is laid out and the
    /// turn placed again, up to twice more, until it sits where a jump leaves a turn. The end of the text stops the window short, and that is not a miss.
    private func land(on uid: String) {
        controller.scrollToTurn(uid: uid)
        for _ in 0..<3 {
            controller.settle()
            guard let top = controller.turnTop(uid: uid), abs(Double(top) - JumpRules.rest) > 2, !controller.isAtBottom else { return }
            controller.scrollToTurn(uid: uid)
        }
    }

    /// Keeps one action until the rest of the conversation is in: the latest asked for, dropped when another conversation is on screen by then.
    func runWhenWhole(_ run: @escaping @MainActor () -> Void) { navigationWork.waiting = (run, session) }

    private func runWaiting() {
        guard let w = navigationWork.waiting else { return }
        navigationWork.waiting = nil
        guard w.session == session, phase == .ready, whole else { return }
        w.run()
    }
}
