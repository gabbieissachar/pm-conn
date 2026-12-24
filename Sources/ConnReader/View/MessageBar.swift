// The message bar at the bottom of the native reader (ROADMAP N108), in the order of the web page's dock (`#dock`, `renderDock`): the batch and its
// exact text, the pointer chip with what Send will type, the line of actions (what the bar says, the count, Exact text, Copy), the worker note, the
// photos, and the row (photo, box, Add, Send; Now and Undo n while a message is held; Keep and Confirm for a command that ends the session). What
// was sent is shown faded at the end of the conversation, not here (`ReaderModel+Pending.swift`). The box is the platform's own text view, not
// SwiftUI's `TextEditor`: Enter sends and Shift+Enter is a new line on the Mac (never while an input method is composing: README "Keyboard
// ownership", these keys belong to the focused field), and the caret and the insertion that D2's @ list and D3's dictation need are the text
// view's. On the iPhone Enter is a new line and the Send button sends. It draws `MessageBarModel` and calls it for every change; colours and sizes
// are `BarStyle`'s. With writes off (slice Q1) the line says so beside a Turn on button;
// with writes on and nothing else to say it is the page's "To <name> · state". Compiles for macOS and iOS.
import SwiftUI
import UniformTypeIdentifiers

/// A key the box hands to the bar before its own handling. `addEnter` is Cmd+Enter or Ctrl+Enter (Add to the batch); `up`, `down`, `tab`, `controlN`
/// and `controlP` are for the @ list, which takes them only while it is open.
public enum BarKey: Equatable, Sendable { case enter, shiftEnter, escape, up, down, tab, controlN, controlP, addEnter }

/// The box as a slice that extends the bar sees it.
@MainActor public protocol BarTextView: AnyObject {
    var string: String { get set }
    var selection: NSRange { get set }
    func insert(_ text: String)
    /// Where the caret is, in the text view's own coordinates, or nil.
    func caretRect() -> CGRect?
    /// The box has the keyboard (the @ list opens only then, so a draft that comes back never opens it). Not `isFocused`: `UIView` has one of its own (the focus engine's), and the iPhone app's build broke on it.
    var hasFocus: Bool { get }
    /// An input method has marked text in the box: Enter and Escape belong to it, and dictation does not begin over it (D3).
    var isComposing: Bool { get }
    /// Puts the whole of `text` in the box as a program's write. The box's own undo starts again, since a step from before would cut or double words.
    func replaceText(_ text: String)
    /// Draws the characters in `range` (UTF-16 offsets) dimmed, as words still being recognised (D3), and every other character in the normal colour. nil: none dimmed.
    func markLive(_ range: Range<Int>?)
    /// Scrolls the box so the characters in `range` are in sight. Both systems' text views have it; setting the selection alone does not scroll.
    func scrollRangeToVisible(_ range: NSRange)
}

extension BarTextView {
    public var hasFocus: Bool { true }
    public var isComposing: Bool { false }
    public func replaceText(_ text: String) { string = text }
    public func markLive(_ range: Range<Int>?) {}
    public func scrollRangeToVisible(_ range: NSRange) {}
}

struct MessageBar: View {
    @ObservedObject var bar: MessageBarModel
    @State private var focused = false
    @State private var dropping = false
    /// The whole text of a batch is shown (the page's "Exact text").
    @State private var exact = false
    static let font: CGFloat = BarStyle.box
    static let maxLines = 6
    /// A pointer longer than this folds in the chip to one line that opens on a tap, showing this much of itself (the page's `fillLine`).
    static let foldAt = 90
    static let foldShows = 60
    static let foldLink = URL(string: "conn-bar:fold")!
    /// The count shows past here (the page's 3,500 of 4,000).
    static let countFrom = SendRules.maxLength - 500

