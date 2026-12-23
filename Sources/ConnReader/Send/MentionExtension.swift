// The bar's @ list (slice D2, ROADMAP N137): typing `@` after a space, a bracket or a quote opens a list of the sessions registered with
// `fm-session`, narrowed as the name is typed. Down and Up choose (Ctrl+N and Ctrl+P too), Enter or Tab or a click insert `@name `, Esc closes. The pick is
// plain text in the message: the agent that gets it reads the name, and nothing is routed. The names come from the reader (`RegisteredSessionsSource`),
// read when the list needs them and not more often than every few seconds; a `loading` or `reading` answer is asked again for a while. Only where the
// bar has a source (the reader is there); with none an @ stays an @. What the box holds now decides everything: an @word at the caret opens the list,
// anything else shuts it.
import SwiftUI
import Combine

@MainActor public final class MentionExtension: ObservableObject, BarExtension {
    /// The @word the list is open for, or nil when it is shut.
    @Published public private(set) var token: MentionToken?
    @Published public private(set) var rows: [MentionRow] = []
    @Published public private(set) var active = 0
    /// What the list says when it has no row.
    @Published public private(set) var emptyLine = ""
    /// How many sessions are registered, for the footer.
    @Published public private(set) var total = 0

    // The names as the reader last gave them (nil until the first answer).
    private var sessions: [MentionSession]?
    private var available = true
    private var reason = ""
    private var reading = false
    private var slow = false
    private var fetching = false
    private var readAt: Double = 0
    private var again: Int?
    private var tries = 0
    private var dismissed: (start: Int, word: String)?
    private weak var bar: MessageBarModel?
    private var hooked = false
    private var redrawSub: AnyCancellable?

    /// A names answer is reused for this long; one the reader is still reading newer names behind is asked again sooner.
    public static let refreshSeconds: Double = 4
    public static let readingSeconds: Double = 1
    /// How often a `loading` answer is asked again, and how often a `reading` one.
    public static let loadingAsks = 5, readingAsks = 40

    public init() {}

    public func attach(to bar: MessageBarModel) {
        self.bar = bar
        redrawSub = objectWillChange.sink { [weak bar] _ in bar?.redraw() }
        guard !hooked else { return }
        hooked = true
        bar.keyHooks.append { [weak self] key in self?.key(key) ?? false }
    }

    public var isOpen: Bool { token != nil }

    // MARK: What the box says

    /// The list opens only where a message can go: with writes off the box takes a draft (slice Q1) but there is nothing to address it to.
    private func enabled(_ bar: MessageBarModel) -> Bool { bar.registered != nil && bar.sender != nil && bar.boxEnabled && bar.conversation != nil && bar.textView?.hasFocus != false }

    public func boxChanged(in bar: MessageBarModel) {
        guard enabled(bar), let tv = bar.textView, tv.selection.length == 0 else { dismissed = nil; hide(); return }
        guard let found = Mention.find(bar.text, caret: tv.selection.location) else { dismissed = nil; hide(); return }
        // Esc (or a pick) shut the list on this word: it stays shut while the word is the same, wherever the caret goes in it, and opens again when a
        // letter is typed or deleted or another one starts.
        if let d = dismissed, d.start == found.start, d.word == found.word { hide(); return }
        dismissed = nil
        if token == nil || token?.start != found.start || token?.query != found.query { active = 0 }
        token = found
        fetchIfNeeded()
        paint()
    }

    private func hide() {
        if token != nil { token = nil }
        if !rows.isEmpty { rows = [] }
        cancelAgain()
    }

    private func paint() {
        guard let token else { return }
        let all = sessions ?? []
        total = all.count
        rows = sessions == nil ? [] : Mention.rank(all, query: token.query)
        if active >= rows.count { active = 0 }
        emptyLine = rows.isEmpty
            ? Mention.emptyText(.init(loading: sessions == nil, slow: slow, reading: reading, available: available, reason: reason, total: all.count, query: token.query)) : ""
    }

    // MARK: Keys

    private func key(_ key: BarKey) -> Bool {
        guard token != nil else { return false }
        let press: Mention.Press
        switch key {
        case .escape: press = .init("Escape")
        case .enter: press = .init("Enter")
        case .up: press = .init("ArrowUp")
        case .down: press = .init("ArrowDown")
        case .tab: press = .init("Tab")
        case .controlN: press = .init("n", ctrl: true)
        case .controlP: press = .init("p", ctrl: true)
        case .shiftEnter, .addEnter: return false
        }
        switch Mention.keyAction(open: true, rows: rows.count, press) {
        case .next?: active = Mention.move(active, count: rows.count, "next"); return true
        case .prev?: active = Mention.move(active, count: rows.count, "prev"); return true
        case .pick?: pick(active); return true
        case .close?: close(); return true
        case nil: return false
        }
    }

    /// Esc: the list shuts and stays shut for this word.
    public func close() {
        guard let token else { return }
        dismissed = (token.start, token.word)
        hide()
    }

    /// A pick (Enter, Tab or a click): `@name ` replaces the @word. The box keeps its own undo where the text view does the insert.
    public func pick(_ index: Int) {
        guard let bar, let token, rows.indices.contains(index) else { return }
        let done = Mention.insert(bar.text, token: token, name: rows[index].name)
        let word = rows[index].name
        if let tv = bar.textView {
            tv.selection = NSRange(location: token.start, length: token.end - token.start)
            tv.insert(done.inserted)
        } else {
            bar.text = done.text
        }
        // The page keeps the list shut for the word a pick wrote, so a caret move inside it does not open it again. It is set after the insert: the
        // text view reports each selection change on the way, and boxChanged clears it for a selection that is not a caret.
        dismissed = (token.start, word)
        hide()
    }

    // MARK: The names

    private func fetchIfNeeded(recheck: Bool = false) {
        guard let bar, let source = bar.registered, !fetching else { return }
        let age = bar.clock.now() - readAt
        if !recheck, sessions != nil || slow, age < (reading ? Self.readingSeconds : Self.refreshSeconds) { return }
        fetching = true
        Task { [weak self] in
            let answer = try? await source.read()
            self?.apply(answer)
        }
    }

    private func apply(_ answer: RegisteredAnswer?) {
        fetching = false
        readAt = bar?.clock.now() ?? readAt
        if let a = answer {
            reading = a.reading
            if a.loading { slow = true }
            else {
                slow = false
                sessions = a.sessions; available = a.available; reason = a.reason
            }
            if !a.reading && !a.loading { tries = 0 }
        } else {
            // A list read before stays; with none, the list says it could not be read.
            reading = false; slow = false
            if sessions == nil { sessions = []; available = false; reason = "The registered sessions could not be loaded from the reader." }
            tries = 0
        }
        cancelAgain()
        if let a = answer, token != nil, let bar {
            let limit = a.loading ? Self.loadingAsks : Self.readingAsks
            if (a.loading || a.reading) && tries < limit {
                tries += 1
                again = bar.clock.after(a.loading ? 1 : 2) { [weak self] in
                    guard let self else { return }
                    self.again = nil
                    if self.token != nil { self.fetchIfNeeded(recheck: true) }
                }
            }
        }
        paint()
    }

    private func cancelAgain() { if let h = again { bar?.clock.cancel(h); again = nil } }

    /// Waits until no read is on its way (a test or a check settles the list before it looks).
    public func settle() async { for _ in 0..<2000 where fetching { await Task.yield() } }

    public func view(in slot: BarSlot, for bar: MessageBarModel) -> AnyView? {
        guard slot == .floating, token != nil else { return nil }
        return AnyView(MentionListView(mention: self))
    }
}
