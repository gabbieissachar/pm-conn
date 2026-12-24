// The text view and what it does with a conversation (decision NR1=a): one TextKit 2 text view per conversation, `NSTextView` on the
// Mac and `UITextView` on the iPhone, holding every turn as one text storage. Find and copy go through the Mirror, so a table's
// words are found and copied; a selection takes a table whole (decision NR10). The platform branches differ in API names, apart from
// the iPhone's table placement (UIKit never shows an attachment's view: TableViews.swift).
//
// Never touch `layoutManager` on the Mac: it switches the view back to TextKit 1 for good.
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

#if os(macOS)
/// Copy writes a table's words in place of its attachment; find uses the controller's NSTextFinder, whose client sees table words.
final class ReaderNSTextView: NSTextView {
    weak var controller: ReaderController?
    /// A link took the click now being followed in `mouseDown` (`clicked(onLink:)` sets it): `mouseDown` then leaves the click to that link.
    private var onLink = false
    /// The least room kept at each side of the cards: the page's own 12. Wider than the page's column (680 pt) the cards sit in a centred column, as the page's do:
    /// the side inset follows the view's width (`ReaderColumn`), so nothing built or cached depends on it, and `placeTables` reads the inset it finds.
    static let gutter: CGFloat = PageTokens.Width.gutter
    override func setFrameSize(_ newSize: NSSize) {
        let inset = ReaderColumn.sideInset(width: newSize.width, gutter: Self.gutter)
        if textContainerInset.width != inset { textContainerInset = NSSize(width: inset, height: textContainerInset.height) }
        super.setFrameSize(newSize)
    }
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let c = controller else { return super.writeSelection(to: pboard, types: types) }
        return MainActor.assumeIsolated { c.write(selectedRange(), to: pboard) }
    }
    /// A click on one of the reader's own links (a fold, Copy, a file path) is the controller's; any other link is the system's.
    override func clicked(onLink link: Any, at charIndex: Int) {
        onLink = true
        let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
        // Every link of the reader's own scheme is the controller's, even one that does not read back (it then does nothing): the system is
        // never handed an address it cannot open.
        if let url, url.scheme?.lowercased() == ReaderAction.scheme {
            if let c = controller { MainActor.assumeIsolated { _ = c.activate(url, at: charIndex) } }
            return
        }
        super.clicked(onLink: link, at: charIndex)
    }
    /// Cmd+Enter (or Ctrl+Enter) with a passage selected is "Comment on this" (slice Q9). A message box's Send holds the same keys, and a key equivalent goes down
    /// the window's views, where that button's shortcut can have it before this view is asked. So a local monitor sees the key first: it is here while the view is in
    /// a window, takes the key only while this view has the keyboard and the selection can be commented, or a table cell inside it has words selected, and passes every
    /// other key on.
    private(set) var commentKeyMonitor: Any?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            if let m = commentKeyMonitor { NSEvent.removeMonitor(m) }
            commentKeyMonitor = nil
        } else if commentKeyMonitor == nil {
            commentKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                // AppKit calls a local monitor on the main thread. A taken key is nil, so it is kept apart from "there is no view any more".
                let taken = MainActor.assumeIsolated { self.map { $0.passCommentKey(event) == nil } ?? false }
                return taken ? nil : event
            }
        }
    }
    /// What the monitor hands back for a key: nil when it was taken. A test and a UI check call this. With words selected in a table cell the key is taken and nothing
    /// happens: those words cannot be commented, and a Send must not have it. Once a press is taken, the held key's repeats are taken too, whatever has the keyboard by
    /// then, so they never reach a Send. The next fresh press ends that.
    func passCommentKey(_ event: NSEvent) -> NSEvent? {
        guard let window, event.windowNumber == window.windowNumber, let c = controller else { return event }
        let held = event.modifierFlags, code = event.keyCode, repeated = event.isARepeat, focused = window.firstResponder === self
        let pressed = CommentRules.isCommentKey(code: code, command: held.contains(.command), control: held.contains(.control), shift: held.contains(.shift),
                                                option: held.contains(.option), isRepeat: repeated)
        let inCell = holdsSelectionInside
        let taken: Bool = MainActor.assumeIsolated {
            if repeated, c.comment.keyHeld, code == 36 || code == 76 { return true }
            c.comment.keyHeld = pressed && (inCell || (focused && c.commentOnSelection()))
            return c.comment.keyHeld
        }
        return taken ? nil : event
    }
    /// The keyboard is on a view inside this one and words are selected there: a table cell is a text of its own, with its own field editor.
    private var holdsSelectionInside: Bool {
        guard let inner = window?.firstResponder as? NSView, inner !== self, inner.isDescendant(of: self) else { return false }
        return ((inner as? NSTextInputClient)?.selectedRange().length ?? 0) > 0
    }
    /// A selection that is no longer the one "Comment on this" was offered for takes the button away.
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        MainActor.assumeIsolated { controller?.selectionMoved() }
    }
    /// A click or a key in the reader is "use" for a host that keeps count (a Watch column's least-recently-used order); the text view still does what it did.
    /// NSTextView follows a whole drag, a double click and a triple click inside `mouseDown` and returns when the button is up, so the selection is final
    /// after `super` (a separate `mouseUp` is not delivered after a drag). Copy on select looks at it then (slice C5).
    override func mouseDown(with event: NSEvent) {
        MainActor.assumeIsolated { controller?.onUse?() }
        onLink = false
        super.mouseDown(with: event)
        // A plain click on a button but off its words (a row's empty part, Copy's border): no link took it and nothing was selected.
        if !onLink, event.clickCount == 1, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty, selectedRange().length == 0 {
            let point = convert(event.locationInWindow, from: nil)
            MainActor.assumeIsolated { _ = controller?.clickButton(at: point) }
        }
        MainActor.assumeIsolated { controller?.mouseSelectionEnded() }
    }
    override func keyDown(with event: NSEvent) {
        MainActor.assumeIsolated { controller?.onUse?() }
        // The page's bare keys (slices C2 and Q5): only a plain key, and only when this view has the key (it is the first responder), so a key typed in the
        // message bar, the find field or any other field never gets here. A key with a modifier is the system's (`JumpRules.isBare`).
        let held = event.modifierFlags
        if let key = event.charactersIgnoringModifiers, key.count == 1,
           JumpRules.isBare(key: key, command: held.contains(.command), option: held.contains(.option), control: held.contains(.control), shift: held.contains(.shift)),
           let c = controller, MainActor.assumeIsolated({ c.onKey?(key) ?? false }) { return }
        super.keyDown(with: event)
        // A selection made with the keys offers "Comment on this" as one made with the mouse does (the page: Shift or an arrow).
        if held.contains(.shift) || (123...126).contains(event.keyCode) { MainActor.assumeIsolated { controller?.offerComment() } }
    }
    override func performTextFinderAction(_ sender: Any?) {
        guard let c = controller, let tag = (sender as? NSValidatedUserInterfaceItem)?.tag, let action = NSTextFinder.Action(rawValue: tag) else { return }
        MainActor.assumeIsolated { c.finder.performAction(action) }
    }
    override func performFindPanelAction(_ sender: Any?) { performTextFinderAction(sender) }
    override func layout() {
        super.layout()
        MainActor.assumeIsolated { controller?.placeTables(); controller?.checkWidth() }
    }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(performTextFinderAction(_:)) || item.action == #selector(performFindPanelAction(_:)),
           let c = controller, let action = NSTextFinder.Action(rawValue: item.tag) {
            return MainActor.assumeIsolated { c.finder.validateAction(action) }
        }
        return super.validateUserInterfaceItem(item)
    }
}
typealias PTextView = ReaderNSTextView

/// The scroll view that holds the find bar: it says when the bar comes and goes, which is when the hidden texts of closed folds are made and
/// dropped (slice F1).
final class ReaderScrollView: NSScrollView {
    var onFindBar: ((Bool) -> Void)?
    override var isFindBarVisible: Bool {
        didSet { if isFindBarVisible != oldValue { onFindBar?(isFindBarVisible) } }
    }
}

/// The view a `ReaderHost` installs, one for the life of its controller. It says when it comes into a window and when it leaves one: that is when the reader is
/// on screen and when it is not. SwiftUI's appear and disappear did not say it: a change of the number of Watch columns left a column that was on screen marked
/// not visible (ROADMAP N213). The likely cause, not observed: the rebuilt column's new `ReaderView` appears before the old one disappears.
/// It also keeps a reader that follows the end at the end when its height changes (the dock under it grows or shrinks).
final class ReaderContainerView: NSView {
    weak var controller: ReaderController?
    var onInstalledChange: ((Bool) -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onInstalledChange?(window != nil)
    }
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        let follow = MainActor.assumeIsolated { bounds.height != oldSize.height && controller?.followsEnd == true }
        super.resizeSubviews(withOldSize: oldSize)
        if follow { MainActor.assumeIsolated { controller?.scrollToBottom() } }
    }
}
#else
final class ReaderUITextView: UITextView {
    weak var controller: ReaderController?
    /// The least room at each side: the page's own 12; a view wider than the page's column (a phone on its side) centres the cards, as on the Mac (`ReaderColumn`).
    static let gutter: CGFloat = PageTokens.Width.gutter
    override func copy(_ sender: Any?) {
        guard let c = controller else { return super.copy(sender) }
        MainActor.assumeIsolated {
            let text = c.copyText(selectedRange)
            // A selection of nothing but labels copies nothing, and the pasteboard keeps what it had.
            if !(text.isEmpty && selectedRange.length > 0) { UIPasteboard.general.string = text }
        }
    }
    /// Cmd+Enter on a hardware keyboard is "Comment on this" (slice Q9).
    override var keyCommands: [UIKeyCommand]? { (super.keyCommands ?? []) + [UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(commentOnSelection))] }
    @objc private func commentOnSelection() { MainActor.assumeIsolated { _ = controller?.commentOnSelection() } }
    override func layoutSubviews() {
        let inset = ReaderColumn.sideInset(width: bounds.width, gutter: Self.gutter)
        if textContainerInset.left != inset || textContainerInset.right != inset {
            textContainerInset = UIEdgeInsets(top: textContainerInset.top, left: inset, bottom: textContainerInset.bottom, right: inset)
        }
        super.layoutSubviews()
        MainActor.assumeIsolated { controller?.placeTables(); controller?.checkWidth() }
    }
}

