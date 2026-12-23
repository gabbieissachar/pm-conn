// A web page's message box as a dictation surface (`DictationSurface`, `Sources/ConnDictation/Surface.swift`): the controller speaks to the page through the script call
// `sendDictation`, and asks the web view where the window and the keyboard are.
import AppKit
import WebKit
import ConnDictation

extension WebBox: DictationSurface {
    func deliver(_ event: DictationPageEvent) { sendDictation(event.json) }

    /// In a window that is the key window, and not hidden: a press may start from this page, and a menu start may choose it.
    var isVisible: Bool {
        webView.window?.isKeyWindow == true && !webView.isHiddenOrHasHiddenAncestor
    }

    /// The key window's first responder is this page's web view or something inside it.
    var hasKeyboardFocus: Bool {
        var view = NSApp.keyWindow?.firstResponder as? NSView
        while let v = view {
            if v === webView { return true }
            view = v.superview
        }
        return false
    }
}
