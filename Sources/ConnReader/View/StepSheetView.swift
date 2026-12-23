// A step's sheet (the owner's answer Q3: it opens as on the web page): the step's command with Format and Copy, the change as diff rows, and its
// output as the last lines with "Show all N lines", with Prev and Next through the turn's steps and Close. A dialog over the reader's column on
// the Mac, a bottom sheet on the iPhone. It draws `StepSheetContent` (worked out in `StepSheet.swift`) and calls the model for every change.
// "Ask about this" closes the sheet and puts a pointer to the step on the message bar (slice D1); it is not drawn where a reader has no bar to point at.
import SwiftUI

/// The height of the sheet's content, so the sheet is as tall as what it shows (up to a limit) instead of filling the column.
private struct ContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct StepSheetView: View {
    @ObservedObject var model: ReaderModel
    @State private var contentHeight: CGFloat = 0

    private var fill: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
    private let codeFill = Color.gray.opacity(0.14)
    private let mono = Font.system(size: 11.5, design: .monospaced)

    var body: some View {
        if let c = model.sheetContent {
            ZStack(alignment: bottomAligned ? .bottom : .center) {
                Color.black.opacity(0.28).contentShape(Rectangle()).onTapGesture { model.closeStep() }.accessibilityHidden(true)
                card(c)
            }
            .transition(.opacity)
            .accessibilityIdentifier("native-reader-step-sheet")
        }
    }

    private var bottomAligned: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    private func card(_ c: StepSheetContent) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button("\u{2039} Prev") { model.moveStep(by: -1) }.disabled(!c.canPrev).keyboardShortcut(.leftArrow, modifiers: [])
                Text(c.position).font(.system(size: 12)).foregroundStyle(.secondary).accessibilityIdentifier("native-reader-step-position")
                Button("Next \u{203A}") { model.moveStep(by: 1) }.disabled(!c.canNext).keyboardShortcut(.rightArrow, modifiers: [])
                Spacer(minLength: 4)
                if model.bar != nil && model.farMachine == nil { Button("Ask about this") { model.askAboutStep() }.help("Reply to the agent about this step").accessibilityIdentifier("native-reader-step-ask") }
                Button("Close") { model.closeStep() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("native-reader-step-close")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 16).padding(.vertical, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    (Text(c.kind).bold().foregroundColor(c.failed ? SheetColors.open : .primary) + Text(" " + c.summary) + (c.failed ? Text(" \u{00B7} failed").foregroundColor(SheetColors.open) : Text("")))
                        .font(.system(size: 14)).textSelection(.enabled)
                    if !c.meta.isEmpty { Text(c.meta).font(.system(size: 11.5)).foregroundStyle(.secondary) }
                    if let cmd = c.command { command(cmd) }
                    if let d = c.diff { diff(d) }
                    if !c.output.isEmpty { output(c.output) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(GeometryReader { Color.clear.preference(key: ContentHeight.self, value: $0.size.height) })
            }
            .frame(height: min(max(contentHeight, 96), bottomAligned ? 480 : 560))
            .onPreferenceChange(ContentHeight.self) { contentHeight = $0 }
        }
        .frame(maxWidth: bottomAligned ? .infinity : 560)
        .background(fill)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.gray.opacity(0.3), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.25), radius: 16, y: 4)
        .accessibilityElement(children: .contain).accessibilityLabel("Step")
        .padding(bottomAligned ? 8 : 24)
    }

    private func label(_ title: String, @ViewBuilder tools: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 8) {
            Text(title.uppercased()).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            tools()
        }
    }

    private func code(_ text: String, failed: Bool = false) -> some View {
        Text(verbatim: text)
            .font(mono).foregroundColor(failed ? SheetColors.open : .primary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(codeFill, in: RoundedRectangle(cornerRadius: 8))
    }

    private func command(_ cmd: StepSheetContent.Command) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            label(cmd.label) {
                if cmd.canFormat { Button("Format") { model.toggleFormat() }.help("Lay the command out one statement per line").accessibilityIdentifier("native-reader-step-format") }
                Button("Copy") { model.copyStepCommand() }.accessibilityIdentifier("native-reader-step-copy")
            }
            .buttonStyle(.borderless).font(.system(size: 11))
            code(cmd.shown)
        }
    }

    private func diff(_ d: StepSheetContent.Diff) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            label("Change") { Text(d.counts).font(.system(size: 11)).foregroundStyle(.secondary) }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(d.rows.enumerated()), id: \.offset) { _, row in
                    Text(verbatim: row.kind == .gap ? "\u{22EF}" : (row.text.isEmpty ? " " : row.text))
                        .font(mono)
                        .foregroundColor(row.kind == .gap ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8).padding(.vertical, 1)
                        .background(row.kind == .add ? SheetColors.ok.opacity(0.16) : row.kind == .del ? SheetColors.open.opacity(0.14) : Color.clear)
                }
            }
            .padding(.vertical, 4)
            .background(codeFill, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityIdentifier("native-reader-step-diff")
            if d.hidden > 0 { Button("Show full diff (\(d.hidden) more line\(d.hidden == 1 ? "" : "s"))") { model.showAllDiff() }.buttonStyle(.borderless).font(.system(size: 11.5, weight: .semibold)) }
            if let n = d.note { Text(n).font(.system(size: 11.5)).foregroundStyle(.secondary) }
        }
    }

    private func output(_ pieces: [StepSheetContent.OutputPiece]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            label("Output")
            ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                switch piece {
                case .code(let text, let failed): code(text, failed: failed).accessibilityIdentifier("native-reader-step-output")
                case .note(let text): Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                case .showAll(let total): Button("Show all \(total) lines") { model.showAllOutput() }.buttonStyle(.borderless).font(.system(size: 11.5, weight: .semibold))
                case .retry: Button("Try again") { model.retryOutputs() }.buttonStyle(.bordered).controlSize(.small)
                case .downloading: Button("Downloading\u{2026}") {}.buttonStyle(.bordered).controlSize(.small).disabled(true)
                }
            }
        }
    }
}
