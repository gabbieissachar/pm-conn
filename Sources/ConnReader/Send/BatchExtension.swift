// The bar's batch (slice D2, ROADMAP N137): **Add** puts the comment in the box, with its pointer chip, into a list above the box instead of sending
// it; the person can point at several replies, write a comment on each, and send them all as one numbered message (`DocBatch.join`). The list is kept
// per conversation like the draft. What a send carries leaves the list when the send starts and comes back, ahead of anything added since, when the
// text did not go (a refusal, no connection, an upload that failed); a message that may have gone is not put back. When the box holds words or a pointer
// by then, the words that were in it go last in the list, batch or not (the page's `takeSentFromComposer`). Nothing is ever dropped by a failed or
// undone send.
// A command goes alone: it cannot join a batch, and a batch cannot go with one.
import SwiftUI
import Combine

@MainActor public final class BatchExtension: ObservableObject, BarExtension {
    /// The comments of the conversation on screen, in the order they will be sent.
    @Published public private(set) var items: [BatchItem] = []
    /// The list is open (it stays folded unless the person opens it, so a batch does not take the conversation's room).
    @Published public var open = false
    /// Clear all was pressed once: a second press removes the batch (it never removes more than was asked about).
    @Published public private(set) var clearArmed = false
    public static let clearAskSeconds: Double = 6
    /// The most comments one batch holds.
    public static let maxItems = 50

    private weak var bar: MessageBarModel?
    private var store: BatchStore?
    private var taken: [String: [BatchItem]] = [:]
    /// What the held message was made from, by value, from the press to the end of its Undo window.
    private var composedFrom: [String: [BatchItem]] = [:]
    /// Where the comment Edit took into the box goes back to on the next Add or Send, by conversation (the page keeps it with the draft). Part of the
    /// box, so the bars that share a hold share it; kept for as long as the app runs.
    private var editing: [String: Int] {
        get { bar?.hold.editing ?? [:] }
        set { bar?.hold.editing = newValue }
    }
    /// The place a message on its way had, to give back if it does not go.
    private var sentPlace: [String: Int?] = [:]
    private var armed: (conversation: String, items: [BatchItem], timer: Int)?
    private var hooked = false
    private var redrawSub: AnyCancellable?

    public init() {}

    public func attach(to bar: MessageBarModel) {
        self.bar = bar
        redrawSub = objectWillChange.sink { [weak bar] _ in bar?.redraw() }
        store = BatchStore(storage: bar.drafts.storage)
        reload()
        guard !hooked else { return }
        hooked = true
        // Cmd+Enter or Ctrl+Enter adds the comment (the page's key).
        bar.keyHooks.append { [weak self] key in
            guard key == .addEnter, let self else { return false }
            _ = self.add()
            return true
        }
    }

    // MARK: Reading

    /// Where the conversation on screen keeps its list.
    private var conversation: String? { bar?.home }
    private func reload() {
        let now = conversation.flatMap { store?.items($0) } ?? []
        if now != items { items = now }
        if now.isEmpty { open = false; disarm() }
    }

    /// The comments the store holds now. Another bar on the same conversation (a Watch column next to the Reader column) shares the store, so what a
    /// message is made of and what a send takes is read here, never from the cached `items`, which only the list draws from.
    private func current() -> [BatchItem] { conversation.flatMap { store?.items($0) } ?? [] }

    /// The Add button is on when there are words and nothing is held or on its way; the key and a new Reply still add while one is on its way (`add`).
    public var canAdd: Bool {
        guard let bar else { return false }
        return bar.boxEnabled && !bar.isHeld && !bar.flight && !bar.sendingHere && !bar.typed.isEmpty && !SendRules.isCommand(bar.typed)
    }

    /// Edit is off while a message is held (the page's `editItem`) and while dictation is writing into the box (slice D3).
    public var canEdit: Bool { bar.map { !$0.isHeld && !$0.dictating } ?? false }

    /// The list line for a comment: what it is about, from the pointer as it will be sent.
    public func rows() -> [BatchRow] {
        let parts = items.map(\.part)
        let runs = DocBatch.runs(parts)
        var rows: [BatchRow] = []
        for (i, item) in items.enumerated() {
            let run = runs.first { $0.from <= i && i <= $0.to }
            var about: String
            if let run, let t = DocBatch.target(parts[i]) { about = DocBatch.label(t.detail, kind: run.kind) }
            else if !item.pointer.isEmpty { about = Self.about(item.pointer) }
            else { about = "Plain message" }
            if about.isEmpty { about = "Plain message" }
            rows.append(BatchRow(index: i, about: about, typed: item.typed, heading: run.flatMap { $0.from == i ? $0.text : nil }, headingTitle: run?.title ?? ""))
        }
        return rows
    }

    /// A pointer without its `[From ...]` note and the closing colon, for the list: `Re your reply at 14:02 ("Plan")`.
    static func about(_ pointer: String) -> String {
        var s = pointer
        if s.hasPrefix("[From "), let end = s.firstIndex(of: "]") { s = String(s[s.index(after: end)...]).trimmingCharacters(in: .whitespaces) }
        if s.hasSuffix(": ") { s.removeLast(2) } else if s.hasSuffix(":") { s.removeLast() }
        return s
    }

