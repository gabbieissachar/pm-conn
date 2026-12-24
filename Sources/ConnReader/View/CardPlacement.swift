// Where the groups and the capsules are, read after each layout and scroll (slice Q3). TextKit 2 has laid out the fragments of its viewport, and each carries its
// paragraph's `CardCode` (a bubble's or card's mark) and its frame; `CardScan` turns them into rectangles, and the text runs that carry `Styles.pillKey` give the
// capsules' places. Nothing is measured for text that is not laid out, so the estimated heights above and below the window never reach a rectangle. The canvas
// (`CardCanvas`) lies under the text view's own views and moves with the document between passes. Run from `placeTables`, which the Mac calls on every layout and
// scroll and the iPhone from `layoutSubviews`.
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension ReaderController {
    /// How many placements ran and the time they took, for the lab's cost figures.
    nonisolated(unsafe) static var cardPlacements = 0
    nonisolated(unsafe) static var cardPlacementSeconds = 0.0

    /// The capsule behind a button: its text's rectangle widened by the pill's border and padding, and as high as the page's button.
    static func capsule(text rect: CGRect, kind: PillKind) -> CGRect {
        let font = Styles.font(FontKey(size: kind.size, bold: kind.bold))
        let natural = Styles.naturalLineHeight(font)
        let height = natural.rounded(.up) + 2 * CardLook.border
        let wide = kind.isButton ? CardLook.buttonPadX : CardLook.pillPadX
        let high = kind.isButton ? 2 * CardLook.buttonPadY : 0
        return CGRect(x: rect.minX - wide - CardLook.border, y: rect.minY + (natural - height - high) / 2, width: rect.width + 2 * (wide + CardLook.border), height: height + high)
    }

    func placeCards() {
        guard let tv = textView, let canvas = cardCanvas, let tlm = tv.textLayoutManager, let tcs = contentStorage,
              let vr = tlm.textViewportLayoutController.viewportRange, let tc = tlm.textContainer else { return }
        let started = ProcessInfo.processInfo.systemUptime
        #if os(macOS)
        let origin = tv.textContainerOrigin
        // Other views of the text view may have been added under the canvas since the last pass; the canvas stays at the bottom.
        if tv.subviews.first !== canvas { tv.addSubview(canvas, positioned: .below, relativeTo: nil) }
        #else
        let origin = CGPoint(x: tv.textContainerInset.left, y: tv.textContainerInset.top)
        if tv.subviews.first !== canvas { tv.insertSubview(canvas, at: 0) }
        #endif
        let width = tc.size.width
        var fragments: [CardFragment] = []
        var reachedEnd = false
        var first: CGFloat?, last: CGFloat = 0
        let docEnd = tlm.documentRange.endLocation
        tlm.enumerateTextLayoutFragments(from: vr.location, options: []) { f in
            let fr = f.layoutFragmentFrame
            if first == nil { first = fr.minY }
            last = fr.maxY
            var code: UInt8 = 0
            if let p = f.textElement as? NSTextParagraph, p.attributedString.length > 0, let c = p.attributedString.attribute(Styles.cardKey, at: 0, effectiveRange: nil) as? Int { code = UInt8(truncatingIfNeeded: c) }
            fragments.append(CardFragment(code: code, minY: fr.minY, maxY: fr.maxY))
            if f.rangeInElement.endLocation.compare(docEnd) != .orderedAscending { reachedEnd = true }
            return f.rangeInElement.endLocation.compare(vr.endLocation) == .orderedAscending
        }
        guard let top = first else { canvas.cards = []; canvas.pills = []; return }
        let frame = CGRect(x: 0, y: top + origin.y, width: tv.bounds.width, height: max(1, last - top))
        if canvas.frame != frame { canvas.frame = frame }
        canvas.cards = CardScan.groups(fragments, reachedEnd: reachedEnd).map { g in
            let m = CardLook.metrics(g.kind)
            return CardRect(kind: g.kind, queued: g.queued, x: origin.x + m.marginLeft, width: width - m.marginLeft - m.marginRight, top: g.top - top, bottom: g.bottom - top, capTop: g.capTop, capBottom: g.capBottom)
        }
        // The capsules: each run of button text in view.
        var pills: [PillRect] = []
        let a = tcs.offset(from: tcs.documentRange.location, to: vr.location), b = tcs.offset(from: tcs.documentRange.location, to: vr.endLocation)
        if b > a, b <= storage.length {
            storage.enumerateAttribute(Styles.pillKey, in: NSRange(location: a, length: b - a), options: []) { v, run, _ in
                guard let raw = v as? Int, let kind = PillKind(rawValue: UInt8(truncatingIfNeeded: raw)), kind != .none, let tr = textRange(run) else { return }
                var rect = CGRect.null
                tlm.enumerateTextSegments(in: tr, type: .standard, options: []) { _, f, _, _ in rect = f; return false }
                guard !rect.isNull else { return }
                var c = Self.capsule(text: rect, kind: kind)
                c.origin.x += origin.x; c.origin.y += origin.y - frame.minY
                pills.append(PillRect(kind: kind, rect: c))
            }
        }
        canvas.pills = pills
        #if os(macOS)
        placeComment()  // Q9: "Comment on this" follows its selection
        #endif
        Self.cardPlacements += 1
        Self.cardPlacementSeconds += ProcessInfo.processInfo.systemUptime - started
    }

    /// A group the canvas draws now, in the text view's own coordinates (for a check): its kind (`CardKind`'s raw value), where it lies, and whether its ends are capped.
    public struct CardInfo: Equatable {
        public let kind: Int
        public let queued: Bool
        public let x: CGFloat
        public let width: CGFloat
        public let top: CGFloat
        public let bottom: CGFloat
        public let capTop: Bool
        public let capBottom: Bool
    }

    /// A capsule the canvas draws now, in the text view's own coordinates (for a check).
    public struct PillInfo: Equatable {
        public let kind: Int
        public let rect: CGRect
    }

    public var cardInfos: [CardInfo] {
        guard let canvas = cardCanvas else { return [] }
        return canvas.cards.map { CardInfo(kind: Int($0.kind.rawValue), queued: $0.queued, x: $0.x, width: $0.width, top: canvas.frame.minY + $0.top, bottom: canvas.frame.minY + $0.bottom, capTop: $0.capTop, capBottom: $0.capBottom) }
    }

    /// The frames of the tables placed over the text now, in the text view's own coordinates (for a check).
    public var placedTableRects: [CGRect] { placed.values.map { $0.host.view.frame } }

    public var pillInfos: [PillInfo] {
        guard let canvas = cardCanvas else { return [] }
        return canvas.pills.map { PillInfo(kind: Int($0.kind.rawValue), rect: $0.rect.offsetBy(dx: 0, dy: canvas.frame.minY)) }
    }
}
