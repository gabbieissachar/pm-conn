// The Pins panel (slice C3), as the page's: this conversation's pins or every conversation's, newest pinned first, each with who and when, the owner's
// short label or the first line that says something, Edit (one line, 80 characters) and Unpin. A tap goes to the turn, in another conversation too.
// Up to 1,000 pins stay lazy. Writes off: Edit and Unpin are disabled and say why. A list that could not be read says so, never "nothing pinned".
// Foundation and SwiftUI only: macOS and iOS.
import SwiftUI

struct PinsPanel: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var marks: MarksModel
    @State private var editing: String?
    @State private var draft = ""

    /// A pin and where it can be read: its turn when the conversation on screen holds it.
    struct Row: Identifiable {
        let pin: Mark
        let turn: Turn?
        let order: Int
        // This Mac's pin and a far one can name one key: each is its own row.
        var id: String { (pin.machine ?? "") + "/" + pin.key }
    }

    private var rows: [Row] {
        let order = Dictionary(model.controller.uids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let here = marks.pinsHere
        func row(_ pin: Mark, held: Bool) -> Row { Row(pin: pin, turn: held ? model.turn(pin.uid) : nil, order: order[pin.uid] ?? Int.max) }
        if marks.pinsOfEveryConversation { return marks.store.pins.map { row($0, held: here.contains($0)) } }
        // Newest pinned first; pins of one moment keep the conversation's reading order.
        return here.map { row($0, held: true) }.sorted { a, b in
            a.pin.stamp != b.pin.stamp ? a.pin.stamp > b.pin.stamp : a.order != b.order ? a.order < b.order : a.pin.at < b.pin.at
        }
    }

    /// The conversation a pin is in, led by its machine's name when that is not this Mac.
    private func title(of pin: Mark) -> String {
        let e = model.conversations.first { ($0.id == pin.conv || $0.ids.contains(pin.conv)) && MarksStore.counts(pin, on: $0.machine) }
        let name = e.map { $0.pane ?? String($0.id.prefix(8)) } ?? "session " + pin.conv.prefix(8)
        return (e?.machine ?? pin.machine).map { FarRules.label(of: $0, in: model.machines) + " \u{00B7} " + name } ?? name
    }

    private func meta(_ r: Row) -> String {
        let p = r.pin
        let who: String
        let at: Double?
        if let t = r.turn {
            who = p.part == .reply ? "Reply" : (t.who == "You" ? "You" : t.who)
            at = p.part == .reply ? (t.replyAt ?? t.at) : t.at
        } else { who = p.part == .reply ? "Reply" : "Message"; at = p.at }
        let when = TurnTextMaker.when(at)
        return [who, when.isEmpty ? nil : when, marks.pinsOfEveryConversation ? title(of: p) : nil].compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    private func line(_ r: Row) -> String {
        guard let t = r.turn else { return (r.pin.description?.isEmpty == false ? r.pin.description : nil) ?? "Open it to read it" }
        return MarksStore.description(of: r.pin, text: r.pin.part == .reply ? t.reply : t.message)
    }

    var body: some View {
        let shown = rows
        let hereCount = marks.pinsHere.count
        MarksCard(title: "Pins", identifier: "native-reader-pins-panel", close: marks.closePanel) {
            // Shorter words where a narrow Watch column has no room for the full ones.
            ViewThatFits(in: .horizontal) {
                scope("This conversation \u{00B7} \(hereCount)", "All conversations \u{00B7} \(marks.store.pins.count)")
                scope("This one \u{00B7} \(hereCount)", "All \u{00B7} \(marks.store.pins.count)")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            if !marks.canWrite { MarksNote(text: MarksModel.writesOffText) }
            if let why = marks.unreadText { MarksNote(text: why) }
            if shown.isEmpty {
                if marks.unreadText == nil {
                    MarksNote(text: marks.store.pins.isEmpty ? "Nothing pinned yet. Pin on a message or a reply keeps it here." : "Nothing pinned in this conversation. All conversations lists the others.")
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(shown) { r in
                            VStack(alignment: .leading, spacing: 0) {
                                MarksRow(meta: meta(r), line: line(r), dim: r.turn == nil, identifier: "native-reader-pin-row", tap: { marks.open(r.pin) }) {
                                    if editing != r.id { Button("Edit") { draft = r.pin.description ?? ""; editing = r.id }.disabled(!marks.canWrite).accessibilityIdentifier("native-reader-pin-edit") }
                                    Button("Unpin") { Task { await marks.unpin(r.pin) } }.disabled(!marks.canWrite).accessibilityIdentifier("native-reader-pin-unpin")
                                }
                                if editing == r.id { editor(r.pin) }
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }

    /// The switch between this conversation's pins and every conversation's.
    private func scope(_ here: String, _ all: String) -> some View {
        Picker("", selection: $marks.pinsOfEveryConversation) {
            Text(here).tag(false)
            Text(all).tag(true)
        }
        .pickerStyle(.segmented).labelsHidden()
    }

    private func editor(_ p: Mark) -> some View {
        HStack(spacing: 8) {
            TextField("Short description (optional)", text: $draft)
                .textFieldStyle(.roundedBorder).font(.system(size: 12))
                .onChange(of: draft) { _, new in if MarksStore.units(new) > MarksStore.maxDescription { draft = MarksStore.clipped(new) } }
                .onSubmit { save(p) }
                .accessibilityIdentifier("native-reader-pin-description")
            Button("Save") { save(p) }.buttonStyle(.borderless).font(.system(size: 11))
            Button("Cancel") { editing = nil }.buttonStyle(.borderless).font(.system(size: 11))
        }
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    private func save(_ p: Mark) {
        Task { if await marks.describe(p, draft) { editing = nil } }
    }
}