    var body: some View {
        let _ = bar.tick
        VStack(alignment: .leading, spacing: 0) {
            slot(.aboveChip)
            if exact && batchCount > 0 { preview.padding(.bottom, 4) }
            if let t = bar.target { chip(t).padding(.top, 4).padding(.bottom, 4) }
            if batchCount > 0 && !exact { note }
            actions
            // The line above says something else (a result, a notice): writes off is still said, with its button.
            if bar.canTurnOn, let why = bar.visibleReason, let said = bar.dockStatus()?.words, said != why {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(why).font(.system(size: BarStyle.small)).foregroundStyle(BarStyle.color(BarStyle.muted)).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    turnOnButton
                }
            }
            if bar.entry?.place == "worker copy" { worker }
            if let kept = bar.uncertainText { uncertain(kept) }
            slot(.aboveBox)
            row.padding(.top, 4)
        }
        .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 8)
        .frame(maxWidth: BarStyle.column)
        .frame(maxWidth: .infinity)
        .background { BarStyle.color(BarStyle.paper).shadow(color: .black.opacity(0.08), radius: 5, x: 0, y: -2) }
        .overlay(alignment: .top) { Rectangle().fill(BarStyle.color(BarStyle.line)).frame(height: 1) }
        .overlay { if dropping { RoundedRectangle(cornerRadius: 8).strokeBorder(BarStyle.color(BarStyle.you), style: StrokeStyle(lineWidth: 2, dash: [6, 4])).padding(4).allowsHitTesting(false) } }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { bar.drop($0) }
        .accessibilityIdentifier("native-reader-bar")
    }

    /// What the extensions draw in one place of the bar.
    @ViewBuilder private func slot(_ s: BarSlot) -> some View {
        ForEach(0..<bar.extensions.count, id: \.self) { i in bar.extensions[i].view(in: s, for: bar) }
    }

    /// The batch (D2) and the comments waiting in it.
    private var batch: BatchExtension? { bar.extensions.compactMap { $0 as? BatchExtension }.first }
    private var batchCount: Int { batch?.items.count ?? 0 }
    /// What Send carries with a batch: its comments and what is in the box.
    private var batchTotal: Int { batchCount + (bar.typed.isEmpty ? 0 : 1) }

    // MARK: The pointer chip

    private func chip(_ t: DraftTarget) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(t.title).font(.system(size: BarStyle.chip)).foregroundStyle(BarStyle.color(BarStyle.muted)).lineLimit(1)
                Spacer(minLength: 4)
                Button { bar.dropPointer() } label: { Text("\u{2715}").font(.system(size: BarStyle.chip)) }
                    .buttonStyle(.plain).foregroundStyle(BarStyle.color(BarStyle.muted)).disabled(bar.heldHere)
                    .help("Send a plain message instead (Esc)")
                    .accessibilityIdentifier("native-reader-bar-chip-close").accessibilityLabel("Remove the pointer")
            }
            if !t.passage.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\u{201C}\(t.passage)\u{201D}").font(.system(size: BarStyle.chip)).foregroundStyle(BarStyle.color(BarStyle.muted)).lineLimit(2)
                    Spacer(minLength: 4)
                    Button("remove") { bar.dropPassage() }
                        .buttonStyle(.plain).font(.system(size: BarStyle.chip)).foregroundStyle(BarStyle.color(BarStyle.muted)).disabled(bar.heldHere)
                        .accessibilityIdentifier("native-reader-bar-passage-remove")
                }
                .padding(.leading, 8)
                .overlay(alignment: .leading) { Rectangle().fill(BarStyle.color(BarStyle.askLine)).frame(width: 3) }
            }
            Text(chipLabel).font(.system(size: BarStyle.label)).foregroundStyle(BarStyle.color(BarStyle.faint))
            exactLine(t)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(BarStyle.color(BarStyle.youWash), in: RoundedRectangle(cornerRadius: BarStyle.chipRadius))
        .overlay(RoundedRectangle(cornerRadius: BarStyle.chipRadius).strokeBorder(BarStyle.color(BarStyle.you, 0.35), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("native-reader-bar-chip")
    }

    private var chipLabel: String {
        if bar.typed.hasPrefix("/") { return "Sends exactly (a command goes alone, without the pointer):" }
        guard let batch, batchCount > 0 else { return "Sends exactly:" }
        return "Comment \(batch.boxNumber) reads:"
    }

    /// The pointer and the words as Send types them. A long pointer folds to one line that opens on a tap, so the words written stay in view.
    private func exactLine(_ t: DraftTarget) -> some View {
        let typed = bar.typed
        let folds = !typed.isEmpty && !typed.hasPrefix("/") && t.pointer.utf16.count > Self.foldAt
        var words = AttributedString(typed.isEmpty ? t.pointer + "\u{2026}" : SendRules.outgoing(pointer: t.pointer, typed: bar.text))
        if folds {
            var head = AttributedString(bar.pointerOpen ? t.pointer : String(t.pointer.prefix(Self.foldShows)).trimmingCharacters(in: .whitespaces) + "\u{2026} \u{25B8}")
            head.link = Self.foldLink
            head.foregroundColor = BarStyle.color(BarStyle.you)
            words = head + AttributedString(" " + typed)
        }
        return scrolling(Text(words), lines: 3)
            .tint(BarStyle.color(BarStyle.you))
            .environment(\.openURL, OpenURLAction { _ in bar.pointerOpen.toggle(); return .handled })
            .help(folds ? (bar.pointerOpen ? "Fold the pointer" : "Show the whole pointer") : "")
            .accessibilityIdentifier("native-reader-bar-line")
    }

    /// A block of exact text that grows to `lines` lines and then scrolls: a hidden copy sets the height.
    private func scrolling(_ text: Text, lines: Int) -> some View {
        let shaped = text.font(.system(size: BarStyle.small, design: .monospaced))
        return shaped.lineLimit(lines).frame(maxWidth: .infinity, alignment: .leading).opacity(0).accessibilityHidden(true)
            .overlay(alignment: .topLeading) {
                ScrollView { shaped.foregroundStyle(BarStyle.color(BarStyle.ink)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(BarStyle.color(BarStyle.paper), in: RoundedRectangle(cornerRadius: BarStyle.lineRadius))
    }

    // MARK: The batch's exact text and its note

    private var preview: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Sends exactly:").font(.system(size: BarStyle.label)).foregroundStyle(BarStyle.color(BarStyle.faint))
            scrolling(Text(bar.outgoing), lines: 12)
                .overlay(RoundedRectangle(cornerRadius: BarStyle.lineRadius).strokeBorder(BarStyle.color(BarStyle.line), lineWidth: 1))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("native-reader-bar-preview")
    }

    private var note: some View {
        Text("\(batchTotal) comment\(batchTotal == 1 ? "" : "s") - Exact text shows what Send types")
            .font(.system(size: BarStyle.small)).foregroundStyle(BarStyle.color(BarStyle.muted)).padding(.top, 4)
    }

    // MARK: The line of actions

    private var actions: some View {
        let status = bar.dockStatus()
        // With nothing else to say, the page's "To <name> · state" (slice Q1).
        let words = status?.words ?? bar.toLine ?? ""
        let bad = status?.bad == true
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(words).font(.system(size: BarStyle.small)).foregroundStyle(BarStyle.color(bad ? BarStyle.bad : BarStyle.muted))
                .lineLimit(bad || bar.canTurnOn ? nil : 1).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(words)
                .accessibilityIdentifier("native-reader-bar-status")
            if bar.canTurnOn && words == bar.visibleReason { turnOnButton }
            if bar.outgoingLength > Self.countFrom {
                Text("\(bar.outgoingLength.formatted()) / \(SendRules.maxLength.formatted())")
                    .font(.system(size: BarStyle.small, weight: bar.overLimit ? .semibold : .regular)).monospacedDigit()
                    .foregroundStyle(BarStyle.color(bar.overLimit ? BarStyle.bad : BarStyle.muted))
                    .accessibilityIdentifier("native-reader-bar-count")
            }
            if batchCount > 0 {
                small(exact ? "Hide exact text" : "Exact text") { exact.toggle() }
                    .accessibilityIdentifier("native-reader-bar-exact")
            }
            slot(.actions)
            small("Copy") {
                Pasteboard.copy(bar.outgoing)
                bar.notify("Copied.")
            }
            .disabled(bar.outgoing.isEmpty)
            .help("Copy the message")
            .accessibilityIdentifier("native-reader-bar-copy")
        }
        .frame(minHeight: 20)
    }

    private var turnOnButton: some View {
        Button { bar.turnOn() } label: { Text(WritesWords.turnOn).font(.system(size: BarStyle.small, weight: .semibold)).lineLimit(1).fixedSize() }
            .buttonStyle(.plain).foregroundStyle(BarStyle.color(BarStyle.you))
            .accessibilityIdentifier("native-reader-bar-turn-on")
    }

    /// The dock's small text buttons.
    private func small(_ label: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Text(label).font(.system(size: BarStyle.small)).lineLimit(1).fixedSize() }
            .buttonStyle(.plain).foregroundStyle(BarStyle.color(BarStyle.muted))
    }

    private var worker: some View {
        Text("This is a worker. Firstmate only sees direct messages at its next review.")
            .font(.system(size: BarStyle.small)).foregroundStyle(BarStyle.color(BarStyle.askWords)).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("native-reader-bar-worker")
    }

    /// A message that may have gone: it is not put back in the box, so its words are kept here until dismissed.
    private func uncertain(_ kept: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(kept).font(.system(size: BarStyle.small)).textSelection(.enabled).lineLimit(4)
            Spacer(minLength: 4)
            small("Copy") { Pasteboard.copy(kept) }
            small("Dismiss") { bar.dismissResult() }
        }
        .padding(8).background(BarStyle.color(BarStyle.youWash), in: RoundedRectangle(cornerRadius: BarStyle.chipRadius))
        .padding(.top, 4)
    }

    // MARK: The row

    private var row: some View {
        HStack(alignment: .bottom, spacing: 4) {
            slot(.leading)
            box
            slot(.afterBox)
            ForEach(0..<bar.extensions.count, id: \.self) { i in bar.extensions[i].accessory(for: bar) }
            buttons
        }
        .overlay(alignment: .topLeading) {
            // The @ list floats over the conversation, its bottom edge just above the box.
            slot(.floating).alignmentGuide(.top) { $0[.bottom] }.offset(y: -4)
        }
    }

    /// The box grows to six lines and then scrolls: a hidden copy of the text sets the height, the text view fills it.
    /// The copy's 9 pt sides are the text view's inset (4) plus its container's line padding (5), so it wraps where the text view does:
    /// off the 4 pt grid on purpose.
    private var box: some View {
        let measure = Text((bar.text.isEmpty ? " " : bar.text) + " ").font(.system(size: Self.font)).lineLimit(Self.maxLines)
            .padding(.horizontal, 9).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).opacity(0).accessibilityHidden(true)
        return measure
            .frame(minHeight: 36)
            .overlay(alignment: .topLeading) {
                if bar.text.isEmpty {
                    Text(bar.entry == nil ? "" : "Message \(bar.name)").font(.system(size: Self.font)).foregroundStyle(BarStyle.color(BarStyle.faint))
                        .lineLimit(1).padding(.horizontal, 9).padding(.vertical, 8).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .overlay { BarTextEditor(bar: bar, focused: $focused).accessibilityIdentifier("native-reader-bar-text") }
            .background(BarStyle.color(BarStyle.paper), in: RoundedRectangle(cornerRadius: BarStyle.buttonRadius))
            .overlay(RoundedRectangle(cornerRadius: BarStyle.buttonRadius).strokeBorder(BarStyle.color(focused ? BarStyle.you : BarStyle.line), lineWidth: focused ? 2 : 1))
            .opacity(bar.boxEnabled ? 1 : 0.6)
    }

    @ViewBuilder private var buttons: some View {
        if bar.heldHere {
            Button("Now") { bar.sendNow() }.buttonStyle(BarButtonStyle(filled: false))
                .help("Send this message now (Enter; Cmd+Enter or Ctrl+Enter)")
                .accessibilityLabel("Send this message now").accessibilityIdentifier("native-reader-bar-now")
            Button { bar.undo() } label: { Text("Undo \(bar.holdLeft)").monospacedDigit() }.buttonStyle(BarButtonStyle(filled: false))
                .help("Take the message back before it is sent (Esc)").accessibilityIdentifier("native-reader-bar-undo")
        } else if !bar.commandOpen.isEmpty {
            Button("Keep") { bar.keepCommand() }.buttonStyle(BarButtonStyle(filled: false))
                .help("Do not send the command (Esc)").accessibilityIdentifier("native-reader-bar-keep")
            Button("Confirm \(bar.commandOpen)") { bar.press() }.buttonStyle(BarButtonStyle(filled: true)).disabled(!bar.canSend)
                .help("Send \(bar.commandOpen) now (Enter)").accessibilityIdentifier("native-reader-bar-send")
        } else {
            Button(batchCount > 0 ? "Send \(batchTotal)" : "Send") { bar.press() }.buttonStyle(BarButtonStyle(filled: true))
                .disabled(!bar.canSend || bar.overLimit)
                .help("Send to the session's Herdr pane (Enter; Shift+Enter for a new line)")
                .accessibilityIdentifier("native-reader-bar-send")
        }
    }
}

