// The panel of a reply's Sheet button (slice Q9 task 1): the page's `.sheetfix`. The page draws it inside the reply's card; the native cards are drawn behind
// one text view, so it lies over the column as the marks' panels do (top right on the Mac, a bottom sheet on the iPhone). The words are the page's
// (`Text/SheetFix.swift`), the state `Sheet/SheetFixModel.swift`. Foundation and SwiftUI only: macOS and iOS.
import SwiftUI

struct SheetFixPanel: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var fix: SheetFixModel
    /// The writes switch, so the buttons follow it while the panel is open.
    @ObservedObject var marks: MarksModel

    init(model: ReaderModel) { self.model = model; fix = model.sheetFix; marks = model.marks }

    private var anchor: Alignment {
        #if os(macOS)
        .topTrailing
        #else
        .bottom
        #endif
    }

    var body: some View {
        if let panel = fix.panel {
            ZStack(alignment: anchor) {
                Color.black.opacity(0.12).contentShape(Rectangle()).onTapGesture { fix.closePanel() }.accessibilityHidden(true)
                card(panel).padding(8)
            }
            .transition(.opacity)
        }
    }

    private func card(_ panel: SheetFixModel.Panel) -> some View {
        MarksCard(title: panel.title, identifier: "native-reader-sheet-fix", close: { fix.closePanel() }) {
            VStack(alignment: .leading, spacing: 8) {
                words(panel.line, size: 13, color: "ink")
                HStack(spacing: 8) {
                    if panel.marked {
                        button(SheetFix.clear, tip: SheetFix.clearTip, identifier: "clear") { await fix.setMarked(false) }
                    } else {
                        button(panel.markLabel, tip: SheetFix.markTip, identifier: "mark") { await fix.setMarked(true) }.buttonStyle(.borderedProminent)
                    }
                    button(SheetFix.rerender, tip: SheetFix.rerenderTip, identifier: "rerender") { await fix.rerender() }
                }
                .controlSize(.small)
                .disabled(panel.busy || !panel.writable)
                if !panel.writable { words(WritesWords.controlOff, size: 12, color: "muted") }
                if let status = panel.status { words(status.text, size: 12, color: status.bad ? "open" : "muted") }
                words(SheetFix.hintLine, size: 12, color: "faint")
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // The frame the marks' lists share is up to 420 tall; these few lines take only their own height.
        .fixedSize(horizontal: false, vertical: true)
    }

    private func words(_ text: String, size: CGFloat, color: String) -> some View {
        Text(text).font(.system(size: size)).foregroundStyle(PageTokens.swiftUI(color)).fixedSize(horizontal: false, vertical: true)
    }

    private func button(_ label: String, tip: String, identifier: String, _ act: @escaping @MainActor () async -> Void) -> some View {
        Button(label) { Task { await act() } }.help(tip).accessibilityIdentifier("native-reader-sheet-fix-" + identifier)
    }
}
