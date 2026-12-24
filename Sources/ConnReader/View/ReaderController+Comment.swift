// The controller's side of "Comment on this" (slice Q9 task 2): which selection can be commented, the button under it on the Mac (`CommentButton`), and the way
// in that the button, Cmd+Enter and the iPhone's edit menu share. As on the page, the button is offered when a mouse or a key ends a selection, never for one
// made by code (a find, a jump).
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// What the controller keeps for "Comment on this".
@MainActor final class CommentOffer {
    /// The turn's index and the selected passage: the model points the bar at that reply. False when the bar refused it.
    var act: ((Int, String) -> Bool)?
    /// Whether there is a message bar to point, and a reply at this turn to point it at.
    var available: (Int) -> Bool = { _ in false }
    /// The pointer came onto the button, or left it.
    var hover: ((Bool) -> Void)?
    /// The selection the button is shown for.
    var range: NSRange?
    var hovering = false
    /// The comment key was taken and may still be held: kept here, since a new text view can replace the one that took it.
    var keyHeld = false
    #if os(macOS)
    var button: NSView?
    #endif
}

extension ReaderController {
    /// The turn whose reply the selection lies in, when it can be commented: both ends in that one reply's card, with words between them (the page's `selectedPassage`).
    func commentTurn(_ r: NSRange) -> Int? {
        guard r.location >= 0, r.length > 0, NSMaxRange(r) <= storage.length, !uids.isEmpty else { return nil }
        let last = NSMaxRange(r) - 1
        let i = turnIndex(atOffset: r.location)
        guard comment.available(i), turnIndex(atOffset: last) == i, isInReplyCard(r.location), isInReplyCard(last), !passage(r).isEmpty else { return nil }
        return i
    }

    private func passage(_ r: NSRange) -> String { copyText(r).trimmingCharacters(in: .whitespacesAndNewlines) }

    private func isInReplyCard(_ offset: Int) -> Bool {
        guard let code = storage.attribute(Styles.cardKey, at: offset, effectiveRange: nil) as? Int else { return false }
        let kind = CardCode.kind(UInt8(truncatingIfNeeded: code))
        return kind == .reply || kind == .replyNeeds
    }

    /// The button, Cmd+Enter and the iPhone's menu. False when the selection cannot be commented; true when it can, so the key is this one's even if the bar
    /// refused the comment. The button stays after a refusal.
    @discardableResult public func commentOnSelection() -> Bool {
        let r = selectedRange
        guard let i = commentTurn(r) else { return false }
        if comment.act?(i, passage(r)) == true { hideComment() }
        return true
    }

    /// A mouse or a key ended a selection: the button comes under it, or goes.
    func offerComment() {
        #if os(macOS)
        let r = selectedRange
        guard commentTurn(r) != nil else { hideComment(); return }
        comment.range = r
        placeComment()
        #endif
    }

    /// The selection is no longer the button's: the button goes until a mouse or a key offers it again.
    func selectionMoved() { if let r = comment.range, r != selectedRange { hideComment() } }

    func hideComment() {
        comment.range = nil
        #if os(macOS)
        comment.button?.removeFromSuperview()
        comment.button = nil
        #endif
        commentHover(false)
    }

    func commentHover(_ on: Bool) {
        guard comment.hovering != on else { return }
        comment.hovering = on
        comment.hover?(on)
    }

    #if os(macOS)
    /// Puts the button under its selection, and again after a layout, since the text may have moved.
    func placeComment() {
        guard let r = comment.range else { return }
        guard let tv = textView, selectedRange == r, commentTurn(r) != nil, let rect = selectionRect(r) else { hideComment(); return }
        let button: NSView
        if let b = comment.button, b.superview === tv {
            button = b
        } else {
            comment.button?.removeFromSuperview()
            button = NSHostingView(rootView: CommentButton(act: { [weak self] in _ = self?.commentOnSelection() }, hover: { [weak self] in self?.commentHover($0) }))
            tv.addSubview(button)
            comment.button = button
        }
        let size = button.fittingSize
        let frame = NSRect(origin: CommentRules.origin(under: rect, button: size, width: tv.bounds.width), size: size)
        if button.frame != frame { button.frame = frame }
    }

    /// The box around the selected words, in the text view's coordinates.
    private func selectionRect(_ r: NSRange) -> CGRect? {
        guard let tv = textView, let layout = tv.textLayoutManager, let range = textRange(r) else { return nil }
        var box = CGRect.null
        layout.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in box = box.union(frame); return true }
        guard !box.isNull else { return nil }
        return box.offsetBy(dx: tv.textContainerOrigin.x, dy: tv.textContainerOrigin.y)
    }

    /// The button's frame in the text view while it is offered, and the box it is under (for a check).
    public var commentButtonFrame: CGRect? { comment.button?.superview == nil ? nil : comment.button?.frame }
    public var commentSelectionFrame: CGRect? { comment.range.flatMap { selectionRect($0) } }
    #endif
}