/// The reader's bottom slot: the bar when the model has one. Another machine's conversation has one line in its place, which says why.
public struct MessageBarSlot: View {
    @ObservedObject var model: ReaderModel
    public init(model: ReaderModel) { self.model = model }
    public var body: some View {
        if let bar = model.bar {
            if let machine = model.farMachine { ReadOnlyLine(words: FarRules.barLine(machine, in: model.machines)) }
            else { MessageBar(bar: bar).id(ObjectIdentifier(bar)) }
        }
    }
}

/// The bar's place for a conversation that is read only, in the bar's own surface: the rule above it, the paper, the reading column.
struct ReadOnlyLine: View {
    let words: String
    var body: some View {
        Text(words)
            .font(.system(size: BarStyle.small)).foregroundStyle(BarStyle.color(BarStyle.muted))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: BarStyle.column)
            .frame(maxWidth: .infinity)
            .background(BarStyle.color(BarStyle.paper))
            .overlay(alignment: .top) { Rectangle().fill(BarStyle.color(BarStyle.line)).frame(height: 1) }
            .accessibilityIdentifier("native-reader-bar-read-only")
    }
}

/// Pictures on the pasteboard, when it holds no words (words win, as on the page: a copy from a document carries its pictures beside its text, and the
/// text is what was meant). A screenshot's TIFF is made PNG, the form the reader takes.
enum PasteboardImages {
    static func read() -> [PickedFile] {
        #if os(macOS)
        let pb = NSPasteboard.general
        if let words = pb.string(forType: .string), !words.isEmpty { return [] }
        if let d = pb.data(forType: .png) { return [PickedFile(name: "pasted-image.png", type: "image/png", data: d)] }
        if let d = pb.data(forType: NSPasteboard.PasteboardType("public.jpeg")) { return [PickedFile(name: "pasted-image.jpg", type: "image/jpeg", data: d)] }
        if let d = pb.data(forType: .tiff), let png = NSBitmapImageRep(data: d)?.representation(using: .png, properties: [:]) {
            return [PickedFile(name: "pasted-image.png", type: "image/png", data: png)]
        }
        return []
        #else
        let pb = UIPasteboard.general
        if pb.hasStrings { return [] }
        return (pb.images ?? []).compactMap { $0.pngData() }.map { PickedFile(name: "pasted-image.png", type: "image/png", data: $0) }
        #endif
    }
}

