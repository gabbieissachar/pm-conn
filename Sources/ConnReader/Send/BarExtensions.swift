// The places the message bar can be extended from (slices D2: batch, photos and the @ list; D3: the microphone). A slice adds one line to
// `BarExtensions.all` and its own file; it never edits `MessageBarModel` or `MessageBar`. Order by slice id. Every method has a default that does
// nothing, so an extension implements only the points it needs. Each bar builds its own instances (`all` is a computed list), so an extension that
// keeps state keeps it per bar; it learns its bar in `attach(to:)`.
import SwiftUI

/// Where an extension may draw, besides the one control beside the box (`accessory`).
public enum BarSlot: Sendable {
    /// Above the pointer chip: the batch list.
    case aboveChip
    /// Between the chip and the box: the photo thumbnails.
    case aboveBox
    /// Left of the box: the photo button.
    case leading
    /// Floating above the bar, over the conversation: the @ list.
    case floating
    /// In the line of actions, left of Copy: the dictation language chip.
    case actions
    /// In the row, right after the box and before Add: the dictation mic, where the page puts it.
    case afterBox
}

/// An extension stops a send before the message leaves (a photo the reader refused): the words are the bar's, the text goes back in the box.
public struct BarSendStop: Error, Equatable, Sendable {
    public var words: String
    public init(_ words: String) { self.words = words }
}

@MainActor public protocol BarExtension {
    /// Called once when the extension joins a bar. An extension that keeps state holds the bar weakly.
    func attach(to bar: MessageBarModel)
    /// A control beside the box, right of it (a button, the microphone), or nil.
    func accessory(for bar: MessageBarModel) -> AnyView?
    /// A view in another place of the bar, or nil.
    func view(in slot: BarSlot, for bar: MessageBarModel) -> AnyView?
    /// What goes out, after the pointer and before the Undo window: a slice may join a batch or say how many photos go. Called often (for the
    /// count and for Send's state), so it must be cheap and change nothing. Return the message unchanged for no part.
    func transform(_ message: OutgoingMessage, in bar: MessageBarModel) -> OutgoingMessage
    /// The extension holds something to send, so Send is on even with no words in the box (photos, a batch).
    func carriesContent(in bar: MessageBarModel) -> Bool
    /// Why Send is off for now, in the page's words, or nil.
    func blockReason(in bar: MessageBarModel) -> String?
    /// The words or the caret in the box changed (or the box was filled or emptied).
    func boxChanged(in bar: MessageBarModel)
    /// The bar moved to another conversation (or none), or its entry changed; the draft has already moved from earlier ids.
    func conversationChanged(to entry: LiveIndex.Entry?, in bar: MessageBarModel)
    /// A pointer is about to be put on the box while words are typed (a Reply on another reply): the extension may take the words first.
    func willPoint(in bar: MessageBarModel)
    /// Send was pressed and the message is held for its Undo window: the extension notes what the message was made from, so a change another bar
    /// makes to the same store during the window is not taken with it.
    func messageHeld(_ message: OutgoingMessage, conversation: String, in bar: MessageBarModel)
    /// The Undo window ended and the message leaves: what it carries comes out of the bar. Everything else (the box, the pointer) was cleared.
    func sendStarted(conversation: String, in bar: MessageBarModel)
    /// After `sendStarted` and before the sender is called, off the main thread's work: upload what the message names. Throw `BarSendStop` to stop
    /// the send; the text goes back in the box.
    func prepare(_ message: OutgoingMessage, conversation: String, in bar: MessageBarModel) async throws -> OutgoingMessage
    /// The send did not go and the box holds words or a pointer by now: true when the extension takes the sent box's words (the batch files them as
    /// a comment, whatever the message was), so the box stays as it is. Asked before `sendFinished`.
    func keepUnsent(_ words: String, conversation: String, in bar: MessageBarModel) -> Bool
    /// The extension holds something for the conversation that was not part of `sent`, which is coming back from its try. Asked before
    /// `sendFinished`: words that may be in the pane are not put back beside it.
    func holdsMore(than sent: OutgoingMessage, conversation: String, in bar: MessageBarModel) -> Bool
    /// The send ended. `putBack` is true when the text went back in the box (nothing was sent), so what `sendStarted` took comes back too.
    func sendFinished(_ outcome: SendOutcome, putBack: Bool, conversation: String, in bar: MessageBarModel)
    /// Pictures on the pasteboard while the box has no words to paste: true when the extension took them.
    func paste(images: [PickedFile], in bar: MessageBarModel) -> Bool
    /// Items dropped on the bar: true when the extension takes them.
    func drop(_ providers: [NSItemProvider], in bar: MessageBarModel) -> Bool
    /// Send, Enter or Add was pressed. True: this extension took the press and nothing is sent or added (hands-free dictation stops and keeps its
    /// words). Every extension is asked, so one may also settle what it holds before a send goes ahead.
    func takesSend(in bar: MessageBarModel) -> Bool
    /// The keyboard left the box. `windowIsActive` is false when the whole window lost it (the app went away), not the box alone.
    func boxLostFocus(in bar: MessageBarModel, windowIsActive: Bool)
}

extension BarExtension {
    public func attach(to bar: MessageBarModel) {}
    public func accessory(for bar: MessageBarModel) -> AnyView? { nil }
    public func view(in slot: BarSlot, for bar: MessageBarModel) -> AnyView? { nil }
    public func transform(_ message: OutgoingMessage, in bar: MessageBarModel) -> OutgoingMessage { message }
    public func carriesContent(in bar: MessageBarModel) -> Bool { false }
    public func blockReason(in bar: MessageBarModel) -> String? { nil }
    public func boxChanged(in bar: MessageBarModel) {}
    public func conversationChanged(to entry: LiveIndex.Entry?, in bar: MessageBarModel) {}
    public func willPoint(in bar: MessageBarModel) {}
    public func messageHeld(_ message: OutgoingMessage, conversation: String, in bar: MessageBarModel) {}
    public func sendStarted(conversation: String, in bar: MessageBarModel) {}
    public func prepare(_ message: OutgoingMessage, conversation: String, in bar: MessageBarModel) async throws -> OutgoingMessage { message }
    public func keepUnsent(_ words: String, conversation: String, in bar: MessageBarModel) -> Bool { false }
    public func holdsMore(than sent: OutgoingMessage, conversation: String, in bar: MessageBarModel) -> Bool { false }
    public func sendFinished(_ outcome: SendOutcome, putBack: Bool, conversation: String, in bar: MessageBarModel) {}
    public func paste(images: [PickedFile], in bar: MessageBarModel) -> Bool { false }
    public func drop(_ providers: [NSItemProvider], in bar: MessageBarModel) -> Bool { false }
    public func takesSend(in bar: MessageBarModel) -> Bool { false }
    public func boxLostFocus(in bar: MessageBarModel, windowIsActive: Bool) {}
}

@MainActor public enum BarExtensions {
    /// One line per slice, in this order: D2, the session chip, D3 (the page's line of actions has the chip before EN). A new list each time: each bar
    /// keeps its own state.
    public static var all: [BarExtension] {
        [BatchExtension(), PhotosExtension(), MentionExtension(),  // D2
         SessionChipExtension(),  // parity row 83
         DictationBarExtension()]  // D3
    }
}