/// The view a `ReaderHost` installs, as on the Mac: it says when it comes into a window and when it leaves one (ROADMAP N213).
final class ReaderContainerView: UIView {
    weak var controller: ReaderController?
    var onInstalledChange: ((Bool) -> Void)?
    private var laidOutHeight: CGFloat = 0
    override func didMoveToWindow() {
        super.didMoveToWindow()
        onInstalledChange?(window != nil)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.height != laidOutHeight else { return }
        laidOutHeight = bounds.height
        MainActor.assumeIsolated { if controller?.followsEnd == true { controller?.scrollToBottom() } }
    }
}
typealias PTextView = ReaderUITextView
#endif

/// Where the reader is in a conversation, kept across a swap of the text: the turn at the top of the window and how far down it the
/// window starts.
public struct ReaderAnchor: Equatable {
    public let uid: String
    public let dy: CGFloat
    /// `dy` was measured from what the viewport holds, so the window is put back by the same measure.
    var measured = false
    /// `dy` is measured from the paragraph this many down the turn, not from the turn's start: where only a guess says where the start is.
    var into = 0
    /// The line that was at the window's top, when it was asked for (`anchor(byLine:)`, ROADMAP N180). The turn starts above the window, where
    /// TextKit 2 only estimates places; this line is drawn, so a put-back by it keeps the text under the window's top where it was.
    var line: ReaderAnchorLine?
}

/// The line at the window's top: where its first character is in the turn's words, those words, and how far below the line's top the window starts.
struct ReaderAnchorLine: Equatable {
    let offset: Int
    let dy: CGFloat
    let words: String

    /// Where that character is in the turn's words now (a turn rebuilt with a mark has other words here and there): the same place when everything
    /// before it is as it was, the same place from the end when everything after it is, and nil when it is between two changes.
    func offset(in now: String) -> Int? {
        let a = words as NSString, b = now as NSString
        if a.isEqual(to: now) { return offset }
        let shorter = min(a.length, b.length)
        var head = 0
        while head < shorter, a.character(at: head) == b.character(at: head) { head += 1 }
        if offset < head { return offset }
        var tail = 0
        while tail < shorter - head, a.character(at: a.length - 1 - tail) == b.character(at: b.length - 1 - tail) { tail += 1 }
        return offset >= a.length - tail ? b.length - (a.length - offset) : nil
    }
}

/// A click on a per-turn button, as a handler gets it: the button's name and argument, and the turn it was on (its id and its place).
public struct TurnAction: Equatable, Sendable {
    public let name: String
    public let arg: String?
    public let uid: String
    public let index: Int
    public init(name: String, arg: String?, uid: String, index: Int) { self.name = name; self.arg = arg; self.uid = uid; self.index = index }
}

@MainActor public final class ReaderController {
    public private(set) var storage = NSTextStorage()
    private(set) var mirror = Mirror()
    /// Where each turn starts in the storage, and its id and hash, in order.
    private(set) var turnStarts: [Int] = []
    public private(set) var uids: [String] = []
    private(set) var hashes: [UInt64] = []
    private(set) var textView: PTextView?
    /// The faded copies of what was just sent (ROADMAP N174): text after the last turn that is no turn. `turnStarts`, `uids` and `hashes` never
    /// count it, so the live update never sees it, and every "end of the last turn" is `turnsEnd`.
    private var sentShown: [PendingCopy] = []
    private var sentLength = 0
    private var turnsEnd: Int { storage.length - sentLength }
    /// A button on a faded copy was clicked: what it does, and the copy's number.
    var onSent: ((SendStatusLine.Action, Int) -> Void)?
    var contentStorage: NSTextContentStorage?
    let attributes = AttributeCache()
    /// Called after a find changes what is selected, and after each placement of tables (for a check).
    public var onChange: (() -> Void)?
    /// A click on a fold's line: its key (`reply`, `run:3`, ...) and the turn it is in. The model builds that turn again.
    public var onToggle: ((String, Int) -> Void)?
    /// The column's width is not the one the folded texts were cut for: the model cuts them again.
    var onWidth: (() -> Void)?
    /// The width the folded texts in the storage were cut for.
    private(set) var cutWidth = Clip.width
    /// A click on a file path: the absolute path, unchecked (the app checks it before it opens anything).
    public var onOpenFile: ((String) -> Void)?
    /// A click on a step row: the step's number in its turn and the turn's index. The model opens that step's sheet.
    public var onStep: ((Int, Int) -> Void)?
    /// A click on a per-turn button (`ReaderAction.turn`): the model looks the name up among the handlers slices registered.
    public var onTurnAction: ((TurnAction) -> Void)?
    /// The person clicked or pressed a key in the text (Mac only): a Watch column counts it for its use order.
    public var onUse: (() -> Void)?
    /// A plain key pressed while the text view has the key (Mac only): true when it was one of the reader's keys and was used (slices C2 and Q5).
    public var onKey: ((String) -> Bool)?
    /// The window is at the end of the text (`followsEnd`): the "New reply" pill goes then.
    var onEnd: (() -> Void)?
    /// The text changed under what was drawn on it (installed, a turn added or replaced): the search draws its marks again (slice Q5 part B).
    var onTextEdited: (() -> Void)?
    /// The find bar (Mac) or the find panel (iPhone) came on or went off. The model makes the hidden texts of closed folds while it is on.
    public var onFind: ((Bool) -> Void)?
    /// A match in hidden text is to be shown: the turn and the keys to open, outermost first. The model opens those not open.
    public var onReveal: ((String, [String]) -> Void)?
    /// Where a code box's Copy puts the code, when something other than the pasteboard wants it (a test).
    public var onCopyCode: ((String) -> Void)?
    /// How long a code box's Copy says how it went (`ReaderController+Buttons.swift`).
    public var copyNoteSeconds = 1.5
    var copyNoteTask: Task<Void, Never>?
    #if os(macOS)
    /// The pasteboard Copy writes to: the system's, unless a check gives its own.
    public var codePasteboard: NSPasteboard = .general
    #endif
    /// Links to other sessions (slice C5, `ReaderController+Links.swift`): the index the links in the text were made with, and what each turn keeps of
    /// them by turn id. How many turns a change of the index has edited in place, for a check.
    var sessionRefs: SessionRefs.Index = .empty
    var turnRefs: [String: TurnRefs] = [:]
    public internal(set) var sessionLinkEdits = 0
    /// Copy on select (slice C5, `CopyOnSelect.swift`): a mouse selection ended. Set by `CopyOnSelect.attach`.
    var onSelectionEnded: (() -> Void)?
    /// "Comment on this" (slice Q9, `ReaderController+Comment.swift`).
    let comment = CommentOffer()
    private let layoutDelegate = ReaderLayoutDelegate()
    /// Hands TextKit a header line laid out for the container's width in force (slice Q3b, `FlexParagraph.swift`).
    private let contentDelegate = ReaderContentDelegate()
    /// The view under the text view's own views that draws the bubbles, the cards and the capsules (slice Q3, `CardLook.swift`, `CardPlacement.swift`).
    var cardCanvas: CardCanvas?
    #if os(iOS)
    private let linkDelegate = ReaderLinkDelegate()
    #endif

    #if os(macOS)
    private let installed = ReaderContainerView()
    /// The view a host installs.
    public var container: NSView { installed }
    private(set) var scroll: NSScrollView?
    let finder = NSTextFinder()
    /// The finder's client, one for the life of the controller. `NSTextFinder.client` is `unowned(unsafe)`: it does not keep the client and is not cleared
    /// when the client goes, so a client replaced with each text was a freed object the finder still called.
    private(set) lazy var finderClient: FinderClient = FinderClient(controller: self)
    #else
    private let installed = ReaderContainerView()
    public var container: UIView { installed }
    var findInteraction: UIFindInteraction?
    var searcher: MirrorSearcher?
    #endif
    /// Whether the content storage still has this controller's delegate, for a check (UIKit's text view may name its own).
    var flexDelegateActive: Bool { contentStorage?.delegate === contentDelegate }
    /// How many of the laid-out fragments are header lines laid out for the width, and how many of those hold a tab now (a check on the phone reads them).
    var flexFragments: (lines: Int, tabbed: Int) {
        guard let tlm = textView?.textLayoutManager else { return (0, 0) }
        var lines = 0, tabbed = 0
        tlm.enumerateTextLayoutFragments(from: tlm.documentRange.location, options: []) { f in
            if let p = f.textElement as? FlexParagraph { lines += 1; if p.attributedString.string.contains("\t") { tabbed += 1 } }
            return true
        }
        return (lines, tabbed)
    }

    /// The tables placed over the text view now, by attachment.
    var placed: [ObjectIdentifier: (attachment: TableAttachment, host: TableHosting)] = [:]
    private var highlightedTables: Set<ObjectIdentifier> = []
    /// The reader follows the end: true while the window was last left at the end of the text. A live turn then scrolls with it;
    /// otherwise nothing on screen moves. Kept from the last scroll, because TextKit 2's estimated height can grow under a window that
    /// has not moved (second scout: the Mac's document grew from 2.9 to 4.6 million points while scrolling).
    public private(set) var followsEnd = true {
        didSet {
            if readsFromTop && followsEnd { followsEnd = false }
            if followsEnd { onEnd?() }
        }
    }
    /// A document is read from its start: this text never follows its end (slice Q10).
    var readsFromTop = false { didSet { if readsFromTop { followsEnd = false } } }
    #if os(macOS)
    private var scrollWatch: NSObjectProtocol?
    #else
    private var scrollWatch: NSKeyValueObservation?
    #endif
    private var settingScroll = false

    public init() { installed.controller = self }

    /// The reader's view came into a window (true) or left it (false), whichever host put it there.
    var onInstalledChange: ((Bool) -> Void)? {
        get { installed.onInstalledChange }
        set { installed.onInstalledChange = newValue }
    }

    private func scrolled() {
        guard !settingScroll else { return }
        followsEnd = isAtBottom
    }

    #if os(macOS)
    /// The text view, for a check that delivers it a key.
    public var hostedTextView: NSTextView? { textView }
    /// For a check: whether the text view watches for the "Comment on this" key, and what it hands back for one (nil: it took the key).
    public var watchesCommentKey: Bool { textView?.commentKeyMonitor != nil }
    public func passCommentKey(_ event: NSEvent) -> NSEvent? {
        guard let tv = textView else { return event }
        return tv.passCommentKey(event)
    }
    #endif

    /// Takes keyboard focus out of the text, so a column whose content is hidden takes no key.
    public func resignFocus() {
        #if os(macOS)
        if let tv = textView, let w = tv.window, w.firstResponder === tv { w.makeFirstResponder(nil) }
        #else
        _ = textView?.resignFirstResponder()
        #endif
    }