enum Pasteboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

// MARK: The text view

#if os(macOS)
final class BarNSTextView: NSTextView, BarTextView {
    var onKey: ((BarKey) -> Bool)?
    /// A click, a key, a paste or a drop in the box (slice E2: a Watch column counts it as use).
    var onUse: (() -> Void)?
    /// The box took or gave up the keyboard.
    var onFocus: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let taken = super.becomeFirstResponder()
        if taken { onFocus?(true) }
        return taken
    }

    override func resignFirstResponder() -> Bool {
        let given = super.resignFirstResponder()
        if given { onFocus?(false) }
        return given
    }

    override func mouseDown(with event: NSEvent) {
        onUse?()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onUse?()
        super.rightMouseDown(with: event)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let taken = super.performDragOperation(sender)
        if taken { onUse?() }
        return taken
    }

    var selection: NSRange {
        get { selectedRange() }
        set { setSelectedRange(newValue) }
    }

    override func keyDown(with event: NSEvent) {
        onUse?()
        // An input method that is composing owns every key, Enter and Escape included.
        if !hasMarkedText() {
            let flags = event.modifierFlags.intersection([.shift, .option, .command, .control])
            switch event.keyCode {
            case 36, 76:
                if flags == [.command] || flags == [.control] {
                    // Cmd+Enter and Ctrl+Enter add to the batch; with nothing to take them they do nothing.
                    _ = onKey?(.addEnter); return
                }
                if onKey?(flags.isEmpty ? .enter : .shiftEnter) == true { return }
                if !flags.isEmpty { insertNewlineIgnoringFieldEditor(nil); return }
            case 53:
                if onKey?(.escape) == true { return }
            case 126 where flags.isEmpty: if onKey?(.up) == true { return }
            case 125 where flags.isEmpty: if onKey?(.down) == true { return }
            case 48 where flags.isEmpty: if onKey?(.tab) == true { return }
            case 45 where flags == [.control]: if onKey?(.controlN) == true { return }
            case 35 where flags == [.control]: if onKey?(.controlP) == true { return }
            default: break
            }
        }
        super.keyDown(with: event)
    }

    func insert(_ text: String) { insertText(text, replacementRange: selectedRange()) }

    var hasFocus: Bool { window?.firstResponder === self }
    var isComposing: Bool { hasMarkedText() }

    func replaceText(_ text: String) {
        string = text
        undoManager?.removeAllActions()
    }

    private var liveMarked = false
    func markLive(_ range: Range<Int>?) {
        guard let storage = textStorage else { return }
        let live = range.flatMap { $0.isEmpty || $0.upperBound > storage.length ? nil : NSRange(location: $0.lowerBound, length: $0.count) }
        guard live != nil || liveMarked else { return }
        storage.beginEditing()
        storage.addAttribute(.foregroundColor, value: NSColor.textColor, range: NSRange(location: 0, length: storage.length))
        // A system colour, so it follows light and dark: `textColor` with an alpha is fixed when it is made, and was black on the dark box.
        if let live { storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: live) }
        storage.endEditing()
        liveMarked = live != nil
    }

    /// Called with the pictures on the pasteboard when it holds no words; true when the bar took them.
    var onPasteImages: (([PickedFile]) -> Bool)?
    override func paste(_ sender: Any?) {
        onUse?()
        let images = PasteboardImages.read()
        if !images.isEmpty, onPasteImages?(images) == true { return }
        super.paste(sender)
    }

    func caretRect() -> CGRect? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let glyph = lm.glyphIndexForCharacter(at: min(selectedRange().location, max(0, (string as NSString).length - 1)))
        return lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 0), in: tc)
    }
}

