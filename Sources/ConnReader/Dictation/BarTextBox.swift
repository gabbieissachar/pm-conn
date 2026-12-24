// The message bar's text as the dictation model sees it: a string, a selection and whether the keyboard is in it. The bar's text view implements this (D1's bar, slice D3 task 3);
// a test implements it with two variables. Offsets are UTF-16 units, as the wire's `settle` message counts them and as the page's text box does, so a range that crosses
// the model and the engine's owner means the same characters on both sides.
import Foundation

@MainActor public protocol BarTextBox: AnyObject {
    /// The whole text. Writing it is a program's change, not a person's edit: the bar's text view must not report it as input (`BarDictationModel.boxChanged(byUser:)`).
    var text: String { get set }
    /// The selection, or the caret as an empty range, in UTF-16 offsets.
    var selection: Range<Int> { get set }
    /// The keyboard is in the box. The words go to the selection then, else to the end of the text.
    var hasKeyboardFocus: Bool { get }
    /// False while the box cannot take words (a send is running, or another bar on the conversation is dictating): a press then refuses to begin.
    var isEditable: Bool { get }
    /// An input method has marked text in the box: a press does not begin over it and Escape is its own.
    var isComposing: Bool { get }
    /// Puts the keyboard in the box (after Use it and Undo, as the page does, and on the Mac when a press begins).
    func focus()
}

extension BarTextBox { public var isComposing: Bool { false } }
