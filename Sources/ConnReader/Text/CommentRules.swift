// "Comment on this" (slice Q9 task 2, ledger rows 53 and 32): the page's button under a passage selected in a reply (`placeFloat`, `.float-comment`) and
// Cmd+Enter with a selection (`commentkey.js`). Here: the words, where the button goes and which key it is. Foundation only: macOS and iOS.
import Foundation

enum CommentRules {
    static let label = "Comment on this"
    /// The keys as a Mac's keyboard shows them.
    static let keys = "\u{2318}\u{21B5}"
    static let tip = "\(label) (\(keys))"
    /// The space under the selection, and the least from either side (`placeFloat`).
    static let below: CGFloat = 6
    static let edge: CGFloat = 8

    /// The button's corner: under the selection, starting where it starts, never past either side of a view `width` wide.
    static func origin(under selection: CGRect, button: CGSize, width: CGFloat) -> CGPoint {
        CGPoint(x: max(edge, min(selection.minX, width - button.width - edge)), y: selection.maxY + below)
    }

    /// Cmd+Enter or Ctrl+Enter, with no Shift or Option and not a repeat. 36 is Return, 76 the keypad's Enter.
    static func isCommentKey(code: UInt16, command: Bool, control: Bool, shift: Bool, option: Bool, isRepeat: Bool) -> Bool {
        (code == 36 || code == 76) && (command || control) && !shift && !option && !isRepeat
    }
}
