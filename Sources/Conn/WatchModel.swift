// The Watch view's state: which session is in which column, and the web view of each column.
//
// Watch shows 1 to 4 conversations side by side, each on the reader's lite page (one conversation per page, never the full
// reader). The placement rule is `WatchLayout` (ConnCore); this class owns the web views that go with it and what the rule's
// outcome does to them. A column keeps its web view when another session replaces the one it shows, so the other columns are
// never touched by a replacement.
import SwiftUI
import ConnCore
import ConnReader

@MainActor
final class WatchModel: ObservableObject {
    /// The columns. Changes that matter to the view (open, close, count) publish; a column being used does not, because it only
    /// moves a counter that no view draws.
    private(set) var layout: WatchLayout
    /// The last setup of each column count and the saved presets (ConnCore `WatchSetups`): session ids and order only, kept in Conn's own
    /// settings (`setupsKey`). The layout above is written into it as it changes, so a launch opens on the setup it was left in.
    private(set) var setups: WatchSetups
    /// The columns whose content is hidden (blurred) and the cue a finished turn left on them (ConnCore `WatchAttention`), by session id, kept in Conn's own settings
    /// (`hiddenKey`): session ids and a pending cue only, no text.
    private(set) var attention: WatchAttention
    /// How wide each column is (ConnCore `WatchWidths`): shares of the row for each column count, left as the person dragged the borders, kept in Conn's own settings (`widthsKey`): a few
    /// numbers per count, nothing else. A count never resized is equal columns. Changing the count, leaving Watch and a relaunch keep them; they are not part of a setup or a preset.
    @Published private(set) var widths: WatchWidths
    /// Each column's content (a web view on the lite page, or a native reader pane), by the column's id. Made when a column is first shown and let go of only when the column is closed or
    /// replaced by another kind of conversation, never when Watch is switched off: the views stay (out of sight, their pages knowing it) so Watch comes back as it was (README "Both views stay alive").
    private(set) var panes: [Int: WatchPane] = [:]
    /// The columns that are web views, by the column's id (the checks of the web columns read these).
    var boxes: [Int: WebBox] { panes.compactMapValues { $0 as? WebBox } }
    /// How many times each column was asked to draw attention to itself (the view flashes an outline when it changes).
    @Published private(set) var flashes: [Int: Int] = [:]
    /// What the app knows of a session now: the agent's state; nil when there is no signal (no agent). The app sets it. Hidden columns watch it for the end of a turn.
    var stateOf: (String) -> AgentState? = { _ in nil }
    /// What began the run of work a hidden session just finished, given the session and when its run was seen starting (the reader's glance feed says which exchanges a watcher alert or wake-up
    /// began, `ReaderTurnStarts`). The app sets it. A run only alerts began is not a reply waiting; the default knows nothing, so every run counts.
    var startedBy: (String, Date) -> TurnStart = { _, _ in .unknown }
    /// The clock the cue's settling reads (a check moves it).
    var now: () -> Date = { Date() }
    private var settleWork: DispatchWorkItem?
    /// Columns being landed on their newest reply: their blur stays until the page has moved.
    private var landing: Set<Int> = []

    /// THE ONE SWITCH for the turn an open ask sits on: given a session id, the id of the turn that asks (the reader's turn id, which
    /// the lite page takes as `#s=<session>&m=<turn id>` and scrolls to and outlines), or nil when the session has no open ask. Until
    /// the asks data is wired in (the agent rows' open-ask records carry it, reader glance feed `ask.uid`), nothing is known and
    /// every session opens at its newest turn. Assign this to change that; nothing else needs to know.
    var openAskTurnID: (String) -> String? = { _ in nil }

    /// A Cmd-click on a session link in a column: leave Watch and show the normal reader on that session. The app sets it (it owns the
    /// view); until it does a Cmd-click opens the session in a column like a plain click.
    var onOpenInReader: ((String, String?) -> Void)?

