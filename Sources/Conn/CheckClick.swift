// A real click of a check on a button: a mouse down and up delivered to the window itself, with the release aimed through the window server's hold on a test window (README "Test notes").
// Shared by the checks that click small buttons (`EditorTabsCheck`, `WatchResizeCheck`).
import AppKit

@MainActor
enum CheckClick {
    private static var eventNumber = 12000

    /// A click on a point of the window. The up is queued before the down is delivered: a push button (the SwiftUI ones are AppKit buttons) holds the main thread in its own loop from the
    /// down until the up arrives in the event queue. The up is aimed through the window server's hold on the window (`serverHold`): AppKit reads the place where a click on a button was
    /// released back through the window server, so a window the server holds scaled needs the up sent where the server will read it as `p`. With the window where its frame puts it, that is `p`.
    /// `view` is for a view that does not take the first click of a window that is not the key one (a text view: `acceptsFirstMouse` is false, and a test window is never the key one
    /// in a launch that is not active), where the window's own `sendEvent` keeps that click for itself: the down then goes to the view, as the window would hand it on once the window is key.
    static func press(at p: NSPoint, in win: NSWindow, on view: NSView? = nil) {
        eventNumber += 1
        let upAt = serverHold(of: win).map { NSPoint(x: $0.anchor.x + $0.scale * (p.x - $0.anchor.x), y: $0.anchor.y + $0.scale * (p.y - $0.anchor.y)) } ?? p
        func make(_ type: NSEvent.EventType, at q: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: q, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                               eventNumber: eventNumber, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
        }
        guard let down = make(.leftMouseDown, at: p), let up = make(.leftMouseUp, at: upAt) else { return }
        NSApp.postEvent(up, atStart: false)
        if let view { view.mouseDown(with: down) } else { win.sendEvent(down) }
    }

    /// Where the window server holds the window (`seen`) and where its frame puts it (`want`), both in CoreGraphics coordinates (y down). nil when the server has no such window.
    private static func windowServerBounds(of win: NSWindow) -> (seen: CGRect, want: CGRect)? {
        guard win.windowNumber > 0, let id = CGWindowID(exactly: win.windowNumber),
              let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
              let dict = info[kCGWindowBounds as String] as? NSDictionary, let seen = CGRect(dictionaryRepresentation: dict as CFDictionary),
              let height = NSScreen.screens.first?.frame.height else { return nil }
        let f = win.frame
        return (seen, CGRect(x: f.minX, y: height - f.maxY, width: f.width, height: f.height))
    }

    /// How the window server holds the window when that is not where the window's own frame puts it (nil when they agree). Two things leave it scaled: a show animation cut short (0.98 of the
    /// window's size; a launch in test mode has no window animation, `ConnApp.init`) and a display that is asleep (0.9, about the middle of the screen, on some launches; not AppKit's animation,
    /// which never runs there, and nothing the app calls puts it back). A click on a small button far from the middle of the window is released outside it unless the up is aimed (`press`):
    /// the pin button of an Editor tab, 13 pt tall and 380 pt from the middle, was missed by 1 pt at 0.98 and by 38 pt at 0.9.
    static func skew(of win: NSWindow) -> String? {
        guard let (seen, want) = windowServerBounds(of: win) else { return nil }
        let off = [seen.minX - want.minX, seen.minY - want.minY, seen.width - want.width, seen.height - want.height].map { abs($0) }.max() ?? 0
        return off <= 1.5 ? nil : "the window server holds the window at \(seen) but its frame is \(want) (the up of a click is aimed through that)"
    }

    /// The window server's hold on the window as a scale about a point, the point in window coordinates (y up); nil when the server holds the window where its frame puts it. The hold is
    /// read from the server's bounds: `seen` is `want` scaled by `scale` about `anchor`, and AppKit reads a point `q` back as `anchor + (q - anchor) / scale`.
    private static func serverHold(of win: NSWindow) -> (scale: CGFloat, anchor: NSPoint)? {
        guard let (seen, want) = windowServerBounds(of: win) else { return nil }
        let scale = seen.width / want.width
        guard abs(scale - 1) > 0.002, abs(seen.height / want.height - scale) < 0.01 else { return nil }
        let cx = (seen.minX - scale * want.minX) / (1 - scale), cy = (seen.minY - scale * want.minY) / (1 - scale)
        return (scale, NSPoint(x: cx - want.minX, y: want.height - (cy - want.minY)))
    }
}
