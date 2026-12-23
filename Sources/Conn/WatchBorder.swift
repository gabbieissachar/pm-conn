// The border between two Watch columns as something to grab (README "Resizing a column"): a thin strip over the border that shows the resize cursor, lights the border while the pointer is on it,
// moves the border with a drag and puts the columns back to equal widths with a double click. It is a real view of its own (not a SwiftUI gesture) so that it sits above the columns' web views,
// which would otherwise take the mouse, and so a check can send it the same mouse events a person's hand does.
import SwiftUI
import AppKit

final class WatchBorderNSView: NSView {
    /// The strip is a few points wider than the 1-point line it sits on: two to the left of it (over the column's own edge) and three to the right, so a scroll bar at the left column's edge stays usable.
    static let width: CGFloat = 6
    static let lineInset: CGFloat = 2

    var onBegin: () -> Void = {}
    var onDrag: (CGFloat) -> Void = { _ in }
    var onEnd: () -> Void = {}
    var onReset: () -> Void = {}

    private var grabbedAt: CGFloat?
    private var hot = false { didSet { if hot != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    /// Whether the border is lit (the pointer is on it, or it is being dragged); a check reads it.
    var isLit: Bool { hot || grabbedAt != nil }

    override var isOpaque: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { hot = true }
    override func mouseExited(with event: NSEvent) { hot = false }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 {
            grabbedAt = nil
            onReset()
            return
        }
        grabbedAt = event.locationInWindow.x
        needsDisplay = true
        onBegin()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let from = grabbedAt else { return }
        onDrag(event.locationInWindow.x - from)
    }

    override func mouseUp(with event: NSEvent) {
        guard grabbedAt != nil else { return }
        grabbedAt = nil
        needsDisplay = true
        onEnd()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isLit else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.55).setFill()
        NSRect(x: Self.lineInset - 1, y: 0, width: 3, height: bounds.height).fill()
    }
}

struct WatchBorderHandle: NSViewRepresentable {
    let index: Int
    var begin: () -> Void
    var drag: (CGFloat) -> Void
    var end: () -> Void
    var reset: () -> Void

    func makeNSView(context: Context) -> WatchBorderNSView {
        let v = WatchBorderNSView()
        v.setAccessibilityIdentifier("watch-border-\(index)")
        v.setAccessibilityLabel("Border between column \(index + 1) and column \(index + 2)")
        v.setAccessibilityHelp("Drag to change the columns' widths. Double-click for equal widths.")
        update(v)
        return v
    }

    func updateNSView(_ v: WatchBorderNSView, context: Context) { update(v) }

    private func update(_ v: WatchBorderNSView) {
        v.onBegin = begin
        v.onDrag = drag
        v.onEnd = end
        v.onReset = reset
        // The strip moves with its border (a drag, a new count, a window of another size): the pointer's shape follows it there, not where it was.
        v.window?.invalidateCursorRects(for: v)
    }
}