    /// What a build adds to Conn: it owns the columns whose key it names, draws them itself, and takes the links it asked for.
    let ext = ConnExtension.current
    /// Whether a column made now shows its conversation in the native reader (the app sets it to the native reader's setting) and how that reader is made (a model on the Reader
    /// column's source and build cache). Both are needed for a native column; with either missing a column is a web view, as before.
    var useNativeColumns: () -> Bool = { false }
    var makeNativeModel: (() -> ReaderModel)?
    /// A session that opens on the web page (a conversation of another machine): its column is a web view also with the native reader on. The app sets it.
    var needsWebPage: (String) -> Bool = { _ in false }
    /// Let go of the native panes of sessions that turn out to need the web page (a column made before the reader's list was read): the next draw makes a web one.
    func dropNativePanesNeedingWebPage() {
        let late = layout.slots.compactMap { $0 }.filter { panes[$0.id] is NativeColumnPane && needsWebPage($0.session) }
        guard !late.isEmpty else { return }
        for column in late { dropPane(column.id) }
        objectWillChange.send()
    }
    /// Whether any column holds a native pane (the open asks are then read from the full Reader page, as with the native Reader column).
    var hasNativePanes: Bool { panes.values.contains { $0 is NativeColumnPane } }
    /// The columns' message bars read the agents' state again (a permission prompt came or went, slice E2).
    func refreshBars() { for case let p as NativeColumnPane in panes.values { p.model.bar?.refresh() } }

    /// True while Watch is on. Only then are a column's web views made (a view of a Watch that just ended may draw once more and must not make one); the views that exist
    /// are kept when Watch ends.
    var active = false

    /// Says whether a session no longer exists, so a remembered column that holds it is left free for the normal fill rule instead of
    /// showing nothing. The app sets it (an id the lite page could not open).
    var isGone: (String) -> Bool = { WatchSetup.isGone($0) }

    private let hub: WebHub
    private let defaults: UserDefaults
    static let countKey = "conn.watch.columns"
    static let setupsKey = "conn.watch.setups"
    static let hiddenKey = "conn.watch.hidden"
    static let widthsKey = "conn.watch.widths"
    /// No column is narrower than this (a window with no room for it in every column scrolls sideways instead).
    static let minimumColumnWidth = 300.0

    init(hub: WebHub, defaults: UserDefaults) {
        self.hub = hub
        self.defaults = defaults
        let saved = defaults.object(forKey: WatchModel.countKey) as? Int ?? WatchLayout.defaultCount
        setups = WatchSetups.decode(defaults.data(forKey: WatchModel.setupsKey))
        attention = WatchAttention.decode(defaults.data(forKey: WatchModel.hiddenKey))
        widths = WatchWidths.decode(defaults.data(forKey: WatchModel.widthsKey))
        // A launch opens on the last setup of the count it was left on. Which sessions still exist is asked when Watch turns on.
        if let last = setups.last(forCount: WatchLayout.clamped(saved)), !last.isEmpty { layout = WatchLayout(restoring: last) } else { layout = WatchLayout(count: saved) }
    }

    /// Write what the columns hold now as the last setup of their count, and keep it (a no-op when nothing changed). `leaving` are the sessions the person took out of their columns
    /// (closed, replaced by another conversation, gone): they are no longer hidden.
    private func layoutChanged(forgetting leaving: [String] = []) {
        defaults.set(layout.count, forKey: WatchModel.countKey)
        if setups.remember(layout.setup) { persistSetups() }
        // The toggle-off setup survives a change of the number of columns and back: a session that has no column now only because the count changed (or a preset was loaded) stays hidden
        // while it is in the last setup of some count, which is what brings it back. A session the person took out of its column is forgotten, wherever else it is remembered.
        let forgot = attention.forget(leaving)
        let pruned = attention.keep(only: Set(layout.sessions).union(setups.rememberedSessions))
        if forgot || pruned { persistAttention() }
        // Every page takes the hidden state of the session it shows now.
        syncHidden()
        ext.columnsChanged(self)
    }

