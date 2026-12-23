// What a dictation press needs to know of the place its words go (README "Dictation in the reader's message box"). The Mac app's controller used to name the web page's message box
// (`WebBox`) everywhere; with this protocol it names a surface, so the native reader's message bar can dictate through the same press machine, names, replacement table and cleanup
// rules without a copy of any of them. A surface hears the page protocol's events (`DictationPageEvent`) and speaks back through the controller's `handle(_:from:)`.
//
// No UI types here: this module has no AppKit, UIKit or WebKit, and compiles for iOS.
import Foundation

// Every member is called on the main actor, by `DictationController`. A conformance is main-actor too: it never reaches for `MainActor.assumeIsolated`, which traps off the main thread.
// A surface that goes away calls the controller's `unregister`.
@MainActor public protocol DictationSurface: AnyObject {
    /// The conversation this surface is on (its agent's name is ranked first for the recognizer), or nil when it cannot say.
    var shownSession: String? { get }
    /// An event for the surface to show or act on: the state of the press, the words so far, the end of the press, a cleanup's suggestion, a note.
    func deliver(_ event: DictationPageEvent)
    /// The surface is in sight in the key window: a press may start from it, and a menu start may choose it.
    var isVisible: Bool { get }
    /// The keyboard is in the surface: the chord starts a press only then.
    var hasKeyboardFocus: Bool { get }
}
