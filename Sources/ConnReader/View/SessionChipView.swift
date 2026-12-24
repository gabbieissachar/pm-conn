// The session chip and its card (parity row 83), drawn from `SessionChipExtension`: the page's `.runs-chip` and `.runs-card`. On the Mac the card stands
// above the chip as the page's does, opens while the pointer rests there or on a click, and shuts on a press elsewhere or Esc. On the iPhone a tap opens
// it as a popover. Compiles for macOS and iOS.
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// A line of no height as wide as the bar's content, which tells the chip how much room the row has and where it ends.
struct SessionChipRowProbe: View {
    let chip: SessionChipExtension

    var body: some View {
        GeometryReader { g in
            Color.clear
                .onAppear { measure(g) }
                .onChange(of: g.frame(in: .global)) { _, _ in measure(g) }
        }
        .frame(height: 0)
        #if os(macOS)
        .background(SessionCardRow(chip: chip))
        #endif
        .accessibilityHidden(true)
    }

    private func measure(_ g: GeometryProxy) { chip.measure(width: g.size.width, end: g.frame(in: .global).maxX) }
}

public struct SessionChipView: View {
    @ObservedObject var chip: SessionChipExtension
    /// Where the chip is in the window: the card ends where the row does and takes the room above.
    @State private var frame: CGRect = .zero
    #if os(macOS)
    @State private var watch = SessionCardWatch()
    #endif
    static let font: CGFloat = 11.5
    public static let height: CGFloat = 18
    /// The page's `max-width: 22ch` for a model's name.
    static let longestModel = 22

    static func short(_ model: String) -> String { model.count > longestModel ? model.prefix(longestModel - 1) + "\u{2026}" : model }

    /// What the chip writes after the account.
    public static func rest(_ parts: SessionChip.Parts) -> String {
        let model = short(parts.model)
        var rest = !parts.account.isEmpty && !model.isEmpty ? " \u{00B7} " : ""
        rest += model
        if !parts.more.isEmpty { rest += (parts.account.isEmpty && model.isEmpty ? "" : " \u{00B7} ") + parts.more }
        return rest
    }

    /// The chip's words: the account in ink and bold, the rest muted.
    static func words(_ parts: SessionChip.Parts) -> Text {
        Text(parts.account).font(.system(size: font, weight: .semibold)).foregroundColor(BarStyle.color(BarStyle.ink))
            + Text(rest(parts)).font(.system(size: font)).foregroundColor(BarStyle.color(BarStyle.muted))
    }

    public var body: some View {
        if let said = chip.said {
            button(said)
                .background {
                    GeometryReader { g in
                        Color.clear
                            .onAppear { frame = g.frame(in: .global) }
                            .onChange(of: g.frame(in: .global)) { _, now in frame = now }
                    }
                }
        }
    }

    private func button(_ said: SessionChip.Said) -> some View {
        let shape = RoundedRectangle(cornerRadius: BarStyle.lineRadius)
        let face = Self.words(SessionChip.parts(said, narrow: chip.narrow))
            .monospacedDigit().lineLimit(1).fixedSize()
            .padding(.horizontal, 8)
            .frame(height: Self.height)
            .background(BarStyle.color(BarStyle.wash), in: shape)
            .overlay(shape.strokeBorder(BarStyle.color(BarStyle.line), style: StrokeStyle(lineWidth: 1, dash: said.dim ? [3, 2] : [])))
            .opacity(said.dim ? 0.6 : 1)
            .contentShape(Rectangle())
        let button = Button { chip.press() } label: { face }
            .buttonStyle(.plain)
            .accessibilityLabel(SessionChip.label(said))
            .accessibilityValue(chip.isOpen ? "expanded" : "collapsed")
            .accessibilityIdentifier("native-reader-bar-runs")
        #if os(macOS)
        return button
            .background(SessionCardAnchor(watch: watch, part: .chip))
            .onHover { chip.pointer(on: "chip", inside: $0) }
            .overlay(alignment: .topTrailing) {
                ZStack {
                    if chip.isOpen {
                        SessionCard(said: said, width: min(300, max(chip.rowWidth, 0)), room: max(120, frame.minY - 14))
                            .background(SessionCardAnchor(watch: watch, part: .card))
                            .onHover { chip.pointer(on: "card", inside: $0) }
                            .onAppear { watch.start(chip) }
                            .onDisappear { watch.stop() }
                    }
                }
                .fixedSize()
                // Its bottom 6 above the chip, its right edge on the row's. The guide is read here, outside the `if`: inside it SwiftUI does not.
                .alignmentGuide(.top) { d in d[.bottom] + 6 }
                .offset(x: max(0, chip.rowEnd - frame.maxX))
            }
        #else
        return button.popover(isPresented: Binding(get: { chip.isOpen }, set: { if !$0 { chip.close() } })) {
            SessionCard(said: said, width: 300, room: 420).presentationCompactAdaptation(.popover)
        }
        #endif
    }
}

/// The card: the page's terms, with their notes, and where the values came from.
struct SessionCard: View {
    let said: SessionChip.Said
    let width: CGFloat
    /// The height above the chip: a taller card scrolls.
    let room: CGFloat
    @State private var height: CGFloat = 0
    static let font: CGFloat = 13
    static let small: CGFloat = 12