    /// The sessions that were in a column before and are in none now.
    private func left(_ before: [String]) -> [String] { before.filter { !layout.sessions.contains($0) } }

    private func persistAttention() {
        if let d = attention.encoded() { defaults.set(d, forKey: WatchModel.hiddenKey) }
    }

    private func syncHidden() {
        for c in layout.slots.compactMap({ $0 }) where !landing.contains(c.id) { panes[c.id]?.setContentHidden(attention.isHidden(c.session)) }
    }

    private func persistSetups() {
        if let d = setups.encoded() { defaults.set(d, forKey: WatchModel.setupsKey) }
    }

    var count: Int { layout.count }

    // MARK: column widths

    /// The widths when the drag in progress began, in points; nil when no border is being dragged.
    private var resizeStart: [Double]?

    /// The column that is on its own now, if one is: shown while every other open column is hidden (`isFocused`), however the others came to be hidden (the target button, or each eye button by
    /// hand), also after a relaunch, which keeps the hidden columns. It is drawn twice as wide as each of the others (`WatchWidths.alone`). The wider layout is worked out from that state each
    /// time and is not kept as the person's widths, so showing another column gives the widths they chose back as they were.
    var aloneColumn: Int? { layout.slots.indices.first { isFocused(column: $0) } }

    /// The width in points of each column of the current count in a row `available` points wide (the row without its borders).
    func columnWidths(available: Double) -> [Double] {
        if let alone = aloneColumn { return WatchWidths.alone(count: count, index: alone, available: available, minimum: WatchModel.minimumColumnWidth) }
        return widths.widths(count: count, available: available, minimum: WatchModel.minimumColumnWidth)
    }

    /// A border is grabbed: the widths it moves from are the ones on screen now.
    func beginResize(available: Double) { resizeStart = columnWidths(available: available) }

    /// The border right of column `border` has been dragged `delta` points from where it was grabbed (right is positive). The two columns beside it share what they had, each at least the minimum.
    func resize(border: Int, by delta: Double) {
        guard let start = resizeStart else { return }
        var next = widths
        next.set(WatchWidths.dragged(start, border: border, by: delta, minimum: WatchModel.minimumColumnWidth))
        if next != widths { widths = next }
    }

    /// The border is let go: the widths are kept.
    func endResize() {
        guard resizeStart != nil else { return }
        resizeStart = nil
        persistWidths()
    }

    /// Whether the columns on screen are not all the same width (what the even-widths button and Layout > Even Column Widths wait for). Not while a column is on its own: the widths on screen are
    /// then the wider layout of `aloneColumn`, not the ones the person chose, and putting those back to equal would change nothing that can be seen.
    var canEqualizeWidths: Bool { aloneColumn == nil && widths.isUneven(count: count) }

    /// A double click on a border, the Watch bar's even-widths button, Layout > Even Column Widths: equal columns again for this number of columns (the other counts keep theirs).
    func equalizeWidths() {
        resizeStart = nil
        guard aloneColumn == nil, widths.isCustom(count: count) else { return }      // not while a column is on its own: nothing on screen would change (`canEqualizeWidths`)
        widths.reset(count: count)
        persistWidths()
    }

    /// Every count's widths forgotten, here and in the settings (a check's clean start; a person has the double click for one count).
    func forgetWidths() {
        resizeStart = nil
        widths = WatchWidths()
        defaults.removeObject(forKey: WatchModel.widthsKey)
    }

    private func persistWidths() {
        if let d = widths.encoded() { defaults.set(d, forKey: WatchModel.widthsKey) }
    }

    // MARK: what the views read

    /// The content of a column, made now if the column has none yet (a column filled when Watch turned on). A column that is no
    /// longer in the layout (a view still drawing its last frame as it goes away) gets none: it must not bring its content back.
    func pane(for column: WatchColumn) -> WatchPane? {
        if let p = panes[column.id] { return p }
        guard active, !ext.ownsColumn(column.session), layout.slots.contains(where: { $0?.id == column.id }) else { return nil }
        return makePane(column, message: nil)
    }

