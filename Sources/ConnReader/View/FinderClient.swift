// The Mac find bar's client (NSTextFinder): it searches the Mirror, the text with each table's words, and shows a match in a table
// in that table. The text view's own client would search the storage, where a table is one attachment character.
#if os(macOS)
import AppKit

/// NSTextFinder's client: the find bar searches the mirror (the text with each table's words), and a match in a table is
/// shown in that table. The text view's own client would search the storage, where a table is one attachment character.
@MainActor final class FinderClient: NSObject, @preconcurrency NSTextFinderClient {
    weak var controller: ReaderController?
    /// A match the finder selected inside a table (the text view cannot select part of an attachment).
    var tableSelection: NSRange?
    /// A match that was in the words a closed fold hides: the range the finder gave, and the range it is at now that the fold is open. The finder
    /// goes on to scroll to the range it gave.
    private var revealed: (old: NSRange, now: NSRange)?
    init(controller: ReaderController) { self.controller = controller }

    /// Another text: the ranges kept from a match are places in the old one.
    func forgetMatches() { tableSelection = nil; revealed = nil }

    var isSelectable: Bool { true }
    var allowsMultipleSelection: Bool { false }
    var isEditable: Bool { false }

    func stringLength() -> Int { controller?.mirror.length ?? 0 }

    func string(at characterIndex: Int, effectiveRange outRange: NSRangePointer, endsWithSearchBoundary outFlag: UnsafeMutablePointer<ObjCBool>) -> String {
        guard let c = controller else { outRange.pointee = NSRange(location: 0, length: 0); return "" }
        let seg = c.mirror.segment(at: characterIndex, storage: c.storage.string as NSString)
        outRange.pointee = seg.range
        outFlag.pointee = true
        return seg.text
    }

    var firstSelectedRange: NSRange {
        if let t = tableSelection { return t }
        guard let c = controller, let tv = c.textView else { return NSRange(location: 0, length: 0) }
        return c.mirror.mirrorRange(tv.selectedRange())
    }

    var selectedRanges: [NSValue] {
        get { [NSValue(range: firstSelectedRange)] }
        set {
            guard let given = newValue.first?.rangeValue, let c = controller else { return }
            var r = given
            if case .fold = c.mirror.place(given.location) {
                // A match in hidden text: its fold is opened, and the match is the same words in the text that is there now.
                guard let shown = c.reveal(given) else { return }
                revealed = (given, shown); r = shown
            } else { revealed = nil }
            if case .table = c.mirror.place(r.location) { tableSelection = r; c.show(r) } else { tableSelection = nil; c.selectedRange = c.mirror.storageRange(r) }
        }
    }

    func scrollRangeToVisible(_ range: NSRange) {
        if let v = revealed, v.old == range { controller?.show(v.now) } else { controller?.show(range) }
    }

    var visibleCharacterRanges: [NSValue] {
        guard let c = controller, let tv = c.textView, let tlm = tv.textLayoutManager, let tcs = tlm.textContentManager,
              let vr = tlm.textViewportLayoutController.viewportRange else { return [] }
        let a = tcs.offset(from: tcs.documentRange.location, to: vr.location)
        let b = tcs.offset(from: tcs.documentRange.location, to: vr.endLocation)
        return [NSValue(range: c.mirror.mirrorRange(NSRange(location: a, length: b - a)))]
    }

    func contentView(at index: Int, effectiveCharacterRange outRange: NSRangePointer) -> NSView {
        guard let c = controller, let tv = c.textView else { return NSView() }
        let seg = c.mirror.segment(at: index, storage: c.storage.string as NSString)
        outRange.pointee = seg.range
        if seg.isTable, case .table(let i, _) = c.mirror.place(index), let host = (c.mirror.attachments[i] as? TableAttachment)?.host as? TableHosting { return host.view }
        return tv
    }

    func rects(forCharacterRange range: NSRange) -> [NSValue]? {
        guard let c = controller, let tv = c.textView, let tlm = tv.textLayoutManager, let tcs = tlm.textContentManager else { return nil }
        // Hidden text is on no screen: it has no place to light.
        if case .fold = c.mirror.place(range.location) { return [] }
        if case .table(let i, _) = c.mirror.place(range.location) {
            // The cell's frame in the table's own view, from the measured column widths and row heights.
            let t = c.mirror.tables[i]
            let hit = c.mirror.cellHit(table: i, range: range)
            // The grid stretches a narrow table to its box; the CoreText table does not.
            let filled = ((c.mirror.attachments[i] as? TableAttachment)?.host as? GridHost)?.view.bounds.width ?? 0
            let L = t.stretched(to: filled)
            var x: CGFloat = 0
            for k in 0..<hit.col { x += L.widths[k] + 2 * TableModel.padX }
            var y: CGFloat = 0
            for k in 0..<hit.row { y += L.heights[k] }
            return [NSValue(rect: NSRect(x: x, y: y, width: L.widths[hit.col] + 2 * TableModel.padX, height: L.heights[hit.row]))]
        }
        let s = c.mirror.storageRange(range)
        guard let a = tcs.location(tcs.documentRange.location, offsetBy: s.location), let b = tcs.location(a, offsetBy: s.length), let tr = NSTextRange(location: a, end: b) else { return nil }
        var out: [NSValue] = []
        let origin = tv.textContainerOrigin
        tlm.enumerateTextSegments(in: tr, type: .standard, options: []) { _, frame, _, _ in
            out.append(NSValue(rect: frame.offsetBy(dx: origin.x, dy: origin.y)))
            return true
        }
        return out
    }
}
#endif