    var body: some View {
        ScrollView {
            content.background {
                GeometryReader { g in
                    Color.clear
                        .onAppear { height = g.size.height }
                        .onChange(of: g.size.height) { _, now in height = now }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: width, height: min(height, room))
        .background(BarStyle.color(BarStyle.paper), in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(BarStyle.color(BarStyle.line), lineWidth: 1))
        .shadow(color: .black.opacity(0.14), radius: 12, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Session details")
        .accessibilityIdentifier("native-reader-bar-runs-card")
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                if !said.account.isEmpty { row("Account") { value(said.account); mono(said.folder) } }
                if !said.model.isEmpty {
                    row("Model") {
                        value(said.model)
                        if said.modelId != said.model { mono(said.modelId) }  // an id shown as written is not written twice
                    }
                }
                if !said.effort.isEmpty { row("Effort") { value(said.effort) } }
                if !said.contextText.isEmpty {
                    row("Context") {
                        value(said.contextText)
                        if !said.contextNote.isEmpty { note(said.contextNote) }
                    }
                }
                if let rolls = said.rolls { row("Roll-overs") { value("\(rolls)"); note("restarts with a handoff note") } }
                if let summaries = said.summaries { row("Summaries") { value("\(summaries)"); note("times it shortened its own history") } }
            }
            Rectangle().fill(BarStyle.color(BarStyle.line)).frame(height: 1).padding(.top, 8)
            Text(said.source).font(.system(size: Self.small)).foregroundStyle(BarStyle.color(BarStyle.muted))
                .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                .accessibilityIdentifier("native-reader-bar-runs-source")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 12)
        .textSelection(.enabled)
    }

    private func row<V: View>(_ term: String, @ViewBuilder _ values: () -> V) -> some View {
        GridRow {
            Text(term).font(.system(size: Self.font)).foregroundStyle(BarStyle.color(BarStyle.muted)).fixedSize()
            VStack(alignment: .leading, spacing: 0) { values() }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func value(_ text: String) -> some View {
        Text(text).font(.system(size: Self.font)).foregroundStyle(BarStyle.color(BarStyle.ink)).fixedSize(horizontal: false, vertical: true)
    }

    private func mono(_ text: String) -> some View {
        Text(text).font(.system(size: Self.small, design: .monospaced)).foregroundStyle(BarStyle.color(BarStyle.muted)).fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: Self.small)).foregroundStyle(BarStyle.color(BarStyle.muted)).fixedSize(horizontal: false, vertical: true)
    }
}

#if os(macOS)
/// While the card is up, a press that is on neither the chip nor the card shuts it, and Esc shuts the card alone: a held message or a pointer stays.
/// Esc is left to an input method that is composing, and to another column that has the keyboard (a terminal, an editor).
@MainActor final class SessionCardWatch {
    enum Part { case chip, card }
    weak var chipView: NSView?
    weak var cardView: NSView?
    private var monitor: Any?

    func start(_ chip: SessionChipExtension) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self, weak chip] event in
            // AppKit calls a local monitor on the main thread. A taken event is nil.
            let taken = MainActor.assumeIsolated { () -> Bool in
                guard let self, let chip else { return false }
                return self.takes(event, chip: chip)
            }
            return taken ? nil : event
        }
    }

    func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
    }

    /// Whether the event is the card's alone. A test calls this.
    func takes(_ event: NSEvent, chip: SessionChipExtension) -> Bool {
        guard let window = chipView?.window else { return false }
        if event.type == .keyDown {
            guard event.keyCode == 53, event.window === window, !keyIsAnothers(in: window, chip: chip) else { return false }
            chip.close()
            return true
        }
        let on = [chipView, cardView].contains { view in
            guard let view, view.window != nil, view.window === event.window else { return false }
            return view.bounds.contains(view.convert(event.locationInWindow, from: nil))
        }
        if !on { chip.close() }
        return false
    }

    /// An input method is composing, or what has the keyboard stands outside the chip's column. With nothing holding it, the key is the card's.
    private func keyIsAnothers(in window: NSWindow, chip: SessionChipExtension) -> Bool {
        if (window.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return true }
        guard let holder = window.firstResponder as? NSView, let row = chip.rowView, row.window === window else { return false }
        // `visibleRect` can reach past a view that does not clip, so it is cut to the view's own bounds.
        let column = row.convert(row.bounds, to: nil), seen = holder.convert(holder.visibleRect.intersection(holder.bounds), to: nil)
        return seen.midX < column.minX || seen.midX > column.maxX
    }
}

/// A view that lies under the row's line, so the watch knows which column the chip is in.
private struct SessionCardRow: NSViewRepresentable {
    let chip: SessionChipExtension

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = NSUserInterfaceItemIdentifier("native-reader-bar-runs-row")  // a UI check finds where it is drawn
        chip.rowView = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { chip.rowView = view }
}

/// A view that lies under the chip or the card, so the watch knows where each is.
private struct SessionCardAnchor: NSViewRepresentable {
    let watch: SessionCardWatch
    let part: SessionCardWatch.Part

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = NSUserInterfaceItemIdentifier("native-reader-bar-runs-\(part)")  // a UI check finds where each is drawn
        if part == .chip { watch.chipView = view } else { watch.cardView = view }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
#endif
