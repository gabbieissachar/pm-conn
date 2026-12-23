// The search's keys on the Mac (slice Q5 part B), as the page's `document` handler has them: Cmd+F opens the search of this conversation, Shift+Cmd+F the one of all conversations,
// pressed again with the focus in the box it falls through to the Mac's own find (the page lets the browser's find open), Cmd+G and Shift+Cmd+G step through the matches while
// the search is open. The page's handler is the document's, so these work wherever the focus is on the reader: the reader's text, its message bar, the search box. A key from
// outside the reader's own frame is not taken, so a Watch column and the Reader column do not both answer. The app's Find menu is untouched: its Find items still open the Mac's
// find bar over the text. Bare keys (`/`, `j`) are the text view's (`ReaderNSTextView.keyDown`). macOS only.
#if os(macOS)
import SwiftUI
import AppKit

/// What a Cmd key of the search does, for the rule and for a test: the page's `keydown` handler, `template.html` near 4178.
enum SearchKey: Equatable {
    case none
    /// Open the search of this conversation or all of them.
    case open(SearchScope)
    /// Take the box's focus and select its words.
    case focusBox
    /// Falls through to the Mac's find bar over the text.
    case macFind
    case step(Int)

    /// `key` is the letter without Command; `isOpen`, `scope` and `boxFocused` are the search's state.
    static func rule(key: String, shift: Bool, isOpen: Bool, scope: SearchScope, boxFocused: Bool) -> SearchKey {
        switch key {
        case "f":
            if isOpen && boxFocused && !shift { return .macFind }
            if isOpen { return shift && scope != .all ? .open(.all) : .focusBox }
            return .open(shift ? .all : .here)
        case "g":
            return isOpen ? .step(shift ? -1 : 1) : .none
        default:
            return .none
        }
    }
}

final class SearchKeyView: NSView {
    weak var model: ReaderModel?

    /// Whether the first responder is inside this reader's frame.
    func owns(_ responder: NSResponder?) -> Bool {
        guard window != nil, let v = responder as? NSView, !isHiddenOrHasHiddenAncestor else { return false }
        // The part of the responder that is on screen: the reader's text view is the document of a scroll view, thousands of points tall, and its own middle may be far
        // above or below the window. A view that no scroll view clips has a `visibleRect` as wide as the window, seen from that view, so it is cut to the view's own
        // bounds: a field of a column beside the reader must not be taken for the reader's.
        let seen = v.visibleRect.intersection(v.bounds)
        guard !seen.isNull, !seen.isEmpty else { return false }
        let mid = v.convert(NSPoint(x: seen.midX, y: seen.midY), to: nil)
        return convert(bounds, to: nil).contains(mid)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, let window, window.isKeyWindow else { return false }
        let f = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard f.contains(.command), !f.contains(.option), !f.contains(.control), let key = event.charactersIgnoringModifiers?.lowercased(), key == "f" || key == "g" else { return false }
        guard owns(window.firstResponder) else { return false }
        return MainActor.assumeIsolated { act(key: key, shift: f.contains(.shift)) }
    }

    /// Does what the key does; false when it is not the search's (the system's answer stands).
    @MainActor func act(key: String, shift: Bool) -> Bool { model?.searchKey(key, shift: shift) ?? false }
}

extension ReaderModel {
    /// The search's Cmd keys (`f` and `g`) as `SearchKeyView` takes them; false when the key is not the search's. A check has no key window to press them in.
    @discardableResult public func searchKey(_ key: String, shift: Bool = false) -> Bool {
        guard entry != nil, !documentsOpen else { return false }
        switch SearchKey.rule(key: key, shift: shift, isOpen: search.isOpen, scope: search.scope, boxFocused: search.boxHasFocus) {
        case .none: return false
        case .open(let scope): search.open(scope)
        case .focusBox: search.focusBox()
        case .macFind: controller.showFind()
        case .step(let d): search.step(d)
        }
        return true
    }
}

/// Puts a `SearchKeyView` behind the reader.
struct SearchKeys: NSViewRepresentable {
    let model: ReaderModel
    func makeNSView(context: Context) -> SearchKeyView { let v = SearchKeyView(); v.model = model; return v }
    func updateNSView(_ v: SearchKeyView, context: Context) { v.model = model }
}
#endif