    /// How a column's native reader is made for this session; nil when its column is a web view.
    private func nativeMaker(for session: String) -> (() -> ReaderModel)? { useNativeColumns() && !needsWebPage(session) ? makeNativeModel : nil }

    @discardableResult
    private func makePane(_ column: WatchColumn, message: String?) -> WatchPane {
        if let make = nativeMaker(for: column.session) {
            let n = NativeColumnPane(model: make(), session: column.session, message: message, hidden: attention.isHidden(column.session))
            let id = column.id
            n.onUse = { [weak self] in self?.used(columnID: id) }
            n.onSessionLink = { [weak self] session, message, inReader in self?.sessionLinkClicked(columnID: id, session: session, message: message, inReader: inReader) }
            n.onPinElsewhere = { [weak self] session, turn, hidden in self?.pinClicked(columnID: id, session: session, turn: turn, hidden: hidden) ?? false }
            panes[column.id] = n
            return n
        }
        let b = hub.makeLiteBox(startFragment: WatchAddress.fragment(session: column.session, message: message))
        b.setContentHidden(attention.isHidden(column.session))
        let id = column.id
        b.onUse = { [weak self] in self?.used(columnID: id) }
        b.onSessionLink = { [weak self] session, message, inReader in self?.sessionLinkClicked(columnID: id, session: session, message: message, inReader: inReader) }
        b.onExtensionLink = { [weak self] url, command in
            guard let self = self, self.active, let i = self.columnIndex(id: id) else { return }
            self.used(columnID: id)
            self.ext.openLink(url, command: command, fromColumn: i)
        }
        panes[column.id] = b
        return b
    }

    func columnIndex(id: Int) -> Int? { layout.slots.firstIndex { $0?.id == id } }

    // MARK: the placement rule at work

    /// Show a session: the column rule. A session already shown keeps its column (and, with an open ask, scrolls to the asking reply
    /// there); otherwise it takes a free column, otherwise the least recently used one, in place. Other columns are not touched.
    /// Every outcome flashes the column once, so the person sees where it went. Nil when the id is not one the page could open.
    ///
    /// `from` is the index of the column a session link was clicked in (see `sessionLinkClicked`): that column counts as used and is
    /// never the one replaced. `message` is a reply the caller wants the column to land on (a link that names one): it wins over the
    /// asking turn, and a session that already has a column scrolls to it there too.
    @discardableResult
    func open(session: String, from clicked: Int? = nil, message: String? = nil) -> WatchPlacement? {
        guard WatchAddress.validSession(session) else { return nil }
        let ask = message.flatMap { WatchAddress.validTurn($0) ? $0 : nil } ?? openAskTurnID(session)
        let before = layout.sessions
        let placement = layout.open(session, from: clicked)
        let column = layout.slots[placement.column]!
        switch placement {
        case .alreadyOpen:
            // Only the address changes: the page follows it in place, so the column keeps its place in every other respect.
            if let ask = ask { panes[column.id]?.show(session: column.session, message: ask, reload: false) }
        case .freeSlot:
            makePane(column, message: ask)
        case .replaced:
            // The same column, and the same view when it is of the kind the new session needs, loaded again so the old conversation does not stay in memory.
            if let p = panes[column.id], (p is NativeColumnPane) == (nativeMaker(for: column.session) != nil) {
                p.show(session: column.session, message: ask, reload: true)
            } else {
                dropPane(column.id)
                makePane(column, message: ask)
            }
        }
        flashes[column.id, default: 0] += 1
        layoutChanged(forgetting: left(before))
        objectWillChange.send()
        return placement
    }

