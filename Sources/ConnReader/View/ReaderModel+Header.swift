// The model's side of the header (parity slice Q4): what the open header shows beside what slice C2 counts (the Synced line, the boards, the open
// conversation's index entry), the chevron's choice, and what each pill and tab does. The rules are `Text/HeaderRules.swift`; the stored properties are in
// the `Slice properties` block of `ReaderModel.swift`. Foundation, SwiftUI and Combine: macOS and iOS.
import SwiftUI
import Combine

/// What the person chose with the header's chevron, nil until they have (the width decides then). One object serves every reader of the app, as the page's
/// one stored choice serves every view of it; the app keeps it (`onChanged`).
@MainActor public final class HeaderChoice: ObservableObject {
    @Published public private(set) var open: Bool?
    public var onChanged: ((Bool?) -> Void)?
    public init(open: Bool? = nil) { self.open = open }
    /// nil forgets the choice, so the width decides again.
    public func choose(_ value: Bool?) { open = value; onChanged?(value) }
}

/// What the header reads beside the count line.
struct ReaderHeaderState: Equatable {
    /// The open conversation as the index last listed it: a pane that closes or opens changes this and not the conversation's file.
    var entry: LiveIndex.Entry?
    var syncedAt: Date?
    var failedSince: Date?
    var failure: String?
    /// The reads have failed for long enough to say so.
    var failing = false
    /// When the reader built the index that was read last.
    var builtAt: Double?
    var syncing = false
    var boards: HeaderBoards?
    /// The name of the pane whose close has not answered yet.
    var closing: String?
    /// The program that ran the conversation on screen, from its own object (the index has none).
    var agent: String?
    /// The conversations the index lists an answer sheet for.
    var sheetConversations: Set<String> = []
}

extension ReaderModel {
    /// The close route answers when the reader has rebuilt the page: a few seconds to half a minute, longer after a rebuild already running.
    static let closeTimeout: TimeInterval = 120
    /// As the page: a read that fails once and then works is not worth a line.
    static let syncFailingAfter: TimeInterval = 8

    // MARK: What the index and the reads say

    /// The conversation on screen changed, or the index listed it anew.
    func noteHeaderEntry(_ fresh: LiveIndex.Entry?) {
        guard header.entry != fresh else { return }
        let another = fresh != nil && header.entry?.id != fresh?.id
        header.entry = fresh
        if another { Task { [weak self] in await self?.readBoards() } }
    }

    /// The reader's index was read. The line says the minute, so the header is not redrawn at every poll.
    func noteSynced(_ now: Date = Date()) {
        if header.failedSince != nil { header.failedSince = nil; header.failure = nil; header.failing = false }
        let minute = { (d: Date) in Int(d.timeIntervalSince1970 / 60) }
        if header.syncedAt.map({ minute($0) != minute(now) }) ?? true { header.syncedAt = now }
    }

    /// The reader's index could not be read: since when, and why.
    func noteSyncFailure(_ why: String, _ now: Date = Date()) {
        if header.failedSince == nil { header.failedSince = now }
        if header.failure != why { header.failure = why }
        if !header.failing, let since = header.failedSince, now.timeIntervalSince(since) > Self.syncFailingAfter { header.failing = true }
    }

    public var syncLine: String { HeaderRules.syncLine(syncedAt: header.syncedAt, failedSince: header.failing ? header.failedSince : nil, failure: header.failure) }
    public var syncHelp: String { header.builtAt.map { HeaderRules.syncHelp(built: TurnTextMaker.when($0)) } ?? "" }
    public var isSyncing: Bool { header.syncing }
    public var syncFailing: Bool { header.failing }

    /// Reads the index and the open conversation now.
    public func sync() async {
        guard !header.syncing else { return }
        header.syncing = true
        defer { header.syncing = false }
        if phase == .ready && whole { await pollOnce() }
        else if phase != .loading && (phase != .ready || wholeReadFailed) { reload() }
        await readBoards()
    }

    /// The boards the reader's `state` route names. A source with no routes has none; a failed read keeps what was known.
    public func readBoards() async {
        guard let routes = source as? ReaderRouteSource, let data = try? await routes.route("/api/transcript-reader/state") else { return }
        let boards = HeaderRules.boards(fromState: data)
        if header.boards != boards { header.boards = boards }
    }

    /// The line under the pills; empty until every turn is in the text, so its days are not the newest turns' alone.
    public var originLine: String {
        guard phase == .ready, whole, let e = header.entry else { return "" }
        return HeaderRules.originLine(e, agent: header.agent, first: navigation.firstAt, last: navigation.lastAt)
    }

    /// The conversation on screen says who ran it.
    func noteHeaderAgent(_ agent: String?) {
        if header.agent != agent { header.agent = agent }
    }

    /// Another conversation is on its way: nothing of the one before stands for it.
    func resetHeader() {
        noteHeaderAgent(nil)
        if navigation.firstAt != nil { navigation.firstAt = nil }
        if navigation.lastAt != nil { navigation.lastAt = nil }
    }

