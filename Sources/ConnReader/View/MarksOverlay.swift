// What slice C3 draws over the conversation: the panel that is open (Pins or Queue), and the notice line (what a change did, or why it did not,
// with Undo). A card in the reader's middle layer, like the step sheet: top right under the header on the Mac, a bottom sheet on the iPhone. Also the
// header's three icon buttons (`ReaderHeader.swift`, folded) and the pieces the panels share. Foundation and SwiftUI only: macOS and iOS.
import SwiftUI

/// The fill of a card: the window's own background in both appearances.
private var cardFill: Color {
    #if os(macOS)
    Color(nsColor: .windowBackgroundColor)
    #else
    Color(uiColor: .systemBackground)
    #endif
}

/// A panel's frame: a title, Close, and the content in a column of a fixed width on the Mac (the whole width on the iPhone). On the 4 pt grid.
struct MarksCard<Content: View>: View {
    let title: String
    let identifier: String
    let close: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 4)
                Button("Close", action: close).buttonStyle(.borderless).keyboardShortcut(.cancelAction).accessibilityIdentifier(identifier + "-close")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            content()
        }
        #if os(macOS)
        .frame(maxWidth: 360)  // narrower in a narrow Watch column (300 pt at least)
        .frame(maxHeight: 420)
        #else
        .frame(maxWidth: .infinity)
        .frame(maxHeight: 460)
        #endif
        .background(cardFill)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.gray.opacity(0.35), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        .accessibilityIdentifier(identifier)
    }
}

/// One row of a list: what it is and when on one line, its words on the next, and the buttons at the right. A tap on the words goes to the mark.
struct MarksRow<Actions: View>: View {
    let meta: String
    let line: String
    var dim = false
    var identifier = ""
    let tap: (() -> Void)?
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button { tap?() } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(meta).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    Text(line).font(.system(size: 13)).lineLimit(1).foregroundStyle(dim ? Color.secondary : Color.primary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(tap == nil)
            .accessibilityIdentifier(identifier)
            HStack(spacing: 8) { actions() }.buttonStyle(.borderless).font(.system(size: 11)).fixedSize()
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

/// A one-line note in a panel (an empty list, or why a control is off).
struct MarksNote: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8)
    }
}

/// The panel on show and the notice, over the conversation.
struct MarksOverlay: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var marks: MarksModel

    init(model: ReaderModel) { self.model = model; marks = model.marks }

    private var anchor: Alignment {
        #if os(macOS)
        .topTrailing
        #else
        .bottom
        #endif
    }

    var body: some View {
        ZStack {
            if let panel = marks.panel {
                ZStack(alignment: anchor) {
                    Color.black.opacity(0.12).contentShape(Rectangle()).onTapGesture { marks.closePanel() }.accessibilityHidden(true)
                    Group {
                        switch panel {
                        case .pins: PinsPanel(model: model, marks: marks)
                        case .queue: QueuePanel(model: model, marks: marks)
                        }
                    }
                    .padding(8)
                }
                .transition(.opacity)
            }
            SheetFixPanel(model: model)  // Q9: the Sheet button's panel, in the same place
            if let n = marks.notice {
                // The page's toast sits at the bottom, centred (`.undo-toast`); an error keeps the full-width card. Either is above the message bar, which is not part of this view.
                VStack { Spacer(); HStack { Spacer(minLength: 0); MarksNoticeView(notice: n, marks: marks); Spacer(minLength: 0) }.padding(.horizontal, n.isError ? 12 : 16).padding(.bottom, n.isError ? 12 : 14) }
            }
        }
    }
}

struct MarksNoticeView: View {
    let notice: MarksModel.Notice
    @ObservedObject var marks: MarksModel

    var body: some View {
        if notice.isError { card } else { toast }
    }

