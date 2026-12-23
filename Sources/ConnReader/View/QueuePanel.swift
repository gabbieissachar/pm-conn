// The Queue panel (slice C3), as the page's: this conversation's replies set aside to read later, oldest first, each with its place, time and first
// lines, Done beside it, and Clear all (Undo brings them back). A tap goes to the reply and keeps it queued: only Done takes it off. A queued reply the
// conversation no longer holds stays last until it is Done, so nothing leaves the queue unseen. Foundation and SwiftUI only: macOS and iOS.
import SwiftUI

struct QueuePanel: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var marks: MarksModel

    struct Row: Identifiable {
        enum State { case here, hidden, gone, loading }
        let item: QueueItem
        let turn: Turn?
        let state: State
        var id: String { item.key }
    }

    /// The queue as the conversation on screen can show it: the replies that are here first, in the queue's order, the ones it no longer has last.
    private var rows: [Row] {
        let made = marks.queueHere.map { i -> Row in
            guard let t = model.turn(i.uid), !t.reply.isEmpty else { return Row(item: i, turn: nil, state: model.whole ? .gone : .loading) }
            return Row(item: i, turn: t, state: marks.isHiddenHere(uid: i.uid, part: .reply) ? .hidden : .here)
        }
        return made.filter { $0.state != .gone } + made.filter { $0.state == .gone }
    }

    var body: some View {
        let list = rows
        MarksCard(title: list.isEmpty ? "Queue" : "Queue \u{00B7} \(list.count) to go through, oldest first", identifier: "native-reader-queue-panel", close: marks.closePanel) {
            if !marks.canWrite { MarksNote(text: MarksModel.writesOffText) }
            if let why = marks.unreadText { MarksNote(text: why) }
            if list.isEmpty {
                if marks.unreadText == nil {
                    MarksNote(text: "Nothing queued in this conversation. Queue on a reply sets it aside here, to come back to; Done takes it off.")
                }
            } else {
                if list.count > 1 {
                    HStack { Spacer(); Button("Clear all") { Task { await marks.clearQueue() } }.buttonStyle(.borderless).font(.system(size: 11)).disabled(!marks.canWrite).accessibilityIdentifier("native-reader-queue-clear") }
                        .padding(.horizontal, 12).padding(.top, 8)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { n, r in
                            let when = TurnTextMaker.when(r.turn.map { $0.replyAt ?? $0.at } ?? r.item.at)
                            let meta = "\(n + 1) \u{00B7} Reply" + (when.isEmpty ? "" : " \u{00B7} " + when) + (r.state == .hidden ? " \u{00B7} hidden" : "")
                            let words: String = {
                                switch r.state {
                                case .gone: return "No longer in this conversation: older than the reader keeps, or left with a compaction. Done takes it off."
                                case .loading: return "Loading the conversation\u{2026}"
                                default: return MarksStore.snippet(r.turn?.reply ?? "")
                                }
                            }()
                            MarksRow(meta: meta, line: words, dim: r.state == .gone || r.state == .loading, identifier: "native-reader-queue-row", tap: r.turn == nil ? nil : { marks.open(r.item) }) {
                                Button("Done") { Task { await marks.done(r.item.key) } }.disabled(!marks.canWrite).accessibilityIdentifier("native-reader-queue-done")
                            }
                            Divider()
                        }
                    }
                }
            }
        }
    }
}