    /// Where the comment in the box goes among `count` kept ones: its old place while it is being edited, else last.
    private func boxPlace(_ count: Int) -> Int { conversation.flatMap { editing[$0] }.map { min($0, count) } ?? count }

    /// The number the comment in the box goes out under.
    public var boxNumber: Int { boxPlace(items.count) + 1 }

    /// The comment in the box as a part of the message.
    private func boxPart(_ bar: MessageBarModel) -> BatchPart? {
        let typed = bar.typed
        guard !typed.isEmpty else { return nil }
        guard let t = bar.target, !SendRules.isCommand(typed) else { return BatchPart(pointer: "", bare: "", typed: typed) }
        return BatchPart(pointer: t.pointer, bare: t.bare ?? t.pointer, typed: typed)
    }

    // MARK: Actions

    /// Moves the box's comment, with its pointer, into the batch and empties the box. False when there is nothing to add. It works while a message is
    /// on its way, as the page's `addToBatch` does: only the Undo window stops it.
    @discardableResult public func add() -> Bool {
        guard let bar, let c = conversation, let store, !bar.isHeld else { return false }
        // Add while dictation is writing stops it or waits for it, as Send does (slice D3).
        if bar.takenByExtension() { return false }
        let typed = bar.typed
        guard !typed.isEmpty else { return false }
        if SendRules.isCommand(typed) { bar.notify("A command goes on its own, so it cannot join a batch.", isError: true); return false }
        // The store is the truth (another bar on this conversation shares it): the cap and the new list come from it, not from the list on screen.
        let stored = store.items(c)
        if stored.count >= Self.maxItems { reload(); bar.notify("A batch holds at most \(Self.maxItems) comments. Send them, or remove some.", isError: true); return false }
        let t = bar.target
        let item = BatchItem(title: t?.title ?? "Message", passage: t?.passage ?? "", typed: typed, pointer: t?.pointer ?? "", bare: t.map { $0.bare ?? $0.pointer } ?? "")
        var list = stored
        list.insert(item, at: boxPlace(stored.count))
        editing[c] = nil
        store.put(c, list)
        bar.emptyBox()
        reload()
        bar.notify("Added to the batch (\(list.count)). Send sends them all.")
        return true
    }

    /// Edit: the comment leaves the list and is back in the box with its pointer; the next Add or Send puts it back where it was.
    public func edit(at index: Int) {
        guard canEdit, let bar, let c = conversation, let store, items.indices.contains(index) else { return }
        guard bar.typed.isEmpty else { bar.notify("Add or clear what is in the box first.", isError: true); return }
        let item = items[index]
        var list = store.items(c)
        let found: Int? = list.indices.contains(index) && list[index] == item ? index : list.firstIndex(of: item)
        guard let at = found else { reload(); return }
        list.remove(at: at)
        if list.isEmpty { store.drop(c) } else { store.put(c, list) }
        editing[c] = at
        reload()
        let target = item.pointer.isEmpty ? nil : DraftTarget(title: item.title, pointer: item.pointer, passage: item.passage, bare: item.bare.isEmpty ? nil : item.bare)
        bar.fillBox(item.typed, target: target)
    }

    public func remove(at index: Int) {
        guard let bar, let c = conversation, let store, !bar.isHeld, items.indices.contains(index) else { return }
        // The comment the person pointed at, taken out by value: another bar may have changed the list since it was drawn.
        let item = items[index]
        var list = store.items(c)
        if list.indices.contains(index), list[index] == item { list.remove(at: index) }
        else if let i = list.firstIndex(of: item) { list.remove(at: i) }
        if list.isEmpty { store.drop(c) } else { store.put(c, list) }
        if let place = editing[c], place > index { editing[c] = place - 1 }
        reload()
        bar.listChanged()
    }

    /// Clear all: the first press asks (the button says "Remove all 3?"), the second removes the batch.
    public func clear() {
        guard let bar, let c = conversation, let store, !bar.isHeld, !items.isEmpty else { return }
        if let a = armed, a.conversation == c, a.items == items {
            bar.clock.cancel(a.timer); armed = nil; clearArmed = false
            // Only what was asked about goes: a comment another bar added since stays.
            var list = store.items(c)
            for item in a.items { if let i = list.firstIndex(of: item) { list.remove(at: i) } }
            if list.isEmpty { store.drop(c) } else { store.put(c, list) }
            editing[c] = nil
            reload()
            bar.listChanged()
            return
        }
        disarm()
        let timer = bar.clock.after(Self.clearAskSeconds) { [weak self] in self?.disarm() }
        armed = (c, items, timer)
        clearArmed = true
    }

    /// Keep: the batch stays.
    public func disarm() {
        if let a = armed { bar?.clock.cancel(a.timer) }
        armed = nil
        if clearArmed { clearArmed = false }
    }

    // MARK: BarExtension

