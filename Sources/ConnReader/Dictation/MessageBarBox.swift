// The message bar's box as the dictation model sees it (`BarTextBox`): the bar's text, the text view's selection, whether the keyboard is in it and whether it takes words.
// A write goes to the bar's text and to the text view at once, so the caret that follows it counts the same characters (the view would otherwise take the new text on its next
// update, after the caret was set). The write is the program's: the text view does not report it as the person's input. Compiles for macOS and iOS.
import Foundation

@MainActor final class MessageBarBox: BarTextBox {
    private weak var bar: MessageBarModel?

    init(_ bar: MessageBarModel) { self.bar = bar }

    var text: String {
        get { bar?.text ?? "" }
        set {
            guard let bar else { return }
            bar.text = newValue
            if let view = bar.textView, view.string != newValue { view.replaceText(newValue) }
        }
    }

    var selection: Range<Int> {
        get {
            guard let r = bar?.textView?.selection else { let n = (bar?.text ?? "").utf16.count; return n..<n }
            return r.location..<(r.location + r.length)
        }
        set {
            guard let view = bar?.textView else { return }
            let n = (view.string as NSString).length
            let lo = min(max(0, newValue.lowerBound), n), hi = min(max(lo, newValue.upperBound), n)
            view.selection = NSRange(location: lo, length: hi - lo)
            // The caret follows the words: keep the newest ones in sight once the box is full, as the page's script does.
            view.scrollRangeToVisible(view.selection)
        }
    }

    var hasKeyboardFocus: Bool { bar?.textView?.hasFocus ?? false }
    var isEditable: Bool { bar.map { $0.boxEnabled && !$0.dictatingElsewhere } ?? false }
    var isComposing: Bool { bar?.textView?.isComposing ?? false }
    func focus() { bar?.focusBox() }
}