struct BarTextEditor: NSViewRepresentable {
    @ObservedObject var bar: MessageBarModel
    @Binding var focused: Bool

    func makeCoordinator() -> Coordinator { Coordinator(bar) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.borderType = .noBorder
        let tv = BarNSTextView()
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true; tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainerInset = NSSize(width: 4, height: 8)
        tv.isRichText = false; tv.allowsUndo = true; tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false; tv.isAutomaticDashSubstitutionEnabled = false; tv.isAutomaticTextReplacementEnabled = false
        tv.font = NSFont.systemFont(ofSize: MessageBar.font)
        tv.delegate = context.coordinator
        tv.onKey = { [weak bar] key in MainActor.assumeIsolated { bar?.handle(key) ?? false } }
        tv.onUse = { [weak bar] in MainActor.assumeIsolated { bar?.noteUse() } }
        // After this turn of the run loop: focus can move while SwiftUI is updating the view.
        let focus = $focused
        tv.onFocus = { [weak bar, weak tv] has in
            DispatchQueue.main.async {
                focus.wrappedValue = has
                if !has { bar?.textBoxLostFocus(windowIsActive: NSApp.isActive && tv?.window?.isKeyWindow == true) }
            }
        }
        tv.onPasteImages = { [weak bar] images in MainActor.assumeIsolated { bar?.paste(images: images) ?? false } }
        scroll.documentView = tv
        context.coordinator.textView = tv
        bar.textView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = context.coordinator.textView else { return }
        tv.isEditable = bar.boxEnabled
        tv.isSelectable = bar.entry != nil
        context.coordinator.show(bar.text)
        if context.coordinator.focusToken != bar.focusToken {
            context.coordinator.focusToken = bar.focusToken
            tv.window?.makeFirstResponder(tv)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        let bar: MessageBarModel
        weak var textView: BarNSTextView?
        var focusToken = 0
        /// The box's own undo, apart from the window's, so it can be emptied alone.
        let undo = UndoManager()
        /// The conversation whose words the history is about.
        private var undoOf: String?
        init(_ bar: MessageBarModel) { self.bar = bar; focusToken = bar.focusToken; undoOf = bar.conversation }
        func undoManager(for view: NSTextView) -> UndoManager? { undo }
        /// The box draws the model's words. Not while an input method is composing in it. Words that came from elsewhere (another bar, a send) and
        /// another conversation start a new undo history: a step from before them would cut or double words, or bring one conversation's into another.
        func show(_ words: String) {
            if bar.conversation != undoOf { undoOf = bar.conversation; undo.removeAllActions() }
            guard let tv = textView, tv.string != words, !tv.hasMarkedText() else { return }
            tv.string = words
            undo.removeAllActions()
        }
        func textDidChange(_ notification: Notification) {
            guard let tv = textView, tv.string != bar.text else { return }
            bar.userEdit(tv.string)
        }
        /// While dictation writes into the conversation's box the person's typing is refused, as the page refuses it, so the words that arrive cannot land among keystrokes.
        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool { !bar.dictating }
        func textViewDidChangeSelection(_ notification: Notification) { bar.selectionChanged() }
    }
}
#else
final class BarUITextView: UITextView, BarTextView {
    var string: String {
        get { text }
        set { text = newValue }
    }
    var selection: NSRange {
        get { selectedRange }
        set { selectedRange = newValue }
    }
    func insert(_ text: String) { insertText(text) }
    func caretRect() -> CGRect? { selectedTextRange.map { caretRect(for: $0.end) } }
    var hasFocus: Bool { isFirstResponder }
    var isComposing: Bool { markedTextRange != nil }

