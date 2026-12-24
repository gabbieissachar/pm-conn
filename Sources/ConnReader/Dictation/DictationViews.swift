// The views of the bar's dictation (README "Dictation in the reader's message box"), ported from the web page's script (`Resources/dictation/page.js`, its `CSS`): the mic
// (hold to talk, tap to keep listening, a ring while hands-free), the EN/VI chip in the line of actions, and over the box the cleanup cards and the note. They draw
// `BarDictationModel` and call it; colours and sizes are the page's tokens (`BarStyle`). macOS and iOS.
import SwiftUI
#if canImport(ConnDictation)
import ConnDictation
#endif

struct MicButton: View {
    @ObservedObject var model: BarDictationModel
    /// Told when this mic comes on screen and leaves it.
    let shown: (UUID, Bool) -> Void
    @State private var mic = UUID()
    @State private var down = false
    @State private var pressed = Date.distantPast
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tint: Color { BarStyle.color(model.micLit ? BarStyle.bad : BarStyle.you) }

    var body: some View {
        RoundedRectangle(cornerRadius: BarStyle.buttonRadius)
            .fill(BarStyle.color(model.micLit ? BarStyle.bad : BarStyle.paper))
            .overlay(RoundedRectangle(cornerRadius: BarStyle.buttonRadius).strokeBorder(tint, lineWidth: 1))
            .overlay(Image(systemName: "mic").font(.system(size: 16)).foregroundStyle(model.micLit ? BarStyle.color(BarStyle.paper) : tint))
            .overlay {
                // Hands-free: the mic wears a ring that pulses (still with reduced motion), so it is never on unnoticed.
                if model.hands {
                    RoundedRectangle(cornerRadius: BarStyle.buttonRadius + 4).strokeBorder(BarStyle.color(BarStyle.bad, pulse && !reduceMotion ? 0.3 : 1), lineWidth: 2).padding(-4)
                }
            }
            .frame(width: BarStyle.iconWidth, height: BarStyle.iconHeight)
            .opacity(model.micWaiting ? 0.6 : 1)
            .contentShape(RoundedRectangle(cornerRadius: BarStyle.buttonRadius))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { event in if !down { down = true; pressed = event.time; model.micDown() } }
                .onEnded { event in if down { down = false; model.micUp(heldFor: event.time.timeIntervalSince(pressed)) } })
            .onChange(of: model.hands) { _, on in
                if on { withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true } } else { pulse = false }
            }
            .onAppear { shown(mic, true) }
            .onDisappear {
                if down { down = false; model.micUp(interrupted: true) }
                shown(mic, false)
            }
            .help(model.micTitle)
            .accessibilityElement()
            .accessibilityLabel(model.micLabel)
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(model.micPressed ? "on" : "off")
            .accessibilityAction { model.micDown(); model.micUp() }
            .accessibilityIdentifier("native-reader-bar-mic")
    }
}

/// The page's small EN/VI switch, beside Copy.
struct LanguageChip: View {
    @ObservedObject var model: BarDictationModel

    var body: some View {
        Button { model.toggleLanguage() } label: {
            Text(model.languageLabel).font(.system(size: BarStyle.label, weight: .semibold)).padding(.horizontal, 4).frame(minWidth: 28, minHeight: 20)
                .overlay(RoundedRectangle(cornerRadius: BarStyle.lineRadius).strokeBorder(BarStyle.color(BarStyle.you), lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: BarStyle.lineRadius))
        }
        .buttonStyle(.plain).foregroundStyle(BarStyle.color(BarStyle.you))
        .help(model.languageTitle)
        .accessibilityLabel("Dictation language \(model.language.name), switch")
        .accessibilityIdentifier("native-reader-bar-lang")
    }
}

/// Over the box, as on the page: the cleanup cards, then the note.
struct DictationAboveBox: View {
    @ObservedObject var model: BarDictationModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DictationCards(model: model)
            DictationNote(model: model)
        }
    }
}

/// What dictation says (the hands-free hint, a warning, "Cleaned up." with its Undo).
struct DictationNote: View {
    @ObservedObject var model: BarDictationModel

    var body: some View {
        if let note = model.note {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(note.text).font(.system(size: BarStyle.small)).foregroundStyle(BarStyle.color(note.warn ? BarStyle.bad : BarStyle.muted))
                    .fixedSize(horizontal: false, vertical: true)
                if note.hasUndo {
                    Button("Undo") { model.undo() }.buttonStyle(.plain).font(.system(size: BarStyle.small)).foregroundStyle(BarStyle.color(BarStyle.you))
                        .accessibilityIdentifier("native-reader-bar-dictation-undo")
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 4)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("native-reader-bar-dictation-note")
        }
    }
}

/// One card per cleanup pass that has a suggestion: the dictated words as a word diff, then Use it and Keep mine.
struct DictationCards: View {
    @ObservedObject var model: BarDictationModel

    var body: some View {
        ForEach(model.cards) { card in
            VStack(alignment: .leading, spacing: 4) {
                Text("\(card.title) suggests:").font(.system(size: BarStyle.small)).foregroundStyle(BarStyle.color(BarStyle.muted))
                Text(Self.diff(card.diff)).font(.system(size: BarStyle.chip)).foregroundStyle(BarStyle.color(BarStyle.ink)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                HStack(spacing: 12) {
                    Button { model.useProposal(pass: card.pass) } label: { Text("Use it").fontWeight(.semibold) }
                        .accessibilityIdentifier("native-reader-bar-dictation-use")
                    Button("Keep mine") { model.keepMine() }.accessibilityIdentifier("native-reader-bar-dictation-keep")
                }
                .buttonStyle(.plain).font(.system(size: BarStyle.small)).foregroundStyle(BarStyle.color(BarStyle.you))
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(BarStyle.color(BarStyle.youWash), in: RoundedRectangle(cornerRadius: BarStyle.chipRadius))
            .overlay(RoundedRectangle(cornerRadius: BarStyle.chipRadius).strokeBorder(BarStyle.color(BarStyle.you, 0.35), lineWidth: 1))
            .padding(.vertical, 4)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Suggested cleanup")
            .accessibilityIdentifier("native-reader-bar-dictation-card-\(card.pass)")
        }
    }

    /// Removed words struck and dimmed, added words tinted, the rest as they were.
    static func diff(_ segments: [DiffSegment]) -> AttributedString {
        var out = AttributedString()
        for (i, s) in segments.enumerated() {
            var part = AttributedString(s.text)
            switch s.op {
            case .remove: part.strikethroughStyle = .single; part.foregroundColor = BarStyle.color(BarStyle.muted)
            case .add: part.backgroundColor = BarStyle.color(BarStyle.ok, 0.24)
            case .keep: break
            }
            out.append(part)
            if i < segments.count - 1 { out.append(AttributedString(" ")) }
        }
        return out
    }
}