    /// The page's toast (`.undo-toast`): the ink for its fill and the paper for its words, 14 pt, fully round, the Undo as an outlined pill; it goes by itself.
    private var toast: some View {
        HStack(spacing: 10) {
            Text(notice.text).font(.system(size: 14)).foregroundStyle(PageTokens.swiftUI("paper")).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if let undo = notice.undoLabel {
                Button(undo) { marks.undoNotice() }.buttonStyle(.plain).font(.system(size: 14, weight: .semibold)).foregroundStyle(PageTokens.swiftUI("paper"))
                    .padding(.horizontal, 12).padding(.vertical, 3)
                    .overlay(Capsule().stroke(PageTokens.swiftUI("paper"), lineWidth: 1))
                    .accessibilityIdentifier("native-reader-marks-undo")
            }
        }
        .padding(.leading, 14).padding(.trailing, undoPadding).padding(.vertical, 8)
        .background(PageTokens.swiftUI("ink"))
        .clipShape(Capsule())
        .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("native-reader-marks-notice")
    }

    private var undoPadding: CGFloat { notice.undoLabel == nil ? 14 : 8 }

    private var card: some View {
        HStack(spacing: 12) {
            Text(notice.text).font(.system(size: 12)).foregroundStyle(notice.isError ? SheetColors.open : Color.primary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if let undo = notice.undoLabel { Button(undo) { marks.undoNotice() }.buttonStyle(.borderless).font(.system(size: 12, weight: .semibold)).accessibilityIdentifier("native-reader-marks-undo") }
            Button { marks.dismissNotice() } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).font(.system(size: 11)).accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(cardFill)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(notice.isError ? SheetColors.open.opacity(0.5) : Color.gray.opacity(0.35), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        .accessibilityIdentifier("native-reader-marks-notice")
    }
}

/// The folded header's Pins and Queue: an icon with its count (every conversation's pins, this conversation's queue) that opens the panel.
struct MarksHeaderButton: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var marks: MarksModel
    let panel: MarksModel.Panel
    /// The folded header's Queue, which is there only while something is queued.
    var onlyCounted = false

    private var count: Int {
        switch panel { case .pins: return marks.store.pins.count; case .queue: return marks.queueHere.count }
    }
    private var icon: String {
        switch panel { case .pins: return "pin"; case .queue: return "tray.full" }
    }
    private var title: String {
        switch panel { case .pins: return "Pins"; case .queue: return "Queue" }
    }
    private var label: String { HeaderRules.counted(title, count) }

    var body: some View {
        // None in a reader without the marks.
        if marks.isOn && (!onlyCounted || count > 0 || marks.panel == panel) {
            MarksIconButton(icon: icon, count: count, lit: marks.panel == panel, label: label, tip: marks.panel == panel ? "\(label) (open)" : label,
                            identifier: "native-reader-marks-" + title.lowercased()) { marks.togglePanel(panel) }
                .disabled(model.phase != .ready)
        }
    }
}

/// The folded header's eye: the Hidden pill's switch, there only while something is hidden here or the hidden are on show (as the page's).
struct HiddenHeaderButton: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var marks: MarksModel

    var body: some View {
        let count = marks.hiddenHere.count
        let shown = marks.showHidden
        let label = HeaderRules.counted("Hidden", count)
        if marks.isOn && (count > 0 || shown) {
            MarksIconButton(icon: shown ? "eye" : "eye.slash", count: count, lit: shown, label: label, tip: shown ? "\(label) (shown)" : label,
                            identifier: "native-reader-marks-hidden") { model.press(.hidden) }
                .accessibilityAddTraits(shown ? .isSelected : [])
                .disabled(model.phase != .ready)
        }
    }
}

private struct MarksIconButton: View {
    let icon: String
    let count: Int
    let lit: Bool
    let label: String
    let tip: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                if count > 0 { Text("\(count)").font(.system(size: 11)).monospacedDigit() }
            }
            .foregroundStyle(lit ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.borderless)
        .help(tip)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