    /// Show something of the extension's in a column, by the same rule as a reader session. Its columns have no pane here, so a column that changes to one loses its pane.
    @discardableResult
    func open(extensionKey key: String, from clicked: Int? = nil) -> WatchPlacement? {
        guard ext.ownsColumn(key) else { return nil }
        let before = layout.sessions
        let placement = layout.open(key, from: clicked)
        let column = layout.slots[placement.column]!
        if case .replaced = placement { dropPane(column.id) }
        flashes[column.id, default: 0] += 1
        layoutChanged(forgetting: left(before))
        objectWillChange.send()
        return placement
    }

    /// A session link in a column was clicked (the column's page did not navigate; see `WebBox.sessionLinkWatch`). A plain click opens
    /// the session by the column rule, as every other way of choosing one does, except that the clicked column is never the one
    /// replaced. A link that names a reply (`message`) lands the column on that exact reply. A Cmd-click leaves Watch for the normal reader on
    /// that session and reply (`onOpenInReader`). Returns where the session went, or nil for a Cmd-click, a column that is gone, or a session
    /// the page could not open.
    @discardableResult
    func sessionLinkClicked(columnID: Int, session: String, message: String? = nil, inReader: Bool) -> WatchPlacement? {
        guard active, let index = columnIndex(id: columnID) else { return nil }
        if inReader, let toReader = onOpenInReader { used(columnID: columnID); toReader(session, message); return nil }
        return open(session: session, from: index, message: message)
    }

    /// A pin of another conversation was tapped in a column's Pins panel (ROADMAP N140). It goes where a link to that session and turn goes, so the
    /// column that holds the panel keeps its conversation; the column that takes it shows its hidden parts when the pinned one is hidden.
    /// false when the session could not be opened.
    @discardableResult
    func pinClicked(columnID: Int, session: String, turn: String, hidden: Bool) -> Bool {
        // A column can hold an id its conversation had before a /clear, and a pin is opened by the newest one. Ask by the column's own id, so it is that column that goes there.
        let held = layout.slots.compactMap { $0 }.first { (panes[$0.id] as? NativeColumnPane)?.model.entry?.matches(session: session) == true }?.session
        guard let placement = sessionLinkClicked(columnID: columnID, session: held ?? session, message: turn, inReader: false) else { return false }
        if hidden, let id = layout.slots[placement.column]?.id, let pane = panes[id] as? NativeColumnPane, !pane.model.marks.showHidden {
            pane.model.marks.setShowHidden(true)
            // A column that already showed the conversation went to the turn with its hidden parts left out, and showing them holds the line above the turn: go there again.
            if case .alreadyOpen = placement { pane.model.go(to: turn) }
        }
        return true
    }

    /// The person used the column (the page reported a click, scroll, key or focus).
    func used(columnID: Int) {
        guard let i = columnIndex(id: columnID) else { return }
        layout.touch(i)
    }

    func close(column index: Int) {
        guard let id = layout.slots.indices.contains(index) ? layout.slots[index]?.id : nil else { return }
        let before = layout.sessions
        layout.close(index)
        dropPane(id)
        layoutChanged(forgetting: left(before))
        objectWillChange.send()
    }

    /// What `setCount` did.
    struct CountChange {
        /// The count went up.
        var grew = false
        /// The new count's own last setup was put back (otherwise the columns were added or closed as before).
        var restored = false
        /// Sessions of that setup that no longer exist: their columns are free.
        var gone: [String] = []
    }

    /// Choose how many columns there are (1 to 4). The setup being left is kept as that count's last one; the new count opens on its
    /// own last setup when it has one (a session that no longer exists leaves its column free), and otherwise as it always did: more
    /// columns add free ones on the right, fewer keep the most recently used sessions.
    @discardableResult
    func setCount(_ n: Int) -> CountChange {
        let target = WatchLayout.clamped(n)
        let before = layout.count
        var change = CountChange()
        if target != before {
            if setups.remember(layout.setup) { persistSetups() }
            if let last = setups.last(forCount: target), !last.isEmpty {
                change.gone = layout.apply(last, isGone: isGone)
                change.restored = true
            } else {
                layout.setCount(target)
            }
        }
        dropDeadBoxes()
        layoutChanged()
        objectWillChange.send()
        change.grew = layout.count > before
        return change
    }