    /// Whether the text holds the keyboard now.
    public var holdsKeyboard: Bool {
        #if os(macOS)
        guard let tv = textView, let w = tv.window else { return false }
        return w.firstResponder === tv
        #else
        return textView?.isFirstResponder ?? false
        #endif
    }

    /// Gives the text the keyboard back when a view over it has closed, on the Mac, where its bare keys jump: only if nothing else has taken it since, so the
    /// window itself, `over` (the closed view's own text) or `stray` (a message box the person has not asked for or used) holds it. The iPhone is left alone:
    /// its on-screen keyboard would close.
    public func takeKeyboard(over: ReaderController? = nil, from stray: AnyObject? = nil) {
        #if os(macOS)
        guard let tv = textView, let w = tv.window else { return }
        let holder = w.firstResponder
        guard holder == nil || holder === w || (over?.textView != nil && holder === over?.textView) || (stray != nil && holder === stray) else { return }
        w.makeFirstResponder(tv)
        #endif
    }

    #if os(macOS)
    /// How wide the text view is in a column of this width. A scroll bar that is always shown takes room beside it (a mouse and no trackpad, or the choice in System Settings), and a
    /// view made as wide as the column was narrowed after the text was placed: every long conversation was cut twice, and a jump right after opening landed beside its turn.
    static func textWidth(column: CGFloat) -> CGFloat {
        max(200, NSScrollView.contentSize(forFrameSize: NSSize(width: column, height: 400), horizontalScrollerClass: nil, verticalScrollerClass: NSScroller.self, borderType: .noBorder,
                                          controlSize: .regular, scrollerStyle: NSScroller.preferredScrollerStyle).width)
    }
    #endif

    /// The width to cut folded texts for: the text container's, once the column has one.
    var clipWidth: CGFloat {
        let column = container.bounds.width
        guard column > 0 else { return Clip.width }
        if let w = textView?.textLayoutManager?.textContainer?.size.width, w > 0 { return w }
        #if os(macOS)
        let wide = Self.textWidth(column: column)
        return wide - 2 * ReaderColumn.sideInset(width: wide, gutter: ReaderNSTextView.gutter)
        #else
        return column - 2 * ReaderColumn.sideInset(width: column, gutter: ReaderUITextView.gutter)
        #endif
    }

    /// After a layout: a new width has the folded texts cut again, outside the layout.
    func checkWidth() {
        guard container.bounds.width > 0, abs(clipWidth - cutWidth) > 0.5 else { return }
        cutWidth = clipWidth
        DispatchQueue.main.async { [weak self] in self?.onWidth?() }
    }

    public var turnCount: Int { uids.count }
    public var length: Int { storage.length }
    public var isTextKit2: Bool { textView?.textLayoutManager != nil }

    // MARK: Showing a conversation

    /// Shows built turns in a new text view, in place of what was shown.
    func install(_ turns: [TurnText]) {
        let a = Assembler.assemble(turns, cache: attributes, sessions: sessionRefs, width: clipWidth)
        install(a, uids: turns.map(\.uid), hashes: turns.map(\.hash))
    }

