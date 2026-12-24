// Copy on select (slice C5), as the reader's page has it: when a mouse selection in the conversation ends, the selected text goes to the clipboard,
// unless the selection is empty or blank, is the one copied last, or the toggle is off. The copy waits 0.8 s, so that a second selection or a click
// elsewhere in that moment leaves the clipboard as it was. The decisions are `Text/SelectCopyRules.swift`; this holds the toggle (kept by the app
// through `onEnabledChanged`), the last copy, the wait and the "Copied" note, and draws the header's toggle. Mac only in effect: a touch screen has no
// mouse selection, so nothing there ever asks it to copy and the header shows no toggle.
//
// A selection that code makes (a find, a jump) goes through `ReaderController.selectedRange`, never through the mouse hook, so it never copies.
// The clipboard it writes to is the controller's pasteboard hook (`codePasteboard`): a check gives its own, and never the owner's.
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor public final class CopyOnSelect: ObservableObject {
    struct Job { var range: NSRange; var text: String; var signature: String }

    /// Whether a mouse selection that ends is copied. On by default; the app keeps it in its preferences.
    @Published public var enabled = true {
        didSet {
            guard enabled != oldValue else { return }
            if !enabled { wait?.cancel() }
            onEnabledChanged?(enabled)
        }
    }
    /// The word "Copied" is showing in the header (for about a second after a copy).
    @Published public private(set) var copied = false
    /// The toggle changed: the app writes it to its preferences.
    public var onEnabledChanged: ((Bool) -> Void)?

    /// What the view gives it (`attach`): the selection now, the text of a range as a copy writes it, and where the copy goes.
    var selection: () -> NSRange = { NSRange(location: 0, length: 0) }
    var text: (NSRange) -> String = { _ in "" }
    var write: (String) -> Void = { _ in }
    var noteSeconds = 1.1

    private var wait: SelectCopyRules.Wait<Job>?
    private var last: String?
    private var noteTask: Task<Void, Never>?

    public init() { configure { SelectCopyRules.Wait<Job>(run: $0) } }

    /// For a test: the wait made with a clock of its own.
    init(makeWait: (@escaping @MainActor (Job) -> Void) -> SelectCopyRules.Wait<Job>) { configure(makeWait) }

    private func configure(_ makeWait: (@escaping @MainActor (Job) -> Void) -> SelectCopyRules.Wait<Job>) {
        wait = makeWait { [weak self] job in self?.fire(job) }
    }

    /// Takes the controller's selection, text and pasteboard, and its mouse hook.
    func attach(_ c: ReaderController) {
        take(c)
        watch(c)
    }

    /// The mouse hook alone, for a second text (the Documents view's): a selection that ends in a text is copied from that text.
    func watch(_ c: ReaderController) {
        c.onSelectionEnded = { [weak self, weak c] in
            guard let self, let c else { return }
            self.take(c)
            self.selectionEnded()
        }
    }

    private func take(_ c: ReaderController) {
        selection = { [weak c] in c?.selectedRange ?? NSRange(location: 0, length: 0) }
        text = { [weak c] in c?.copyText($0) ?? "" }
        write = { [weak c] in c?.writeSelectionCopy($0) }
    }

    /// A mouse selection ended (a drag, a double click, a triple click): decides, then waits to copy. An empty selection (a click elsewhere) and a
    /// repeat of the last copy drop the copy that was waiting.
    func selectionEnded() {
        guard enabled else { return }
        let r = selection()
        let words = r.length > 0 ? text(r) : ""
        switch SelectCopyRules.decide(text: words, collapsed: r.length == 0, signature: "\(r.location):\(r.length):\(words.hashValue)", previous: last) {
        case .skip: wait?.cancel()
        case .copy(let t, let signature): wait?.arm(Job(range: r, text: t, signature: signature))
        }
    }

    /// The wait is over: copies when the selection is still the one that was waiting (a selection that moved or went, or another conversation, is not).
    private func fire(_ job: Job) {
        guard enabled, selection() == job.range else { return }
        last = job.signature
        write(job.text)
        copied = true
        noteTask?.cancel()
        let seconds = noteSeconds
        noteTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { self?.copied = false }
        }
    }

    /// The pointer is on "Comment on this" (slice Q9): a waiting copy waits; leaving starts its wait again; commenting drops it.
    func hold() { wait?.hold() }
    func release() { wait?.release() }
    func cancelWaiting() { wait?.cancel() }

    /// For a check: whether a copy is waiting.
    public var isWaiting: Bool { wait?.pending ?? false }
}

extension ReaderController {
    /// A mouse selection ended. The Mac text view calls it once its own tracking of the drag is over; a check calls it after making a selection through
    /// `selectedRange`, which never calls it by itself.
    public func mouseSelectionEnded() { onSelectionEnded?(); offerComment() }

    /// Where a copy on select writes: the text, as plain text, to the controller's pasteboard (the system's unless a check gave its own).
    func writeSelectionCopy(_ text: String) {
        #if os(macOS)
        codePasteboard.clearContents()
        codePasteboard.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

/// The header's toggle and its note (the page's "Copy on select" button and its "Copied" note). Only on the Mac. The note is the button's own label for
/// about a second. Both words sit in one stack and one is shown at a time, so the button keeps the width of "Copy on select" and nothing beside it moves
/// when the note comes and goes.
struct CopyOnSelectItem: View {
    @ObservedObject var copy: CopyOnSelect

    var body: some View {
        #if os(macOS)
        Button { copy.enabled.toggle() } label: {
            ZStack {
                Text("Copy on select").opacity(copy.copied ? 0 : 1)
                Text("Copied").opacity(copy.copied ? 1 : 0).accessibilityHidden(true)
            }
        }
        .buttonStyle(HeaderPillStyle(pressed: copy.enabled))
        .fixedSize()
        .help(copy.enabled ? "Copy selected text to the clipboard" : "Do not copy selected text to the clipboard")
        .accessibilityAddTraits(copy.enabled ? .isSelected : [])
        .accessibilityIdentifier("native-reader-copy-on-select")
        #else
        EmptyView()
        #endif
    }
}