    /// Make the columns exactly this setup (a preset): the count and every column. Returns the sessions that no longer exist.
    @discardableResult
    func apply(_ setup: WatchSetup) -> [String] {
        let gone = layout.apply(setup, isGone: isGone)
        dropDeadBoxes()
        layoutChanged()
        objectWillChange.send()
        return gone
    }

    /// Free the columns whose session no longer exists (a remembered setup read when Watch turns on). Returns those sessions.
    @discardableResult
    func pruneGone() -> [String] {
        var gone: [String] = []
        for i in layout.slots.indices {
            if let c = layout.slots[i], isGone(c.session) { gone.append(c.session); layout.close(i); dropPane(c.id) }
        }
        if !gone.isEmpty { layoutChanged(forgetting: gone); objectWillChange.send() }
        return gone
    }

    private func dropDeadBoxes() {
        let alive = Set(layout.slots.compactMap { $0?.id })
        for id in panes.keys where !alive.contains(id) { dropPane(id) }
    }

    // MARK: focus: hiding a column's content, and the cue

    func isHidden(_ column: WatchColumn) -> Bool { attention.isHidden(column.session) }
    func cue(_ column: WatchColumn) -> WatchCue? { attention.cue(for: column.session) }
    func cueTime(_ column: WatchColumn) -> Date? { attention.cueTime(for: column.session) }
    /// The replies that arrived while the column was hidden (turns that ended), counted from when it was hidden; 0 once it is shown.
    func pending(_ column: WatchColumn) -> Int { attention.pending(for: column.session) }
    /// How the strip says it: "1 reply", "3 replies", "99+ replies" (the pill must stay narrow enough for the time and the button).
    static func pendingText(_ n: Int) -> String { n == 1 ? "1 reply" : n > 99 ? "99+ replies" : "\(n) replies" }
    var hiddenCount: Int { layout.slots.compactMap { $0 }.filter { attention.isHidden($0.session) }.count }

    /// Hide the content of a column (blur it, so it does not pull the eye), or show it again by the same control. Showing a column that holds a cue lands it on the
    /// reply the finished turn ended with. Returns whether the column is hidden now (nil: no such column).
    @discardableResult
    func toggleHidden(column index: Int) -> Bool? {
        guard layout.slots.indices.contains(index), let column = layout.slots[index] else { return nil }
        if attention.isHidden(column.session) {
            let cue = attention.show(column.session)
            persistAttention()
            reveal(column, landing: cue != nil)
            armSettle()
            objectWillChange.send()
            return false
        }
        attention.hide(column.session, state: stateOf(column.session))
        persistAttention()
        panes[column.id]?.setContentHidden(true)
        armSettle()
        objectWillChange.send()
        return true
    }

    /// This column is the only one on screen: it is shown and every other column holds a hidden state (and there is another column to hide).
    func isFocused(column index: Int) -> Bool {
        guard layout.slots.indices.contains(index), let me = layout.slots[index] else { return false }
        let others = layout.slots.enumerated().filter { $0.offset != index }.compactMap { $0.element }
        return !others.isEmpty && !attention.isHidden(me.session) && others.allSatisfy { attention.isHidden($0.session) }
    }