    public func transform(_ message: OutgoingMessage, in bar: MessageBarModel) -> OutgoingMessage {
        let list = current()
        guard !list.isEmpty, !SendRules.isCommand(bar.typed) else { return message }
        var parts = list.map(\.part)
        if let box = boxPart(bar) { parts.insert(box, at: boxPlace(parts.count)) }
        var out = message
        out.text = DocBatch.join(parts)
        return out
    }

    public func carriesContent(in bar: MessageBarModel) -> Bool { !current().isEmpty }

    /// The box changed: the list is read again, so a comment another bar added or sent is seen here too.
    public func boxChanged(in bar: MessageBarModel) { reload() }

    public func blockReason(in bar: MessageBarModel) -> String? {
        !current().isEmpty && SendRules.isCommand(bar.typed) ? "A command goes on its own: send the batch first, or clear it." : nil
    }

    public func conversationChanged(to entry: LiveIndex.Entry?, in bar: MessageBarModel) {
        if let entry, let store, let home = bar.home {
            for id in bar.hold.family(of: bar.idsHere) where id != home {
                store.move(from: id, to: home)
                if let place = editing.removeValue(forKey: id) { editing[home] = place }
            }
            // What this bar keeps about its own message follows the id the bar knows it by.
            for id in entry.ids where id != entry.id {
                if let t = taken.removeValue(forKey: id) { taken[entry.id] = t + (taken[entry.id] ?? []) }
                if let c = composedFrom.removeValue(forKey: id) { composedFrom[entry.id] = c }
                if let place = sentPlace.removeValue(forKey: id) { sentPlace.updateValue(place, forKey: entry.id) }
            }
        }
        if armed?.conversation != conversation { disarm() }
        reload()
    }

    /// Pointing at another reply while a comment on the last one is typed: the comment joins the batch first, so it is not lost.
    /// The line says so in the page's words (`openDock`).
    public func willPoint(in bar: MessageBarModel) {
        guard bar.target != nil, !bar.typed.isEmpty, !SendRules.isCommand(bar.typed) else { return }
        if add() { bar.notify("The last comment went into the batch (\(items.count)).") }
    }

    public func messageHeld(_ message: OutgoingMessage, conversation: String, in bar: MessageBarModel) {
        let used = SendRules.isCommand(bar.typed) ? [] : (store?.items(bar.home(for: conversation)) ?? [])
        if used.isEmpty { composedFrom.removeValue(forKey: conversation) } else { composedFrom[conversation] = used }
    }

    /// The message leaves with exactly the comments it was made from: one added since (by another bar on this conversation) stays in the list, and
    /// one another bar removed during the window is not removed twice.
    public func sendStarted(conversation: String, in bar: MessageBarModel) {
        let home = bar.home(for: conversation)
        // The box's comment has left with the message: its old place with it.
        sentPlace.updateValue(editing.removeValue(forKey: home), forKey: conversation)
        guard let store, let used = composedFrom.removeValue(forKey: conversation), !used.isEmpty else { return }
        var list = store.items(home)
        for item in used { if let i = list.firstIndex(of: item) { list.remove(at: i) } }
        store.put(home, list)
        taken[conversation] = used
        reload()
    }

    /// The box is taken, so the sent words become the last comment, with no pointer, whether or not the message was a batch's. A message with no
    /// words adds none.
    public func keepUnsent(_ words: String, conversation: String, in bar: MessageBarModel) -> Bool {
        guard let store else { return false }
        let home = bar.home(for: conversation)
        sentPlace.removeValue(forKey: conversation)
        if !words.isEmpty { store.put(home, store.items(home) + [BatchItem(typed: words)]) }
        reload()
        return true
    }

    /// A comment in the list went with no part of the message: what it took left the list when it started. A command goes alone and joins no batch.
    public func holdsMore(than sent: OutgoingMessage, conversation: String, in bar: MessageBarModel) -> Bool {
        !SendRules.isCommand(sent.text) && !(store?.items(bar.home(for: conversation)) ?? []).isEmpty
    }

    public func sendFinished(_ outcome: SendOutcome, putBack: Bool, conversation: String, in bar: MessageBarModel) {
        let home = bar.home(for: conversation)
        if let place = sentPlace.removeValue(forKey: conversation), putBack { editing[home] = place }
        guard let list = taken.removeValue(forKey: conversation), let store else { return }
        if putBack { store.put(home, list + store.items(home)) }
        reload()
    }

    public func accessory(for bar: MessageBarModel) -> AnyView? {
        guard !bar.heldHere, bar.commandOpen.isEmpty else { return nil }
        return AnyView(BatchAddButton(batch: self, bar: bar))
    }

    public func view(in slot: BarSlot, for bar: MessageBarModel) -> AnyView? {
        guard slot == .aboveChip, !items.isEmpty else { return nil }
        return AnyView(BatchListView(batch: self, bar: bar))
    }
}

/// One line of the batch list.
public struct BatchRow: Equatable, Sendable {
    public var index: Int
    /// What the comment is about (`Section "Goals"`, `The part "x"`, `Re your reply at 14:02 ("Plan")`, `Plain message`).
    public var about: String
    public var typed: String
    /// The line above the first comment of a run about one object, or nil.
    public var heading: String?
    public var headingTitle: String
}