    private var liveMarked = false
    func markLive(_ range: Range<Int>?) {
        let live = range.flatMap { $0.isEmpty || $0.upperBound > textStorage.length ? nil : NSRange(location: $0.lowerBound, length: $0.count) }
        guard live != nil || liveMarked else { return }
        textStorage.beginEditing()
        textStorage.addAttribute(.foregroundColor, value: UIColor.label, range: NSRange(location: 0, length: textStorage.length))
        if let live { textStorage.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: live) }
        textStorage.endEditing()
        liveMarked = live != nil
    }

    /// Called with the pictures on the pasteboard when it holds no words; true when the bar took them.
    var onPasteImages: (([PickedFile]) -> Bool)?
    override func paste(_ sender: Any?) {
        let images = PasteboardImages.read()
        if !images.isEmpty, onPasteImages?(images) == true { return }
        super.paste(sender)
    }
}

struct BarTextEditor: UIViewRepresentable {
    @ObservedObject var bar: MessageBarModel
    @Binding var focused: Bool

    func makeCoordinator() -> Coordinator { Coordinator(bar, focused: $focused) }

    func makeUIView(context: Context) -> BarUITextView {
        let tv = BarUITextView()
        tv.backgroundColor = .clear
        tv.font = UIFont.systemFont(ofSize: MessageBar.font)
        tv.textContainerInset = UIEdgeInsets(top: 8, left: 4, bottom: 8, right: 4)
        tv.autocorrectionType = .default
        tv.delegate = context.coordinator
        tv.onPasteImages = { [weak bar] images in MainActor.assumeIsolated { bar?.paste(images: images) ?? false } }
        context.coordinator.textView = tv
        bar.textView = tv
        return tv
    }

    func updateUIView(_ tv: BarUITextView, context: Context) {
        tv.isEditable = bar.boxEnabled
        if tv.text != bar.text && tv.markedTextRange == nil { tv.text = bar.text }
        if context.coordinator.focusToken != bar.focusToken {
            context.coordinator.focusToken = bar.focusToken
            tv.becomeFirstResponder()
        }
    }

    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        let bar: MessageBarModel
        weak var textView: BarUITextView?
        var focusToken = 0
        let focused: Binding<Bool>
        init(_ bar: MessageBarModel, focused: Binding<Bool>) { self.bar = bar; self.focused = focused; focusToken = bar.focusToken }
        func textViewDidBeginEditing(_ textView: UITextView) { DispatchQueue.main.async { [focused] in focused.wrappedValue = true } }
        func textViewDidEndEditing(_ textView: UITextView) {
            bar.textBoxLostFocus(windowIsActive: true)
            DispatchQueue.main.async { [focused] in focused.wrappedValue = false }
        }
        func textViewDidChange(_ textView: UITextView) { if textView.text != bar.text { bar.userEdit(textView.text) } }
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool { !bar.dictating }
        func textViewDidChangeSelection(_ textView: UITextView) { bar.selectionChanged() }
    }
}
#endif
