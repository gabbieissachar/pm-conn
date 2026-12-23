// The buttons the reader draws into its text (parity slice Q8). A full-width one (a step row, a run's row, "N more steps", "N earlier
// messages") takes a click anywhere on it, and a code box's Copy anywhere in its border (on the iPhone, in 44 by 44 points around it), as on
// the web page. Copy then says how it went for a moment, "Copied" or "Copy failed": only the word's characters change, on the box that was
// clicked, so the rest of the turn, a selection and the tables stay as they are. A turn built again meanwhile says "Copy".
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension ReaderController {
    // MARK: A click on a whole button

    /// The button at a point of the text view: its link and the first character of its line.
    func button(at point: CGPoint) -> (url: URL, offset: Int)? {
        guard let tv = textView, let tlm = tv.textLayoutManager, let tcs = contentStorage else { return nil }
        #if os(macOS)
        let origin = tv.textContainerOrigin
        let reach: CGFloat = 0
        #else
        let origin = CGPoint(x: tv.textContainerInset.left, y: tv.textContainerInset.top)
        let reach: CGFloat = 44
        #endif
        let p = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        // The point may be above or below the fragment whose button reaches it (a row's padding, Copy's 44 points).
        for dy: CGFloat in [0, -22, 22] {
            guard let f = fragment(atHeight: max(0, p.y + dy), in: tlm) else { continue }
            let area: CGRect
            if let block = f as? ReaderBlockFragment, !block.deco.isDisjoint(with: .buttons) {
                area = block.area
            } else if let copy = (f as? ReaderBoxFragment)?.copyButton {
                area = copy.insetBy(dx: min(0, (copy.width - reach) / 2), dy: min(0, (copy.height - reach) / 2))
            } else { continue }
            guard area.offsetBy(dx: f.layoutFragmentFrame.minX, dy: f.layoutFragmentFrame.minY).contains(p) else { continue }
            let at = tcs.offset(from: tcs.documentRange.location, to: f.rangeInElement.location)
            guard at >= 0, at < storage.length, let url = storage.attribute(.link, at: at, effectiveRange: nil) as? URL else { continue }
            return (url, at)
        }
        return nil
    }

    /// The layout fragment at a height of the text, found by its height alone: a row's words start in from the edge, and a lookup by a point
    /// left of them can miss it. Looked for from what is on screen.
    private func fragment(atHeight y: CGFloat, in tlm: NSTextLayoutManager) -> NSTextLayoutFragment? {
        let from = tlm.textViewportLayoutController.viewportRange?.location
        let back = from.flatMap { tlm.textLayoutFragment(for: $0) }.map { $0.layoutFragmentFrame.minY > y } ?? false
        var found: NSTextLayoutFragment?
        tlm.enumerateTextLayoutFragments(from: from, options: back ? [.ensuresLayout, .reverse] : [.ensuresLayout]) { f in
            let frame = f.layoutFragmentFrame
            if frame.minY <= y, y < frame.maxY { found = f }
            return found == nil && (back ? frame.minY > y : frame.minY <= y)
        }
        return found
    }

    @discardableResult
    func clickButton(at point: CGPoint) -> Bool {
        guard let b = button(at: point) else { return false }
        return activate(b.url, at: b.offset)
    }

    #if os(macOS)
    // MARK: For a check that clicks

    /// Brings the line holding a character on screen, a little under the top of the window.
    public func bringLineOnScreen(atOffset offset: Int) {
        jump(to: offset, dy: -120)
        settle()
    }

    /// Where a person clicks the button line holding a character, in the text view's coordinates: on its first words, and at its empty far
    /// end, just inside the right edge of what is drawn for it. Read from the drawn fragment and not from `button(at:)`, which the click goes
    /// on to try. Nil when the line is not a full-width button or is not on screen.
    public func clickPoints(ofButtonLineAt offset: Int) -> (view: NSView, words: NSPoint, farEnd: NSPoint)? {
        guard let tv = textView, let tlm = tv.textLayoutManager, let tcs = contentStorage,
              let loc = tcs.location(tcs.documentRange.location, offsetBy: offset),
              let block = tlm.textLayoutFragment(for: loc) as? ReaderBlockFragment, !block.deco.isDisjoint(with: .buttons),
              let line = block.textLineFragments.first else { return nil }
        let frame = block.layoutFragmentFrame, origin = tv.textContainerOrigin
        let area = block.area.offsetBy(dx: frame.minX, dy: frame.minY)
        let y = frame.minY + line.typographicBounds.midY + origin.y
        let words = NSPoint(x: frame.minX + line.typographicBounds.minX + 6 + origin.x, y: y)
        let farEnd = NSPoint(x: area.maxX - 4 + origin.x, y: y)
        guard tv.visibleRect.contains(words), tv.visibleRect.contains(farEnd) else { return nil }
        return (tv, words, farEnd)
    }
    #endif

    // MARK: Copy's word

    /// Marks the one Copy word that says something else.
    private static let saidKey = NSAttributedString.Key("conn.reader.said")

    /// Says how a copy went on the Copy of the box whose line holds `offset`, and puts "Copy" back after a moment.
    func showCopied(_ ok: Bool, at offset: Int) {
        var start = (storage.string as NSString).paragraphRange(for: NSRange(location: offset, length: 0)).location
        guard ContentLook.deco(storage.attribute(ContentLook.decoKey, at: start, effectiveRange: nil)).contains(.codeHead) else { return }
        // Another box may still be saying so: putting its word back moves what is after it.
        if let back = restoreCopyWord(), back.at < start { start += back.delta }
        let line = (storage.string as NSString).paragraphRange(for: NSRange(location: start, length: 0))
        setCopyWord(ok ? "Copied" : "Copy failed", in: NSRange(location: start, length: line.length - 1), said: true)
        copyNoteTask?.cancel()
        let wait = copyNoteSeconds
        copyNoteTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled else { return }
            _ = self?.restoreCopyWord()
        }
    }

    /// Puts "Copy" back where a word says otherwise: where it was, and by how much the text after it moved.
    private func restoreCopyWord() -> (at: Int, delta: Int)? {
        var said: NSRange?
        storage.enumerateAttribute(Self.saidKey, in: NSRange(location: 0, length: storage.length), options: []) { v, r, stop in
            if v != nil { said = r; stop.pointee = true }
        }
        guard let said else { return nil }
        setCopyWord("Copy", in: said, said: false)
        return (said.location, ("Copy" as NSString).length - said.length)
    }

    private func setCopyWord(_ word: String, in range: NSRange, said: Bool) {
        let index = turnIndex(atOffset: range.location)
        let length = (word as NSString).length, delta = length - range.length
        let now = NSRange(location: range.location, length: length)
        storage.beginEditing()
        storage.replaceCharacters(in: range, with: word)
        if said { storage.addAttribute(Self.saidKey, value: true, range: now) } else { storage.removeAttribute(Self.saidKey, range: now) }
        storage.endEditing()
        moveText(after: range, by: delta, inTurn: index)
    }
}