    func install(_ a: Assembled, uids: [String], hashes: [UInt64]) {
        // The views below are replaced, and the find bar or panel with them: the hidden texts of the old text go.
        onFind?(false)
        clearHighlights()
        hideComment()
        #if os(macOS)
        // The finder lets go while its client still reads the old text and before the old scroll view, its find bar's container, is released:
        // `findBarContainer` is `unowned(unsafe)` too.
        finder.cancelFindIndicator()
        finder.noteClientStringWillChange()
        finder.client = nil
        finder.findBarContainer = nil
        finderClient.forgetMatches()
        #endif
        for (_, p) in placed { p.attachment.host = nil; TablePool.give(p.host) }
        placed = [:]
        // The page's own background is `--wash` and its cards are `--paper` on it: the canvas draws the cards, and what lies between them is the wash (slice Q3; slice Q2
        // painted the flat text on the paper). A document has no cards and lies on the paper (the page's `.doc-body`).
        let ground = PageTokens.color(readsFromTop ? "paper" : "wash")
        storage = a.text
        // Another text: no faded copy goes with it until the model lays its own.
        sentShown = []; sentLength = 0
        mirror = a.mirror
        sessionRefs = a.sessions
        cutWidth = a.width
        turnRefs = a.refs
        turnStarts = a.starts
        self.uids = uids
        self.hashes = hashes
        #if os(macOS)
        let content = NSTextContentStorage()
        content.delegate = contentDelegate
        content.textStorage = storage
        let layout = NSTextLayoutManager()
        layout.delegate = layoutDelegate
        content.addTextLayoutManager(layout)
        content.primaryTextLayoutManager = layout
        let width = Self.textWidth(column: container.bounds.width)
        let tc = NSTextContainer(size: CGSize(width: width, height: 0))
        tc.lineFragmentPadding = PageTokens.linePadding   // the card's padding (slice Q3)
        tc.widthTracksTextView = true
        layout.textContainer = tc
        contentDelegate.container = tc
        contentStorage = content
        let sv = ReaderScrollView(frame: container.bounds)
        sv.onFindBar = { [weak self] on in MainActor.assumeIsolated { self?.onFind?(on) } }
        sv.autoresizingMask = [.width, .height]
        sv.hasVerticalScroller = true
        sv.drawsBackground = true
        sv.backgroundColor = ground
        sv.automaticallyAdjustsContentInsets = false
        let tv = ReaderNSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100), textContainer: tc)
        tv.isEditable = false
        tv.isSelectable = true
        tv.isRichText = true
        tv.usesFindBar = false
        tv.drawsBackground = true
        tv.backgroundColor = ground
        tv.textContainerInset = NSSize(width: ReaderColumn.sideInset(width: width, gutter: ReaderNSTextView.gutter), height: 12)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        // A link keeps the colour its run was built with (a web address is blue, a fold's line is quiet); the hand shows it can be clicked.
        tv.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        tv.controller = self
        let canvas = CardCanvas()
        cardCanvas = canvas
        tv.addSubview(canvas, positioned: .below, relativeTo: nil)
        sv.documentView = tv
        sv.contentView.postsBoundsChangedNotifications = true
        if let w = scrollWatch { NotificationCenter.default.removeObserver(w) }
        scrollWatch = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: sv.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scrolled(); self?.placeTables() }
        }
        scroll?.removeFromSuperview()
        container.addSubview(sv)
        scroll = sv
        finder.client = finderClient
        finder.findBarContainer = sv
        finder.isIncrementalSearchingEnabled = true
        #else
        // UIKit's own TextKit 2 stack: one built by hand never updates the content size, so the view cannot scroll (second scout, trap 3).
        let tv = ReaderUITextView(usingTextLayoutManager: true)
        tv.frame = container.bounds
        tv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tv.isEditable = false
        tv.isSelectable = true
        tv.backgroundColor = ground
        tv.textContainerInset = UIEdgeInsets(top: 12, left: ReaderUITextView.gutter, bottom: 12, right: ReaderUITextView.gutter)
        tv.alwaysBounceVertical = true
        let cs = tv.textLayoutManager?.textContentManager as? NSTextContentStorage
        cs?.delegate = contentDelegate
        contentDelegate.container = tv.textContainer
        cs?.textStorage = storage
        tv.textLayoutManager?.delegate = layoutDelegate
        tv.textContainer.lineFragmentPadding = PageTokens.linePadding   // the card's padding (slice Q3)
        tv.linkTextAttributes = [:]
        linkDelegate.controller = self
        tv.delegate = linkDelegate
        let tap = UITapGestureRecognizer(target: linkDelegate, action: #selector(ReaderLinkDelegate.tap(_:)))
        tap.delegate = linkDelegate
        tv.addGestureRecognizer(tap)
        contentStorage = cs
        tv.controller = self
        let canvas = CardCanvas()
        cardCanvas = canvas
        tv.insertSubview(canvas, at: 0)
        let s = MirrorSearcher(controller: self)
        let fi = UIFindInteraction(sessionDelegate: s)
        tv.isFindInteractionEnabled = false
        tv.addInteraction(fi)
        searcher = s
        findInteraction = fi
        textView?.removeFromSuperview()
        container.addSubview(tv)
        scrollWatch = tv.observe(\.contentOffset, options: []) { [weak self] _, _ in
            DispatchQueue.main.async { self?.scrolled() }
        }
        #endif
        textView = tv
        followsEnd = true
        onTextEdited?()
    }

    // MARK: Live edits (a new turn changes only the end of the text)

    /// Appends built turns at the end.
    func append(_ turns: [TurnText]) {
        guard !turns.isEmpty else { return }
        storage.beginEditing()
        liftSent()
        for t in turns {
            let base = storage.length
            let p = Assembler.piece(t, cache: attributes, sessions: sessionRefs, width: cutWidth)
            turnRefs[t.uid] = p.refs
            turnStarts.append(base)
            uids.append(t.uid); hashes.append(t.hash)
            storage.append(p.text)
            for x in p.tables { mirror.add(offset: base + x.offset, table: x.table, attachment: x.attachment) }
        }
        laySent()
        storage.endEditing()
        mirror.storageLength = storage.length
        #if os(macOS)
        finder.noteClientStringWillChange()
        #endif
        placeTables()
        onTextEdited?()
    }

    /// Replaces the turns from `index` on (a reply still being written grew, or an older turn changed).
    func replace(fromTurn index: Int, with turns: [TurnText]) {
        guard index < turnStarts.count else { append(turns); return }
        let start = turnStarts[index]
        mirror.removeHidden(uids: Set(uids[index...]))
        for u in uids[index...] { turnRefs[u] = nil }
        storage.beginEditing()
        liftSent()
        storage.deleteCharacters(in: NSRange(location: start, length: storage.length - start))
        turnStarts.removeSubrange(index...)
        uids.removeSubrange(index...); hashes.removeSubrange(index...)
        mirror.truncate(from: start)
        storage.endEditing()
        mirror.storageLength = storage.length
        guard turns.isEmpty else { append(turns); return }
        // Nothing to append, so the faded copies are put back here.
        storage.beginEditing()
        laySent()
        storage.endEditing()
        onTextEdited?()
    }

    /// Puts the same turns, put together again elsewhere, into the view that is there (the column has a new width). Only the text is swapped
    /// here: cutting and putting together a long conversation on the main thread would stop the app.
    func replaceText(with a: Assembled) {
        // The faded copies after the last turn are not in `a`: they come out with the old text and go back after the new.
        storage.beginEditing()
        liftSent()
        storage.setAttributedString(a.text)
        storage.endEditing()
        mirror = a.mirror
        storage.beginEditing()
        laySent()
        storage.endEditing()
        sessionRefs = a.sessions
        turnRefs = a.refs
        turnStarts = a.starts
        #if os(macOS)
        finder.noteClientStringWillChange()
        #endif
        placeTables()
        onTextEdited?()  // the marks of a search went with the old text
    }

    /// Replaces one turn's range in place (a fold opened or closed): the turns after it keep their order and move by the change in length;
    /// the tables of the old range go and those of the new one are recorded. Placement of the grids follows.
    func replaceTurn(at index: Int, with turn: TurnText) {
        guard index >= 0, index < turnStarts.count else { return }
        let start = turnStarts[index]
        let end = index + 1 < turnStarts.count ? turnStarts[index + 1] : turnsEnd
        let piece = Assembler.piece(turn, cache: attributes, sessions: sessionRefs, width: cutWidth)
        turnRefs[turn.uid] = piece.refs
        mirror.removeHidden(uids: [uids[index]])   // the new text has none until the model gives it its own
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: start, length: end - start), with: piece.text)
        storage.endEditing()
        let delta = piece.text.length - (end - start)
        if delta != 0 { for k in (index + 1)..<turnStarts.count { turnStarts[k] += delta } }
        hashes[index] = turn.hash
        mirror.replace(range: NSRange(location: start, length: end - start), newLength: piece.text.length, with: piece.tables.map { (start + $0.offset, $0.table, $0.attachment) })
        #if os(macOS)
        finder.noteClientStringWillChange()
        #endif
        // Lay the new text out now: TextKit 2 places what comes after it by the height it has for it, which until it is laid out is an
        // estimate, and the window's top line is put back by those places (the iPhone moved a turn 21 points without this).
        if let tlm = textView?.textLayoutManager, let r = textRange(NSRange(location: start, length: piece.text.length)) { tlm.ensureLayout(for: r) }
        placeTables()
        onTextEdited?()
    }

    /// A range inside turn `index` changed its length by `delta`: everything kept by place after it moves.
    func moveText(after range: NSRange, by delta: Int, inTurn index: Int) {
        guard index >= 0, index < turnStarts.count else { return }
        let inTurn = range.location - turnStarts[index]
        for k in (index + 1)..<turnStarts.count { turnStarts[k] += delta }
        if var kept = turnRefs[uids[index]] {
            for k in kept.runs.indices where kept.runs[k].offset > inTurn { kept.runs[k].offset += delta }
            turnRefs[uids[index]] = kept
        }
        mirror.replace(range: range, newLength: range.length + delta, with: [])
        #if os(macOS)
        finder.noteClientStringWillChange()
        #endif
    }

    /// Replaces the slots `index...` that these texts stand for, in place, in one edit (a run of wake-ups opened or closed, slice Q6): the turns keep their order, the ones after
    /// them move by the change in length, the tables of the old range go and those of the new texts are recorded. The texts are the same turns as the slots hold, one for each.
    func replaceTurns(at index: Int, with turns: [TurnText]) {
        guard index >= 0, !turns.isEmpty, index + turns.count <= turnStarts.count else { return }
        let last = index + turns.count - 1
        let start = turnStarts[index]
        let end = last + 1 < turnStarts.count ? turnStarts[last + 1] : turnsEnd
        let out = NSMutableAttributedString()
        var starts: [Int] = []
        let scratch = Mirror()
        var refs: [String: TurnRefs] = [:]
        _ = Assembler.append(turns, to: out, starts: &starts, mirror: scratch, cache: attributes, sessions: sessionRefs, refs: &refs, width: cutWidth)
        for t in turns { turnRefs[t.uid] = refs[t.uid] }
        mirror.removeHidden(uids: Set(turns.map(\.uid)))
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: start, length: end - start), with: out)
        storage.endEditing()
        let delta = out.length - (end - start)
        for (k, t) in turns.enumerated() { turnStarts[index + k] = start + starts[k]; hashes[index + k] = t.hash }
        if delta != 0 { for k in (last + 1)..<turnStarts.count { turnStarts[k] += delta } }
        var tables: [(offset: Int, table: TableModel, attachment: AnyObject)] = []
        for i in 0..<scratch.count { tables.append((start + scratch.offsets[i], scratch.tables[i], scratch.attachments[i])) }
        mirror.replace(range: NSRange(location: start, length: end - start), newLength: out.length, with: tables)
        #if os(macOS)
        finder.noteClientStringWillChange()
        #endif
        if let tlm = textView?.textLayoutManager, let r = textRange(NSRange(location: start, length: out.length)) { tlm.ensureLayout(for: r) }
        placeTables()
    }

    // MARK: The faded copies after the last turn

    /// Shows these faded copies after the last turn, in place of the ones there. `follow` is for a change the bar made: a plain message just
    /// sent shows at the end, where its reply will come, and a window already at the end stays there (the page's `redrawPending`); a reply to
    /// an older turn keeps your place. A caller that places the window itself passes false.
    func showSent(_ copies: [PendingCopy], follow: Bool) {
        guard copies != sentShown else { return }
        let new = copies.contains { c in !c.pointed && !sentShown.contains { $0.id == c.id } }
        let atEnd = followsEnd
        storage.beginEditing()
        liftSent()
        sentShown = copies
        laySent()
        storage.endEditing()
        #if os(macOS)
        finder.noteClientStringWillChange()
        #endif
        if let tlm = textView?.textLayoutManager, sentLength > 0, let r = textRange(NSRange(location: turnsEnd, length: sentLength)) { tlm.ensureLayout(for: r) }
        placeTables()
        if follow && (new || atEnd) { scrollToBottom() }
    }

    /// Something of the kind is laid now.
    var showsSent: Bool { !sentShown.isEmpty }

    /// The faded copies' text, for a check.
    public var sentText: String { (storage.string as NSString).substring(from: turnsEnd) }

    /// Takes the copies out of the text (before an edit at the end). Call inside `beginEditing`.
    private func liftSent() {
        guard sentLength > 0 else { return }
        storage.deleteCharacters(in: NSRange(location: turnsEnd, length: sentLength))
        sentLength = 0
        mirror.storageLength = storage.length
    }

    /// Puts them back after the last turn, on a line of their own. Call inside `beginEditing`.
    private func laySent() {
        guard !sentShown.isEmpty else { return }
        let text = PendingText.build(sentShown)
        let end = storage.length
        if end > 0, (storage.string as NSString).character(at: end - 1) != 0x0A { text.insert(NSAttributedString(string: "\n"), at: 0) }
        storage.append(text)
        sentLength = text.length
        mirror.storageLength = storage.length
    }

    // MARK: The reader's own links (a fold, Copy, a file path)

    /// What a click on one of the reader's own links does. false for any other link: the system takes those (a web address opens in the
    /// browser). `offset` is the clicked character.
    @discardableResult
    func activate(_ url: URL, at offset: Int) -> Bool {
        guard let action = ReaderAction(url) else { return false }
        switch action {
        case .toggle(let key): onToggle?(key, turnIndex(atOffset: offset))
        case .copyCode:
            if let code = codeText(at: offset) { showCopied(copyCode(code), at: offset) }
        case .file(let path): onOpenFile?(path)
        case .step(let i): onStep?(i, turnIndex(atOffset: offset))
        case .turn(let name, let arg):
            let index = turnIndex(atOffset: offset)
            if index >= 0, index < uids.count { onTurnAction?(TurnAction(name: name, arg: arg, uid: uids[index], index: index)) }
        case .sent(let action, let n): onSent?(action, n)
        }
        return true
    }

    /// The same, for a check: a link's text and the character it was clicked on.
    @discardableResult
    public func activate(link: String, atOffset offset: Int) -> Bool { URL(string: link).map { activate($0, at: offset) } ?? false }

    /// The code of the box at a character (its Copy line, or the code itself), as lines. nil when the character is not in a box.
    func codeText(at offset: Int) -> String? {
        guard offset >= 0, offset < storage.length, storage.attribute(Styles.boxKey, at: offset, effectiveRange: nil) as? Int == Styles.boxCode else { return nil }
        let ns = storage.string as NSString
        var line = ns.paragraphRange(for: NSRange(location: offset, length: 0))
        // On Copy's line the code is the paragraph after it.
        if ContentLook.deco(storage.attribute(ContentLook.decoKey, at: line.location, effectiveRange: nil)).contains(.codeHead) {
            guard NSMaxRange(line) < ns.length else { return "" }
            line = ns.paragraphRange(for: NSRange(location: NSMaxRange(line), length: 0))
        }
        // A cut box keeps all of its code at its line end.
        if let whole = storage.attribute(ContentLook.codeKey, at: NSMaxRange(line) - 1, effectiveRange: nil) as? String { return whole }
        var text = ns.substring(with: line)
        if text.hasSuffix("\n") { text.removeLast() }
        return text.replacingOccurrences(of: "\u{2028}", with: "\n")
    }

    /// Copy for the step sheet: the same destination as a code box's Copy.
    func copyText(toPasteboard text: String) { copyCode(text) }

    @discardableResult
    private func copyCode(_ code: String) -> Bool {
        if let h = onCopyCode { h(code); return true }
        #if os(macOS)
        codePasteboard.clearContents()
        return codePasteboard.setString(code, forType: .string)
        #else
        UIPasteboard.general.string = code
        return true
        #endif
    }

    /// The link text of a file path, as the text maker writes it, for a check that clicks one.
    public static func fileLink(forPath path: String) -> String { ReaderAction.file(path).link }

    /// The first character of the `index`th use of a link in a turn's text.
    public func offset(ofLink link: String, inTurn uid: String, index: Int = 0) -> Int? {
        guard let i = uids.lastIndex(of: uid), let url = URL(string: link) else { return nil }
        let end = i + 1 < turnStarts.count ? turnStarts[i + 1] : turnsEnd
        var found: Int? = nil
        var seen = 0
        storage.enumerateAttribute(.link, in: NSRange(location: turnStarts[i], length: end - turnStarts[i]), options: []) { v, r, stop in
            if let u = v as? URL, u == url {
                if seen == index { found = r.location; stop.pointee = true }
                seen += 1
            }
        }
        return found
    }

    /// How many runs of a turn are links whose address starts with `prefix`, for a check.
    public func linkCount(prefix: String, inTurn uid: String) -> Int {
        guard let i = uids.lastIndex(of: uid) else { return 0 }
        let end = i + 1 < turnStarts.count ? turnStarts[i + 1] : turnsEnd
        var n = 0
        storage.enumerateAttribute(.link, in: NSRange(location: turnStarts[i], length: end - turnStarts[i]), options: []) { v, _, _ in
            if let u = v as? URL, u.absoluteString.hasPrefix(prefix) { n += 1 }
        }
        return n
    }

    /// A turn's text as the storage holds it, and where it starts, for a check.
    public func turnText(_ uid: String) -> String {
        guard let i = uids.lastIndex(of: uid) else { return "" }
        let end = i + 1 < turnStarts.count ? turnStarts[i + 1] : turnsEnd
        return (storage.string as NSString).substring(with: NSRange(location: turnStarts[i], length: end - turnStarts[i]))
    }
    public func turnStart(_ uid: String) -> Int? { uids.lastIndex(of: uid).map { turnStarts[$0] } }

    /// The index of the turn holding a storage offset, for a check.
    public func turnContaining(offset: Int) -> Int { turnIndex(atOffset: offset) }

    /// How many code boxes TextKit has laid out with the box fragment (lays the whole text out), for a check. The asks box is counted apart
    /// (`askBoxFragmentCount`), so a check of the code boxes keeps its meaning.
    public func boxFragmentCount() -> Int { boxFragmentCount(tinted: false) }

    /// How many asks boxes (slice C4) TextKit has laid out with the box fragment, for a check.
    public func askBoxFragmentCount() -> Int { boxFragmentCount(tinted: true) }

    /// How many permission cards (slice Q11) TextKit has laid out with the box fragment, for a check.
    public func permissionCardFragmentCount() -> Int { boxFragmentCount(tinted: false, card: true) }

    private func boxFragmentCount(tinted: Bool, card: Bool = false) -> Int {
        guard let tlm = textView?.textLayoutManager else { return 0 }
        var n = 0
        tlm.enumerateTextLayoutFragments(from: tlm.documentRange.location, options: [.ensuresLayout]) { f in
            // A permission card counts once, at its first paragraph; a faded copy is neither box. The line with Copy and the code under it are one box.
            if let box = f as? ReaderBoxFragment, box.sent == nil, box.tinted == tinted, !box.isHead, card ? box.startsCard : box.card == .off { n += 1 }
            return true
        }
        return n
    }

    // MARK: Copy (decision NR10: a table copies whole, as tab-separated rows)

    /// The text of a copy: a table as its words, and none of the reader's own labels (a fold's line, "Show less", a code box's Copy line).
    public func copyText(_ r: NSRange) -> String { mirror.copyText(storage, range: clamp(r)) }

    func copyRTF(_ r: NSRange) -> Data? {
        let piece = mirror.copyAttributed(storage, range: clamp(r), tableAttributes: [.font: Styles.font(FontKey(size: 13))])
        return try? piece.data(from: NSRange(location: 0, length: piece.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }

    #if os(macOS)
    /// What a copy writes: the text, and the same as rich text.
    public func write(_ r: NSRange, to pboard: NSPasteboard) -> Bool {
        let text = copyText(r)
        // A selection of nothing but labels copies nothing, and the pasteboard keeps what it had.
        if text.isEmpty && r.length > 0 { return false }
        pboard.clearContents()
        pboard.setString(text, forType: .string)
        if let rtf = copyRTF(r) { pboard.setData(rtf, forType: .rtf) }
        return true
    }
    #endif

    private func clamp(_ r: NSRange) -> NSRange {
        let a = min(max(0, r.location), storage.length)
        return NSRange(location: a, length: min(max(0, r.length), storage.length - a))
    }

    /// The storage range of turns `a` through `b` (inclusive), for a selection by turn.
    public func range(ofTurns a: Int, through b: Int) -> NSRange {
        guard !turnStarts.isEmpty else { return NSRange(location: 0, length: 0) }
        let lo = turnStarts[max(0, min(a, turnStarts.count - 1))]
        let hi = b + 1 < turnStarts.count ? turnStarts[b + 1] : turnsEnd
        return NSRange(location: lo, length: max(0, hi - lo))
    }

    public var selectedRange: NSRange {
        get {
            #if os(macOS)
            return textView?.selectedRange() ?? NSRange(location: 0, length: 0)
            #else
            return textView?.selectedRange ?? NSRange(location: 0, length: 0)
            #endif
        }
        set {
            #if os(macOS)
            textView?.setSelectedRange(clamp(newValue))
            #else
            textView?.selectedRange = clamp(newValue)
            #endif
        }
    }

    // MARK: Find

    public func search(_ q: String) -> [NSRange] { mirror.search(q, in: storage.string as NSString) }

    /// Opens the platform's find bar or panel.
    public func showFind() {
        #if os(macOS)
        if let tv = textView { tv.window?.makeFirstResponder(tv) }
        finder.performAction(.showFindInterface)
        #else
        findInteraction?.presentFindNavigator(showingReplace: false)
        #endif
    }

    #if os(macOS)
    /// What the find bar's client does when it moves to a match, for a check: it selects the match (one in hidden text opens its fold first) and
    /// then scrolls to the range it was given.
    public func finderSelect(_ r: NSRange) {
        finderClient.selectedRanges = [NSValue(range: r)]
        finderClient.scrollRangeToVisible(r)
    }
    #endif

    /// Closes the platform's find bar or panel.
    public func hideFind() {
        #if os(macOS)
        finder.performAction(.hideFindInterface)
        #else
        findInteraction?.dismissFindNavigator()
        #endif
    }

    /// Whether the find bar (Mac) is showing, for a check.
    public var isFindBarShown: Bool {
        #if os(macOS)
        return scroll?.isFindBarVisible ?? false
        #else
        return findInteraction?.isFindNavigatorVisible ?? false
        #endif
    }

    func textRange(_ r: NSRange) -> NSTextRange? {
        guard let tcs = contentStorage, let a = tcs.location(tcs.documentRange.location, offsetBy: r.location), let b = tcs.location(a, offsetBy: r.length) else { return nil }
        return NSTextRange(location: a, end: b)
    }

    /// Shows one match (a mirror range): selected in the text, or its cell lit and scrolled to inside its table. A match in the words a closed
    /// fold hides opens the fold first (`reveal`); what comes back is the range now shown, in the mirror as it is after that (the range
    /// given is no longer one: the fold's text is in the storage now).
    @discardableResult
    public func show(_ r: NSRange) -> NSRange {
        guard let tv = textView else { return r }
        var r = r
        if case .fold = mirror.place(r.location) {
            guard let shown = reveal(r) else { return r }
            r = shown
        }
        switch mirror.place(r.location) {
        case .text:
            let s = mirror.storageRange(r)
            selectedRange = s
            #if os(iOS)
            scrollLineIntoView(s)
            #else
            tv.scrollRangeToVisible(s)
            #endif
        case .table(let i, _):
            let s = NSRange(location: mirror.offsets[i], length: 1)
            tv.scrollRangeToVisible(s)
            let a = mirror.attachments[i] as! TableAttachment
            let hit = mirror.cellHit(table: i, range: r)
            if !a.find.hits.contains(hit) { a.find.hits.append(hit) }
            a.find.current = hit
            a.find.scrollTick += 1
            highlightedTables.insert(ObjectIdentifier(a))
        case .fold:
            break
        }
        onChange?()
        return r
    }

    #if os(iOS)
    /// The top of the line a character range starts on, in the text view's coordinates. Lays out up to it.
    func lineY(of s: NSRange) -> CGFloat? {
        guard let tv = textView, let tlm = tv.textLayoutManager, s.location < storage.length,
              let tr = textRange(NSRange(location: s.location, length: max(1, min(s.length, storage.length - s.location)))) else { return nil }
        tlm.ensureLayout(for: tr)
        var y: CGFloat?
        tlm.enumerateTextSegments(in: tr, type: .standard, options: []) { _, frame, _, _ in y = frame.minY + self.originY; return false }
        return y
    }

    /// Brings the line a match starts on into the window, a third of the window down when it has to move, and leaves the window where it is when the line is in it already.
    /// Not `UITextView.scrollRangeToVisible`: that scrolls with an animation to the place it worked out when it was called, and for a match in words a closed fold hid, the
    /// turn had been built again a moment before, so it worked that out from a layout that was not there yet and the window slid to the top of the conversation about 300 ms
    /// later (the phone check's three find-in-a-fold steps, once its waits really waited). `jump` lays out and repeats until the place is where it was asked to be.
    func scrollLineIntoView(_ s: NSRange) {
        guard let tv = textView, let tlm = tv.textLayoutManager, let tcs = contentStorage,
              let loc = tcs.location(tcs.documentRange.location, offsetBy: min(s.location, storage.length)) else { return }
        tv.layoutIfNeeded()
        let inset = tv.adjustedContentInset
        func inWindow(_ y: CGFloat?) -> Bool {
            guard let y else { return false }
            return y >= scrollY + inset.top + 24 && y <= scrollY + viewportHeight - inset.bottom - 48
        }
        // The estimate of a line far from the window is no reason to stay: only a line TextKit has laid out in its viewport counts as seen.
        if let vr = tlm.textViewportLayoutController.viewportRange, vr.contains(loc), inWindow(lineY(of: s)) { return }
        jump(to: s.location, dy: -viewportHeight / 3)
        // `jump` puts the top of the paragraph a third down; the match can be lower in a long one, and what is near the window is laid out now.
        if let y = lineY(of: s), !inWindow(y) { setScrollY(y - viewportHeight / 3) }
    }
    #endif

    /// The current find hit of a table, for a check: the table's number and the cell.
    public func tableFindCurrent() -> (table: Int, row: Int, col: Int)? {
        for (i, a) in mirror.attachments.enumerated() { if let t = a as? TableAttachment, let h = t.find.current { return (i, h.row, h.col) } }
        return nil
    }

    func highlight(_ r: NSRange, current: Bool) {
        switch mirror.place(r.location) {
        case .text:
            if let tr = textRange(mirror.storageRange(r)) {
                textView?.textLayoutManager?.addRenderingAttribute(.backgroundColor, value: PColor.systemYellow.withAlphaComponent(current ? 0.9 : 0.4), for: tr)
            }
        case .table(let i, _):
            let a = mirror.attachments[i] as! TableAttachment
            let hit = mirror.cellHit(table: i, range: r)
            if !a.find.hits.contains(hit) { a.find.hits.append(hit) }
            if current { a.find.current = hit; a.find.scrollTick += 1 }
            highlightedTables.insert(ObjectIdentifier(a))
        case .fold:
            break   // hidden text has nothing on the screen to light: it is shown (`reveal`) when it becomes the current match
        }
    }

    func unhighlight(_ r: NSRange) {
        switch mirror.place(r.location) {
        case .text:
            if let tr = textRange(mirror.storageRange(r)) { textView?.textLayoutManager?.removeRenderingAttribute(.backgroundColor, for: tr) }
        case .table(let i, _):
            let a = mirror.attachments[i] as! TableAttachment
            let hit = mirror.cellHit(table: i, range: r)
            a.find.hits.removeAll { $0 == hit }
            if a.find.current == hit { a.find.current = nil }
        case .fold:
            break
        }
    }

    public func clearHighlights() {
        if let tlm = textView?.textLayoutManager { tlm.removeRenderingAttribute(.backgroundColor, for: tlm.documentRange) }
        for a in mirror.attachments { if let t = a as? TableAttachment, highlightedTables.contains(ObjectIdentifier(t)) { t.find.hits = []; t.find.current = nil } }
        highlightedTables = []
    }

    // MARK: Closed folds in find (slice F1)

    /// Where each of a turn's toggle lines is (the line's range, its newline included), by key: the first line of each key.
    func foldLines(turn index: Int) -> [String: NSRange] {
        guard index >= 0, index < turnStarts.count else { return [:] }
        let start = turnStarts[index]
        let end = index + 1 < turnStarts.count ? turnStarts[index + 1] : turnsEnd
        let ns = storage.string as NSString
        var out: [String: NSRange] = [:]
        storage.enumerateAttribute(.link, in: NSRange(location: start, length: end - start), options: []) { v, run, _ in
            guard let url = v as? URL, let action = ReaderAction(url), case .toggle(let key) = action, out[key] == nil else { return }
            out[key] = ns.paragraphRange(for: NSRange(location: run.location, length: 0))
        }
        return out
    }

    /// The hidden texts of one turn, placed in its text as it is now: each inside the closed part it belongs to, after the words that part
    /// shows. A fold inside a fold that is closed has no line yet: its text goes at the end of the outer fold's line.
    private func hiddenTexts(turn index: Int, segments: [FoldSegment]) -> [Mirror.Hidden] {
        guard !segments.isEmpty, index >= 0, index < uids.count else { return [] }
        let lines = foldLines(turn: index)
        let lo = turnStarts[index], hi = index + 1 < turnStarts.count ? turnStarts[index + 1] : turnsEnd
        var out: [Mirror.Hidden] = []
        for seg in segments {
            var at: Int
            if let line = lines[seg.anchorKey] {
                at = (seg.anchor == .partStart ? line.location : NSMaxRange(line) - seg.closedLength) + seg.before
            } else if let first = seg.keys.first, let outer = lines[first] {
                at = NSMaxRange(outer)
            } else { continue }
            at = min(max(at, lo), hi)
            out.append(Mirror.Hidden(offset: at, uid: uids[index], segment: seg))
        }
        // In order of place; segments at one place keep the order they were made in.
        return out.enumerated().sorted { ($0.element.offset, $0.offset) < ($1.element.offset, $1.offset) }.map(\.element)
    }

    /// Puts the hidden texts of every turn in place (what the find bar's start builds), in one step.
    func installFolds(_ perTurn: [[FoldSegment]]) {
        var all: [Mirror.Hidden] = []
        for (i, segs) in perTurn.enumerated() { all += hiddenTexts(turn: i, segments: segs) }
        mirror.setHidden(all)
        foldsChanged()
    }

    /// Gives some turns their hidden texts (their text was just replaced, or a live turn came in).
    func setFolds(_ turns: [(index: Int, segments: [FoldSegment])]) {
        mirror.removeHidden(uids: Set(turns.compactMap { $0.index >= 0 && $0.index < uids.count ? uids[$0.index] : nil }))
        for t in turns { mirror.addHidden(hiddenTexts(turn: t.index, segments: t.segments)) }
        foldsChanged()
    }

    /// The find bar went: nothing hidden is in the mirror any more.
    func clearFolds() {
        guard mirror.hiddenTextCount > 0 else { return }
        mirror.clearHidden()
        foldsChanged()
    }

    private func foldsChanged() {
        #if os(macOS)
        finder.noteClientStringWillChange()
        #else
        searcher?.textChanged()
        #endif
        onChange?()
    }

    /// How many hidden texts the mirror holds, for a check.
    public var hiddenTextCount: Int { mirror.hiddenTextCount }

    /// The turn whose closed fold hides the words a match is in, nil when the match is in the text or a table, for a check.
    public func hiddenTurn(ofHit r: NSRange) -> String? {
        if case .fold(let k, _) = mirror.place(r.location) { return mirror.hidden[k].uid }
        return nil
    }

    /// A match in hidden text is to be shown: the fold that hides it is opened (the model builds the turn again in place), the match is found
    /// in the text that is there now, and the mirror range of it is returned. nil when the turn or the place is gone.
    func reveal(_ r: NSRange) -> NSRange? {
        guard case .fold(let k, let off) = mirror.place(r.location) else { return nil }
        let h = mirror.hidden[k]
        let seg = h.segment
        guard let (piece, inside) = seg.piece(at: off) else { return nil }
        let n = min(r.length, piece.length - inside)
        let hit = h.text.substring(with: NSRange(location: off, length: n))
        onReveal?(h.uid, seg.keys)
        guard let index = uids.lastIndex(of: h.uid), let line = foldLines(turn: index)[seg.anchorKey] else { return nil }
        let partStart = seg.anchor == .partStart ? line.location : NSMaxRange(line) - seg.openLength
        if piece.table {
            // The match is in a table's words: the table is a table of the text now, and the match is the same offset into its words.
            let at = partStart + piece.open
            guard at >= 0, at < storage.length, mirror.tableIndex(atStorage: at) != nil else { return nil }
            return NSRange(location: mirror.mirrorOffset(at) + piece.skip + inside, length: n)
        }
        let ns = mirror.findText(storage.string as NSString)
        var s = partStart + piece.open + inside
        let opts: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let end = index + 1 < turnStarts.count ? turnStarts[index + 1] : turnsEnd
        if s < 0 || s + n > ns.length || ns.substring(with: NSRange(location: s, length: n)).compare(hit, options: opts) != .orderedSame {
            // The turn is not as the part was worked out (it changed meanwhile): the first match of the words from the part's start.
            let from = max(turnStarts[index], min(partStart, end))
            let found = ns.range(of: hit, options: opts, range: NSRange(location: from, length: end - from))
            guard found.location != NSNotFound else { return nil }
            s = found.location
        }
        return mirror.mirrorRange(NSRange(location: s, length: n))
    }

    // MARK: Geometry and scrolling

    #if os(macOS)
    private var originY: CGFloat { textView?.textContainerOrigin.y ?? 0 }
    public var scrollY: CGFloat { scroll?.contentView.bounds.origin.y ?? 0 }
    public var viewportHeight: CGFloat { scroll?.contentView.bounds.height ?? 0 }
    public var documentHeight: CGFloat { textView?.frame.height ?? 0 }
    /// Makes the text view as tall as what TextKit has laid out so far, so a scroll to a place just laid out is not cut short by an older
    /// estimate of the height.
    func syncHeight() {
        guard let tv = textView, let tlm = tv.textLayoutManager, let sv = scroll else { return }
        let h = max(sv.contentSize.height, tlm.usageBoundsForTextContainer.maxY + 2 * tv.textContainerInset.height)
        if abs(tv.frame.height - h) > 0.5 { tv.setFrameSize(NSSize(width: tv.frame.width, height: h)) }
    }

    func setScrollY(_ y: CGFloat) {
        guard let sv = scroll else { return }
        syncHeight()
        let maxY = max(0, documentHeight - viewportHeight)
        sv.contentView.scroll(to: CGPoint(x: 0, y: min(max(0, y), maxY)))
        sv.reflectScrolledClipView(sv.contentView)
        followsEnd = isAtBottom
    }
    #else
    private var originY: CGFloat { textView?.textContainerInset.top ?? 0 }
    public var scrollY: CGFloat { textView?.contentOffset.y ?? 0 }
    public var viewportHeight: CGFloat { textView?.bounds.height ?? 0 }
    public var documentHeight: CGFloat { textView?.contentSize.height ?? 0 }
    func setScrollY(_ y: CGFloat) {
        guard let tv = textView else { return }
        // UIKit updates the content size from TextKit's estimate in its own layout: run it first, so a scroll to a place just laid out
        // is not cut short by the older, smaller estimate; and once more if it still was.
        for _ in 0..<3 {
            tv.layoutIfNeeded()
            let maxY = max(0, documentHeight - viewportHeight + tv.adjustedContentInset.bottom)
            tv.setContentOffset(CGPoint(x: 0, y: min(max(-tv.adjustedContentInset.top, y), maxY)), animated: false)
            if y <= maxY { break }
        }
        followsEnd = isAtBottom
    }
    #endif

    /// Puts a character `dy` points below the window's top (negative: that far above the character). On the iPhone, a jump far through
    /// TextKit 2's estimated heights can land the viewport elsewhere (second scout, trap 6: one stepped scroll skipped 27 % of the
    /// conversation), so when the character is not in the viewport afterwards the viewport is moved to it by TextKit itself.
    func jump(to offset: Int, dy: CGFloat) {
        jumpOnce(to: offset, dy: dy)
        // TextKit's heights above the target are estimates until laid out, so a jump can land a few screens off even after the viewport was
        // moved (and text replaced above the window, a mark changed, moves what the estimates stood for); the target is checked and the jump
        // repeated (the estimates are better each time) until it sits where it was asked to. Slice C3 made this the Mac's too.
        for _ in 0..<4 {
            if abs((y(ofOffset: offset) - scrollY) + dy) < 2 || isAtBottom { break }
            textView?.textLayoutManager?.textViewportLayoutController.layoutViewport()
            jumpOnce(to: offset, dy: dy)
        }
    }

    private func jumpOnce(to offset: Int, dy: CGFloat) {
        setScrollY(y(ofOffset: offset) + dy)
        #if os(iOS)
        guard let tv = textView, let tlm = tv.textLayoutManager, let tcs = contentStorage,
              let loc = tcs.location(tcs.documentRange.location, offsetBy: min(offset, storage.length)) else { return }
        for _ in 0..<4 {
            tv.layoutIfNeeded()
            if let vr = tlm.textViewportLayoutController.viewportRange, vr.contains(loc) || vr.endLocation.compare(loc) == .orderedSame { break }
            let top = tlm.textViewportLayoutController.relocateViewport(to: loc)
            // The top that `relocateViewport` answers is the first line's, below the paragraph's spacing before it (the bubble's margin and padding: 31 pt, so a pin that
            // restored the turn above the window landed 31 pt low). Near the window the fragment's own top is what every other height here is read from (`y(ofOffset:)`);
            // far from it, where that is an estimate, the viewport controller's answer stands.
            let line = top + originY, fragment = y(ofOffset: offset)
            let target = abs(fragment - line) < 80 ? fragment : line
            tv.setContentOffset(CGPoint(x: 0, y: max(-tv.adjustedContentInset.top, target + dy)), animated: false)
        }
        tv.layoutIfNeeded()
        followsEnd = isAtBottom
        #endif
    }

    /// Whether the window shows the end of the text (within a few lines).
    public var isAtBottom: Bool { scrollY + viewportHeight >= documentHeight - 48 }

    /// The top of the layout fragment holding a character, in the text view's coordinates, as TextKit has placed it: what a jump scrolls to. Lays out up to it.
    func y(ofOffset offset: Int) -> CGFloat {
        guard let tv = textView, let tlm = tv.textLayoutManager, let tcs = contentStorage,
              let loc = tcs.location(tcs.documentRange.location, offsetBy: min(offset, storage.length)) else { return 0 }
        tlm.ensureLayout(for: NSTextRange(location: loc))
        guard let f = tlm.textLayoutFragment(for: loc) else { return 0 }
        return f.layoutFragmentFrame.minY + originY
    }

    // TextKit 2 places only what its viewport holds. A fragment outside it keeps the place an earlier, estimated layout gave it: two can claim one height, and a line above the window
    // can say it is below it. Read from such places after a follow on the iPhone, the window's top line was a turn two above it, and a fold opened on the newest reply threw the window
    // up there. A fragment's height is right wherever it was laid out, so what is said about the window starts from the viewport's own fragments. A jump far off still goes by
    // TextKit's own place (`y(ofOffset:)`): that is where it lays out when the window arrives.

    /// How far above the viewport a place is measured, in characters (about a hundred turns). Farther off, the fragment's own place is an estimate like any other.
    private static let measuredReach = 100_000

    /// Where a character's fragment is as the window shows it, when it is above the viewport: the viewport's first fragment less the heights between. Nil for one that is not above the
    /// viewport (its own place is the drawn one), is beyond `measuredReach`, or has text between that is not laid out. Laying text out above the window moves what is in it, so a
    /// reading never does: only a put-back passes `layingOut`, and it scrolls afterwards.
    private func measuredY(ofOffset offset: Int, layingOut: Bool = false) -> CGFloat? {
        guard let tv = textView, let tlm = tv.textLayoutManager, let tcs = contentStorage,
              let start = tlm.textViewportLayoutController.viewportRange?.location, let first = tlm.textLayoutFragment(for: start),
              let loc = tcs.location(tcs.documentRange.location, offsetBy: min(offset, storage.length)) else { return nil }
        let from = first.rangeInElement.location
        guard loc.compare(from) == .orderedAscending, tcs.offset(from: loc, to: from) <= Self.measuredReach else { return nil }
        var height: CGFloat = 0
        var reached = false
        tlm.enumerateTextLayoutFragments(from: from, options: layingOut ? [.reverse, .ensuresLayout] : [.reverse]) { f in
            guard f.rangeInElement.location.compare(from) == .orderedAscending else { return true }
            guard f.state == .layoutAvailable else { return false }
            height += f.layoutFragmentFrame.height
            reached = f.rangeInElement.location.compare(loc) != .orderedDescending
            return !reached
        }
        // The viewport's first fragment is read again: laying out above it moves it.
        guard reached, let now = tlm.textLayoutFragment(for: from) else { return nil }
        return now.layoutFragmentFrame.minY - height + originY
    }

    /// The top of a character's fragment when the viewport holds it: its place is right there, and reading it lays nothing out.
    private func viewportY(ofOffset offset: Int) -> CGFloat? {
        guard let tlm = textView?.textLayoutManager, let tcs = contentStorage, let viewport = tlm.textViewportLayoutController.viewportRange,
              let loc = tcs.location(tcs.documentRange.location, offsetBy: min(offset, storage.length)),
              viewport.contains(loc), let f = tlm.textLayoutFragment(for: loc), f.state == .layoutAvailable else { return nil }
        return f.layoutFragmentFrame.minY + originY
    }

    /// The top of a character's fragment as the window shows it. Text is laid out for this only when neither the viewport nor the measure from it can say.
    private func drawnY(ofOffset offset: Int) -> CGFloat { measuredY(ofOffset: offset) ?? viewportY(ofOffset: offset) ?? y(ofOffset: offset) }

    /// The first character of the layout fragment at a height of the text view: the one of the viewport's fragments drawn there, and TextKit's answer for the point when none is.
    func offset(atY y: CGFloat) -> Int? {
        guard let tv = textView, let tlm = tv.textLayoutManager, let tcs = contentStorage else { return nil }
        let height = max(0, y - originY)
        var drawn: NSTextLayoutFragment?
        if let viewport = tlm.textViewportLayoutController.viewportRange {
            tlm.enumerateTextLayoutFragments(from: viewport.location, options: []) { f in
                let frame = f.layoutFragmentFrame
                if frame.minY <= height, height < frame.maxY { drawn = f }
                return drawn == nil && f.rangeInElement.endLocation.compare(viewport.endLocation) == .orderedAscending
            }
        }
        guard let f = drawn ?? tlm.textLayoutFragment(for: CGPoint(x: 1, y: height)) else { return nil }
        return tcs.offset(from: tcs.documentRange.location, to: f.rangeInElement.location)
    }

    /// How long a slot's text is. A slot with none is a turn of a closed run (slice Q6): its words are in the run's row.
    private func slotLength(_ i: Int) -> Int { (i + 1 < turnStarts.count ? turnStarts[i + 1] : turnsEnd) - turnStarts[i] }

    /// The slot that holds the place a turn is at: the turn's own, or, for a turn that has no text, the nearest one before it that has (the run's row). Never a place at the very end of
    /// the text that nothing is laid out at.
    private func ownerSlot(_ i: Int) -> Int {
        var j = i
        while j > 0, slotLength(j) == 0 { j -= 1 }
        return j
    }

    func turnIndex(atOffset o: Int) -> Int {
        var lo = 0, hi = turnStarts.count
        while lo < hi { let mid = (lo + hi) / 2; if turnStarts[mid] <= o { lo = mid + 1 } else { hi = mid } }
        return max(0, lo - 1)
    }

    /// A turn's words as the storage holds them now.
    private func words(ofTurn i: Int) -> String { storage.mutableString.substring(with: NSRange(location: turnStarts[i], length: slotLength(i))) }

    /// The turn at the top of the window and how far into it the window starts. `byLine` also keeps the line at the window's top, for a put-back
    /// after turns above it were rebuilt (`marksChanged`).
    public func anchor(byLine: Bool = false) -> ReaderAnchor? {
        guard !uids.isEmpty, let o = offset(atY: scrollY + 1) else { return nil }
        let i = turnIndex(atOffset: o), start = turnStarts[i]
        let line = byLine ? anchorLine(at: o, turn: i) : nil
        if let top = measuredY(ofOffset: start) { return ReaderAnchor(uid: uids[i], dy: scrollY - top, measured: true, line: line) }
        if let top = viewportY(ofOffset: start) { return ReaderAnchor(uid: uids[i], dy: scrollY - top, line: line) }
        // The turn starts in text that was never laid out, so TextKit only guesses where (118,000 points off on the iPhone after a follow). The top paragraph is drawn: the window is put back by it.
        if let top = viewportY(ofOffset: o) { return ReaderAnchor(uid: uids[i], dy: scrollY - top, into: paragraphs(from: start, to: o), line: line) }
        return ReaderAnchor(uid: uids[i], dy: scrollY - y(ofOffset: start), line: line)
    }

    /// The line at the window's top, when the viewport holds it. The Mac only: the iPhone's scrolling has its own fixes and no check here runs on
    /// it. nil for a line after the last turn (a faded copy of a message just sent): it is no turn's.
    private func anchorLine(at o: Int, turn i: Int) -> ReaderAnchorLine? {
        #if os(macOS)
        guard o - turnStarts[i] < slotLength(i), let top = viewportY(ofOffset: o) else { return nil }
        return ReaderAnchorLine(offset: o - turnStarts[i], dy: scrollY - top, words: words(ofTurn: i))
        #else
        return nil
        #endif
    }

    /// Where an anchor's line is in the text now; nil when the anchor has none, or its turn changed around it.
    private func place(ofLine a: ReaderAnchor, turn i: Int) -> (offset: Int, dy: CGFloat)? {
        guard let line = a.line, slotLength(i) > 0, let o = line.offset(in: words(ofTurn: i)) else { return nil }
        return (turnStarts[i] + min(max(0, o), slotLength(i) - 1), line.dy)
    }

    private func paragraphEnd(_ offset: Int) -> Int { NSMaxRange(storage.mutableString.paragraphRange(for: NSRange(location: offset, length: 0))) }

    /// How many paragraphs down from `start` the paragraph that begins at `offset` is.
    private func paragraphs(from start: Int, to offset: Int) -> Int {
        var at = start, n = 0
        while at < offset { at = paragraphEnd(at); n += 1 }
        return n
    }

    /// The character an anchor's `dy` is measured from: the turn's start, or the start of the paragraph `into` down it (its last one when the turn got shorter). Counted in paragraphs, so a
    /// word that changed above it (a chip's, a pin's) does not move it.
    private func place(of a: ReaderAnchor, turn i: Int) -> Int {
        let slot = ownerSlot(i)
        var at = turnStarts[slot]
        let end = at + slotLength(slot)
        for _ in 0..<a.into {
            let next = paragraphEnd(at)
            guard next < end else { break }
            at = next
        }
        return at
    }

    /// How far the window is from where an anchor put it, nil when the turn is not in the text.
    func drift(from a: ReaderAnchor) -> CGFloat? {
        guard let i = uids.lastIndex(of: a.uid) else { return nil }
        if let l = place(ofLine: a, turn: i) { return drawnY(ofOffset: l.offset) - scrollY + l.dy }
        return drawnY(ofOffset: place(of: a, turn: i)) - scrollY + a.dy
    }

    /// Puts the anchor's line back: the line is scrolled to, then the window is corrected by where the viewport really holds it.
    private func restore(lineAt offset: Int, dy: CGFloat) {
        settle()
        for _ in 0..<4 {
            guard let top = viewportY(ofOffset: offset) ?? measuredY(ofOffset: offset, layingOut: true) else { jump(to: offset, dy: dy); settle(); continue }
            let was = scrollY
            setScrollY(top + dy)
            if abs(scrollY - was) < 1 { break }
            settle()
        }
    }

    /// Puts a turn back at the top of the window where an anchor says. false when the turn is not in the text.
    @discardableResult
    public func restore(_ a: ReaderAnchor) -> Bool {
        guard let i = uids.lastIndex(of: a.uid) else { return false }
        if let l = place(ofLine: a, turn: i) { restore(lineAt: l.offset, dy: l.dy); return true }
        let start = place(of: a, turn: i)
        settle()
        guard a.measured, measuredY(ofOffset: start, layingOut: true) != nil else { jump(to: start, dy: a.dy); return true }
        // The turn starts above the viewport, where TextKit's own place for it cannot be trusted, and a jump there on the iPhone re-estimates every height and drifts. The window is
        // scrolled by the measure the anchor was read with instead: nothing moves when nothing above the top line changed. What is drawn can move at the next layout, so it is laid
        // out and measured again until a scroll no longer moves the window: it is at the place asked for, or as far as the text goes. A scroll is asked for even when the window is
        // already there: that is where `followsEnd` is read again (text that grew below the top line leaves the window short of the end).
        for _ in 0..<4 {
            let was = scrollY
            setScrollY((measuredY(ofOffset: start, layingOut: true) ?? drawnY(ofOffset: start)) + a.dy)
            if abs(scrollY - was) < 1 { break }
            settle()
        }
        return true
    }

    /// Brings a turn to the top of the window. false when there is no such turn.
    @discardableResult
    public func scrollToTurn(uid: String) -> Bool {
        guard let i = uids.lastIndex(of: uid) else { return false }
        jump(to: turnStarts[ownerSlot(i)], dy: -8)
        return true
    }

    /// Brings a turn's reply to the top of the window: the line that holds its Queue button. false when the turn is not in the text.
    @discardableResult
    func scrollToReply(uid: String) -> Bool {
        guard let line = offset(ofLink: ReaderAction.turn("queue", MarkPart.reply.rawValue).link, inTurn: uid) else { return scrollToTurn(uid: uid) }
        jump(to: line, dy: -8)
        return true
    }

    /// Follows the end of the text. Only the end is laid out: on the iPhone, scrolling a range into view laid out the whole view
    /// (240 to 480 ms a new turn at 3,009 turns in the simulator, second scout).
    public func scrollToBottom() {
        guard let tv = textView, let tlm = tv.textLayoutManager else { return }
        let last = turnStarts.isEmpty ? 0 : turnStarts[ownerSlot(turnStarts.count - 1)]
        if let r = textRange(NSRange(location: last, length: storage.length - last)) { tlm.ensureLayout(for: r) }
        // Twice: laying out the end can change the estimated height the first scroll went by.
        for _ in 0..<2 {
            #if os(iOS)
            tv.layoutIfNeeded()
            #endif
            setScrollY(documentHeight)
        }
        #if os(iOS)
        // That height is TextKit's estimate. Where it is more than what the text was placed over, the window lands below the last line and shows blank. TextKit then moves
        // its viewport to the last line itself, as a jump does, and the window is put on that line's end. Nothing more happens where the line is already in the window.
        if storage.length > 0, viewportHeight > 0 {
            for _ in 0..<3 {
                settle()
                if let end = endInWindow, end > 0, end <= viewportHeight + 1 { break }
                jumpOnce(to: storage.length - 1, dy: -viewportHeight / 2)
                settle()
                if let end = endInWindow { setScrollY(scrollY + end + tv.textContainerInset.bottom + tv.adjustedContentInset.bottom - viewportHeight) }
            }
        }
        #endif
        followsEnd = true
    }

    /// Where the text's last line ends, from the top of the window, when the viewport holds it; nil when it does not, so it is not drawn. For the follow and a check.
    public var endInWindow: CGFloat? {
        guard storage.length > 0, let tlm = textView?.textLayoutManager, let tcs = contentStorage, let viewport = tlm.textViewportLayoutController.viewportRange,
              let loc = tcs.location(tcs.documentRange.location, offsetBy: storage.length - 1), viewport.contains(loc),
              let f = tlm.textLayoutFragment(for: loc), f.state == .layoutAvailable else { return nil }
        return f.layoutFragmentFrame.maxY + originY - scrollY
    }

    /// Where a turn's first line is, from the top of the window (negative: above it). For a check of jumps.
    public func turnTop(uid: String) -> CGFloat? {
        guard let i = uids.lastIndex(of: uid) else { return nil }
        return drawnY(ofOffset: turnStarts[ownerSlot(i)]) - scrollY
    }

    /// Runs the view's update now: layout, TextKit's viewport layout (where the Mac's text view puts attachment views in place) and
    /// display. A window on screen does this on its own each frame; a check in a window nobody sees (display asleep) calls it.
    public func settle() {
        guard let tv = textView, let tlm = tv.textLayoutManager else { return }
        #if os(macOS)
        tv.needsLayout = true
        tv.superview?.layoutSubtreeIfNeeded()
        tlm.textViewportLayoutController.layoutViewport()
        syncHeight()
        placeTables()
        tv.displayIfNeeded()
        #else
        tv.layoutIfNeeded()
        tlm.textViewportLayoutController.layoutViewport()
        placeTables()
        #endif
    }

    /// The turn range the window shows, for a check.
    public func visibleTurns() -> ClosedRange<Int>? {
        guard !uids.isEmpty, let a = offset(atY: scrollY + 1) else { return nil }
        // The last line of the window, above the bottom inset (a point in the inset is in no layout fragment).
        let b = offset(atY: min(scrollY + viewportHeight, documentHeight) - 24) ?? a
        return turnIndex(atOffset: a)...turnIndex(atOffset: max(a, b))
    }

    public var tableCount: Int { mirror.count }

    /// Whether table `i`'s attachment is in TextKit's viewport now, for a check.
    public func tableInViewport(_ i: Int) -> Bool {
        guard i < mirror.count, let tlm = textView?.textLayoutManager, let tcs = contentStorage, let vr = tlm.textViewportLayoutController.viewportRange else { return false }
        let a = tcs.offset(from: tcs.documentRange.location, to: vr.location), b = tcs.offset(from: tcs.documentRange.location, to: vr.endLocation)
        return mirror.offsets[i] >= a && mirror.offsets[i] < b
    }

    /// Whether table `i` has a host drawing it now, for a check.
    public func tableIsDrawn(_ i: Int) -> Bool { i < mirror.count && (mirror.attachments[i] as? TableAttachment)?.host != nil }

    /// The storage offset of table `i`'s attachment, for a check.
    public func tableOffset(_ i: Int) -> Int { mirror.offsets[i] }

    /// Scrolls so that table `i` is in the window.
    public func scrollToTable(_ i: Int) {
        guard i < mirror.count else { return }
        jump(to: mirror.offsets[i], dy: -40)
    }

    // MARK: Tables

    /// Places a pooled host over every table attachment in the viewport and gives back the hosts of tables that left it. Called after
    /// each layout of the text view and each scroll. The reader places tables itself on both platforms: `UITextView` never shows an
    /// attachment's view, and the Mac's text view asked for most tables' views without ever loading them when the text had been laid
    /// out by a jump (a pin, a find; 219 of 1,196 tables drawn in this task's first sweep).
    func placeTables() {
        placeCards()
        guard let tv = textView, let tlm = tv.textLayoutManager, let tcs = contentStorage,
              let vr = tlm.textViewportLayoutController.viewportRange else { return }
        let a = tcs.offset(from: tcs.documentRange.location, to: vr.location)
        let b = tcs.offset(from: tcs.documentRange.location, to: vr.endLocation)
        #if os(macOS)
        let origin = tv.textContainerOrigin
        #else
        let origin = CGPoint(x: tv.textContainerInset.left, y: tv.textContainerInset.top)
        #endif
        let width = tlm.textContainer?.size.width ?? tv.bounds.width, padding = tlm.textContainer?.lineFragmentPadding ?? 0
        var seen = Set<ObjectIdentifier>()
        var i = mirror.firstTable(atOrAfter: a)
        while i < mirror.count && mirror.offsets[i] < b {
            let off = mirror.offsets[i]
            guard let att = mirror.attachments[i] as? TableAttachment, let tr = textRange(NSRange(location: off, length: 1)) else { i += 1; continue }
            var rect = CGRect.null
            tlm.enumerateTextSegments(in: tr, type: .standard, options: []) { _, f, _, _ in rect = f; return false }
            if !rect.isNull {
                // A table inside a bubble or a card stops where its paragraph's words do. The same room as `attachmentBounds`, so the room and the
                // host are one height.
                let paragraph = storage.attribute(.paragraphStyle, at: off, effectiveRange: nil) as? NSParagraphStyle
                let size = att.size(lineWidth: ContentLook.room(width, padding: padding, paragraph: paragraph))
                let frame = CGRect(x: rect.minX + origin.x, y: rect.maxY - size.height + origin.y, width: size.width, height: size.height)
                let id = ObjectIdentifier(att)
                seen.insert(id)
                let host: TableHosting
                if let p = placed[id] { host = p.host } else {
                    host = TablePool.take(for: att)
                    tv.addSubview(host.view)
                    placed[id] = (att, host)
                    att.host = host
                }
                if host.view.frame != frame { host.view.frame = frame }
            }
            i += 1
        }
        for (id, p) in placed where !seen.contains(id) {
            p.attachment.host = nil
            TablePool.give(p.host)
            placed[id] = nil
        }
        onChange?()
    }

    /// The tables placed over the text now, for a check.
    public var placedTables: Int { placed.count }
}

#if os(macOS)
struct ReaderHost: NSViewRepresentable {
    let controller: ReaderController
    func makeNSView(context: Context) -> NSView { controller.container }
    func updateNSView(_ view: NSView, context: Context) {}
}
#else
struct ReaderHost: UIViewRepresentable {
    let controller: ReaderController
    func makeUIView(context: Context) -> UIView { controller.container }
    func updateUIView(_ view: UIView, context: Context) {}
}
#endif