    // MARK: The pills

    public var headerPillState: HeaderPillState {
        var s = HeaderPillState()
        s.wakesShown = showWakes
        s.hasTasks = hasTasks
        s.marks = marks.isOn
        s.pins = marks.store.pins.count
        s.queued = marks.queueHere.count
        s.hidden = marks.hiddenHere.count
        s.pinsOpen = marks.panel == .pins
        s.queueOpen = marks.panel == .queue
        s.hiddenShown = marks.showHidden
        // Close writes, and a Watch column has no writer: it is offered in the Reader column (and on the iPhone) only.
        s.canClose = hasPicker && (header.entry.map(HeaderRules.canClose) ?? false)
        s.follow = hasPicker ? follows : nil
        #if os(macOS)
        s.copyOnSelect = copyOnSelect.enabled
        #endif
        return s
    }

    public func press(_ pill: HeaderPill.Kind) {
        switch pill {
        case .previous: jump(.previousMine)
        case .next: jump(.nextMine)
        case .nextAsk: jump(.nextAsk)
        case .wakes: toggleWakes()
        case .byTask: openByTask()
        case .pins: marks.togglePanel(.pins)
        case .queue: marks.togglePanel(.queue)
        case .hidden: marks.setShowHidden(!marks.showHidden)
        case .copyOnSelect: copyOnSelect.enabled.toggle()
        case .close: Task { await closeConversation() }
        case .follow: if let on = follows { onSetFollows?(!on) }
        }
    }

    /// Why Close cannot be pressed now, or nil when it can.
    public var closeDisabledReason: String? {
        if writer == nil { return WritesWords.controlOff }
        if header.closing != nil { return "Closing." }
        return nil
    }

    /// Takes a closed pane's conversation off the reader's list (the page's Close), and goes on to another one.
    public func closeConversation() async {
        guard let e = entry, let writer, header.closing == nil, HeaderRules.canClose(header.entry ?? e) else { return }
        let name = e.pane ?? String(e.id.prefix(8))
        header.closing = name
        defer { header.closing = nil }
        do {
            _ = try await writer.post("close", json: ["session_id": e.id], timeout: Self.closeTimeout)
            let others = conversations.filter { $0.id != e.id }
            if entry?.id == e.id {
                if let next = others.first(where: PickerRules.runs) ?? others.first { show(session: next.id) } else { reload() }
            }
        } catch ReaderWriteError.mayHaveRun(_) {
            say("\(name) may still be closing: the reader has not answered.", long: true)
            await pollOnce()
        } catch let error as ReaderWriteError {
            say("Could not close \(name): \(error.plain)", long: true)
        } catch {
            say("Could not close \(name): \((error as NSError).localizedDescription)", long: true)
        }
    }

    // MARK: The tabs

    public var headerTabs: [HeaderTab] {
        HeaderRules.tabs(entry: header.entry, boards: header.boards, documents: documentsCount, viewing: documentsOpen ? .documents : .conversation)
    }

    // MARK: The answer sheet's link

    /// The index lists an answer sheet for the conversation on screen. Another machine's sheet is not offered: only the message bar acts there.
    public var hasAnswerSheet: Bool { header.entry.map { $0.machine == nil && header.sheetConversations.contains($0.id) } ?? false }

    /// The header's "Answer sheet": the conversation's newest sheet, over the text. A step's sheet and a marks panel give way.
    public func openNewestAnswerSheet() {
        guard phase == .ready, hasAnswerSheet else { return }
        closeStep(); marks.closePanel(); sheetFix.closePanel()
        answerSheet.openNewest()
    }

    /// The index was read: which conversations have a sheet.
    func noteHeaderSheets(_ index: LiveIndex) {
        let listed = Set(index.sheets.keys)
        if header.sheetConversations != listed { header.sheetConversations = listed }
    }

    public func canOpen(tab: HeaderTab.Kind) -> Bool {
        switch tab {
        case .conversation: return true
        // The view says for itself that no file is named.
        case .documents: return hasDocumentsView && phase == .ready && whole
        case .tasks, .allTasks: return onOpenPage != nil && readerPage != nil && entry != nil
        }
    }

    /// Conversation closes the Documents view and what lies over the text. Documents shows the view. The other two are pages of the web reader
    /// (decision E15).
    public func open(tab: HeaderTab.Kind) {
        guard canOpen(tab: tab) else { return }
        switch tab {
        case .conversation:
            closeStep(); marks.closePanel(); sheetFix.closePanel()
            answerSheet.close()
            closeDocuments()
        case .documents:
            openDocuments()
        case .tasks, .allTasks:
            guard let page = readerPage, let boards = header.boards else { return }
            let board = tab == .tasks ? entry.flatMap { HeaderRules.board(of: $0, in: boards) } : nil
            if let url = HeaderRules.boardAddress(page, path: boards.page, board: board) { onOpenPage?(url) }
        }
    }
}