    /// Put this column on its own: hide every other column (the same hide as the eye button, so each keeps its cue rules and is kept across a quit) and show this one. Pressed again while
    /// it is the only one on screen, it shows the others again (a cue a hidden column holds lands it on that turn's last reply, as showing it by hand does). Returns whether this column
    /// is on its own now; nil when there is nothing to hide (a single column, or no such column).
    @discardableResult
    func focusColumn(_ index: Int) -> Bool? {
        guard layout.slots.indices.contains(index), let me = layout.slots[index] else { return nil }
        let others = layout.slots.enumerated().filter { $0.offset != index && $0.element != nil }.map(\.offset)
        guard !others.isEmpty else { return nil }
        if isFocused(column: index) {
            for i in others where layout.slots[i].map({ attention.isHidden($0.session) }) ?? false { toggleHidden(column: i) }
            return false
        }
        for i in others where !(layout.slots[i].map({ attention.isHidden($0.session) }) ?? true) { toggleHidden(column: i) }
        if attention.isHidden(me.session) { toggleHidden(column: index) }
        return true
    }

    private func reveal(_ column: WatchColumn, landing land: Bool) {
        if ext.ownsColumn(column.session) { if land { ext.columnLand(column.session) }; return }
        guard let b = panes[column.id] else { return }      // Watch is off: the page is made hidden or shown by what the session holds when Watch turns on
        guard land else { b.setContentHidden(false); return }
        let id = column.id
        landing.insert(id)
        b.landOnLastReply(session: column.session) { [weak self, weak b] in
            self?.landing.remove(id)
            b?.setContentHidden(self?.attention.isHidden(column.session) ?? false)
        }
    }

    /// Look at the hidden sessions' states (the app calls this when the agents' states may have changed): a turn that has ended raises the cue.
    func observeStates() {
        guard !attention.isEmpty else { return }
        let t = now()
        var raised: [String] = []
        for s in attention.holds.keys.sorted() where attention.observe(s, state: stateOf(s), now: t, startedBy: startedBy) { raised.append(s) }
        cuesRaised(raised)
        armSettle()
    }

    private func cuesRaised(_ sessions: [String]) {
        guard !sessions.isEmpty else { return }
        for s in sessions { if let i = layout.index(of: s), let c = layout.slots[i] { flashes[c.id, default: 0] += 1 } }
        persistAttention()
        objectWillChange.send()
    }

    /// A session that stopped working is looked at again once it has stayed stopped long enough to count as the end of its turn.
    private func armSettle() {
        settleWork?.cancel(); settleWork = nil
        guard let due = attention.nextSettle else { return }
        let w = DispatchWorkItem { [weak self] in self?.observeStates() }
        settleWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, due.timeIntervalSince(now()) + 0.05), execute: w)
    }

    // MARK: presets

    func savePreset(name: String) -> WatchSetups.SaveResult {
        let r = setups.savePreset(name: name, setup: layout.setup)
        if case .refused = r { return r }
        persistSetups(); objectWillChange.send()
        return r
    }

    func renamePreset(id: String, to name: String) -> WatchSetups.Refusal? {
        let r = setups.renamePreset(id: id, to: name)
        if r == nil { persistSetups(); objectWillChange.send() }
        return r
    }

    @discardableResult
    func deletePreset(id: String) -> Bool {
        guard setups.deletePreset(id: id) else { return false }
        persistSetups(); objectWillChange.send()
        return true
    }

    /// Forget every remembered setup and preset and empty the columns (the count stays as it is): a check's clean start.
    func forgetEverything() {
        setups = WatchSetups()
        defaults.removeObject(forKey: WatchModel.setupsKey)
        emptyColumns()
    }

    /// Close every column (the presets and the other counts' setups stay).
    func emptyColumns() {
        let before = layout.sessions
        for i in layout.slots.indices { layout.close(i) }
        dropDeadBoxes()
        layoutChanged(forgetting: before)
        objectWillChange.send()
    }

    /// Fill the free columns when Watch turns on, or when there are more columns: the first candidate is the one on screen.
    func fill(with candidates: [String]) {
        layout.fill(with: candidates.filter { WatchSetup.validSession($0) })
        layoutChanged()
        objectWillChange.send()
    }

    private func dropPane(_ id: Int) {
        panes.removeValue(forKey: id)?.letGo()
    }

    func reloadAll() { panes.values.forEach { $0.reload() } }
}
