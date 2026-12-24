// A Watch column that shows its conversation in the native reader instead of a web view (ROADMAP N140, README "The native reader"). One `ReaderModel` per column: its
// own text view, its own turns and its own look at the reader's index while the column is on screen. The Watch rules (placement, hide, the cue, keeping the column when
// Watch ends) reach it through `WatchPane`, as they reach a web column.
import SwiftUI
import ConnCore
import ConnReader

@MainActor
final class NativeColumnPane: ObservableObject, WatchPane {
    let model: ReaderModel
    /// The column's content is hidden: blurred, and it takes no click or key. Set when the pane is made, so a column that is made hidden is never drawn readable.
    @Published private(set) var contentHidden: Bool
    var onUse: (() -> Void)?
    /// A link to another session in the column's text (slice C5's link, wired by slice E2): the session, no reply, and whether Cmd was held.
    var onSessionLink: ((String, String?, Bool) -> Void)?
    /// A pin of another conversation was tapped in the column's Pins panel: the session, the turn and whether the pinned part is hidden. false when
    /// no column could take it.
    var onPinElsewhere: ((String, String, Bool) -> Bool)?
    private(set) var released = false
    /// How many times the column was put on its newest reply, and how many pages of it were shown (test hooks).
    private(set) var landings = 0

    var shownSession: String? { model.session }

    init(model: ReaderModel, session: String, message: String?, hidden: Bool) {
        self.model = model
        contentHidden = hidden
        // A column's conversation is chosen in the Watch bar and its model has no writer: no picker, no star (slice C2).
        model.hasPicker = false
        model.watchTextUse { [weak self] in self?.onUse?() }
        // The model draws a session name as a link only while it has a door (`sessionIndex()`): both doors go to the Watch model's rule through `onSessionLink`.
        model.bar?.onUse = { [weak self] in self?.onUse?() }
        model.onOpenSession = { [weak self] id in self?.onSessionLink?(id, nil, false) }
        model.onOpenSessionInReader = { [weak self] id in self?.onSessionLink?(id, nil, true) }
        model.marks.openElsewhere = { [weak self] id, turn, hidden in self?.onPinElsewhere?(id, turn, hidden) ?? false }
        model.show(session: session, message: message)
    }

    func show(session: String, message: String?, reload: Bool) {
        guard !released else { return }
        // Another conversation takes the column (`reload`): a permission answer still in its Undo window is taken back, as the web column's dies with its page (Q11).
        if reload { model.takeBackHeldAnswer() }
        // A different session drops the old conversation's turns before the new one loads (`ReaderModel.show`); the same one only moves to the turn.
        model.show(session: session, message: message)
    }

    func setContentHidden(_ on: Bool) {
        guard !released, contentHidden != on else { return }
        contentHidden = on
        // An open Pins, Queue or Sheet panel would sit under the cover with the keys still on it.
        if on { model.resignTextFocus(); model.marks.closePanel(); model.sheetFix.closePanel() }
    }

    func landOnLastReply(session: String, then: @escaping () -> Void) { land(attempt: 0, then: then) }

    private func land(attempt: Int, then: @escaping () -> Void) {
        guard !released else { then(); return }
        if model.phase == .ready {
            model.scrollToNewest()
            landings += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { then() }
            return
        }
        guard attempt < 12 else { then(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.land(attempt: attempt + 1, then: then) ?? then() }
    }

    func reload() { if !released { model.reload() } }

    func letGo() {
        released = true
        onUse = nil
        onSessionLink = nil
        onPinElsewhere = nil
        model.marks.openElsewhere = nil
        model.watchTextUse(nil)
        model.bar?.onUse = nil
        // A message typed here and still in its Undo window goes back to the box: the web column's page dies with its timer, so a closed column sends
        // nothing either. One another bar holds for the same conversation is not this column's to take back.
        model.bar?.withdraw()
        model.release()
        model.onOpenSession = nil
        model.onOpenSessionInReader = nil
    }
}

/// One native column's content, with the same hidden and privacy states as the web column.
struct NativeWatchPane: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var pane: NativeColumnPane

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ZStack {
                    ReaderView(model: pane.model, drawsBar: false)
                        .allowsHitTesting(!pane.contentHidden)
                        .accessibilityHidden(pane.contentHidden)
                    // SwiftUI's own blur does not reach the AppKit text view, so the content is covered: a material (it blurs what is behind it in a window on screen) under a strong tint
                    // of the window's colour (so the words are unreadable in any state of the window, as in a picture taken of an inactive one). The cover also takes the clicks.
                    if pane.contentHidden {
                        ZStack {
                            Rectangle().fill(.regularMaterial)
                            Rectangle().fill(Color(nsColor: .windowBackgroundColor).opacity(0.82))
                        }
                        .accessibilityIdentifier("watch-native-cover")
                    }
                }
                // The message bar is under the cover, not in it: a hidden column can still be sent a message, as the web page's can (ROADMAP N140).
                MessageBarSlot(model: pane.model)
            }
            if app.privacy { Rectangle().fill(Color(nsColor: .windowBackgroundColor)); Label("Privacy mode", systemImage: "eye.slash").foregroundStyle(.secondary) }
        }
        .accessibilityIdentifier("watch-native-pane")
        // Privacy covers the bar and its mic too: dictation must not go on under it.
        .onChange(of: app.privacy, initial: true) { _, on in pane.model.bar?.dictation?.covered = on }
    }
}
